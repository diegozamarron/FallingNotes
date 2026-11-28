// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import CoreGraphics
import CoreVideo
import Foundation
import Metal

/// Draws a `FrameScene` (see Renderer.swift) on the GPU. The CoreGraphics `replay` is the reference; this has to
/// look the same. Gradients are evaluated per pixel in the sRGB-encoded values CoreGraphics also blends in.
///
/// For exports it also converts the frame straight to NV12 (what the video encoders take) on the GPU, so the CPU
/// is left free for the encoders.
final class MetalRenderer: @unchecked Sendable {
    /// nil when there is no GPU, the shaders don't compile, or `FN_RENDERER=cg` asks for the CoreGraphics renderer.
    static let shared: MetalRenderer? = {
        if ProcessInfo.processInfo.environment["FN_RENDERER"] == "cg" { return nil }
        return MetalRenderer()
    }()

    /// Strength of the dither noise, in 8-bit levels (triangular noise up to one level). Measured: weaker grain is
    /// smoothed away by the video encoders and the banding comes back; stronger costs bits for no visible gain.
    private static let ditherLevels: Float = 1

    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let shapePSO: MTLRenderPipelineState
    private let additivePSO: MTLRenderPipelineState
    private let compositePSO: MTLRenderPipelineState
    private let picturePSO: MTLRenderPipelineState
    private let nv12PSO: MTLComputePipelineState
    private let bgraPSO: MTLComputePipelineState
    /// Limits frames in flight (each holds full-size 16-bit textures). The GPU work per frame is tiny, so a few is plenty.
    private let inFlight = DispatchSemaphore(value: 6)
    private let textureCache: CVMetalTextureCache
    private let lock = NSLock()
    private var free: [Resources] = []
    private var legendCache: [(key: String, texture: MTLTexture)] = []
    private var pictureCache: [(image: CGImage, texture: MTLTexture)] = []   // the image is kept so its identity stays unique

    /// Everything one frame in flight needs. Recycled between frames.
    private final class Resources {
        let width: Int, height: Int
        var instances: MTLBuffer
        let main: MTLTexture
        var group: MTLTexture?
        init(width: Int, height: Int, instances: MTLBuffer, main: MTLTexture) {
            self.width = width; self.height = height; self.instances = instances; self.main = main
        }
    }

    /// One shape as the shader sees it. Must match `Inst` in the shader source.
    private struct Inst {
        var box = SIMD4<Float>(0, 0, 0, 0)       // x, y, w, h  (line: x0, y0, x1, y1)
        var clip = SIMD4<Float>(-1e6, -1e6, 1e6, 1e6)   // x0, y0, x1, y1
        var c0 = SIMD4<Float>(0, 0, 0, 0)
        var c1 = SIMD4<Float>(0, 0, 0, 0)
        var c2 = SIMD4<Float>(0, 0, 0, 0)
        var stroke = SIMD4<Float>(0, 0, 0, 0)
        var g = SIMD4<Float>(0, 0, 0, 0)         // gradient: y0, y1, middle stop, colour count   (composite: alpha)
        var h = SIMD4<Float>(0, 0, 0, 0)         // kind, radius / end radius, stroke width, line width / extend
        var k = SIMD4<Float>(0, 0, 0, 0)         // radial centre
    }

    private enum Item {
        case run(Range<Int>, additive: Bool)
        case beginGroup
        case endGroup
        case legend
        case picture(Picture)
    }

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        guard let library = try? device.makeLibrary(source: MetalRenderer.shaderSource, options: nil) else { return nil }
        func pipeline(_ fragment: String, additive: Bool) -> MTLRenderPipelineState? {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "vs_shape")
            d.fragmentFunction = library.makeFunction(name: fragment)
            let a = d.colorAttachments[0]!
            a.pixelFormat = .rgba16Float   // drawn in 16-bit float; dithered down to 8 bits at the end
            a.isBlendingEnabled = true
            // Output is premultiplied. Normal: src + dst * (1 - srcAlpha). Additive (plusLighter): src + dst.
            a.sourceRGBBlendFactor = .one
            a.sourceAlphaBlendFactor = .one
            a.destinationRGBBlendFactor = additive ? .one : .oneMinusSourceAlpha
            a.destinationAlphaBlendFactor = additive ? .one : .oneMinusSourceAlpha
            return try? device.makeRenderPipelineState(descriptor: d)
        }
        guard let s = pipeline("fs_shape", additive: false), let a = pipeline("fs_shape", additive: true),
              let c = pipeline("fs_composite", additive: false), let pic = pipeline("fs_picture", additive: false),
              let fn = library.makeFunction(name: "nv12"), let nv = try? device.makeComputePipelineState(function: fn),
              let fb = library.makeFunction(name: "to_bgra"), let bg = try? device.makeComputePipelineState(function: fb)
        else { return nil }
        shapePSO = s; additivePSO = a; compositePSO = c; picturePSO = pic; nv12PSO = nv; bgraPSO = bg
        var cache: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &cache) == kCVReturnSuccess, let cache else { return nil }
        textureCache = cache
    }

    // MARK: Public entry points

    /// Draws into a 32BGRA pixel buffer (IOSurface-backed, Metal-compatible). Used by the preview.
    func renderBGRA(_ scene: FrameScene, style: Style, into pb: CVPixelBuffer) -> Bool {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard let (ref, tex) = planeTexture(pb, plane: 0, format: .bgra8Unorm, width: w, height: h, write: true) else { return false }
        _ = ref
        return finish(scene, style: style, width: w, height: h) { cb, res in
            self.convertToBGRA(res.main, into: tex, dither: MetalRenderer.ditherLevels, commandBuffer: cb)
        }
    }

    /// Draws a frame and converts it to NV12 (BT.709, video range) in a pixel buffer from the export pool.
    func renderNV12(_ scene: FrameScene, style: Style, into pb: CVPixelBuffer) -> Bool {
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard let (yRef, yTex) = planeTexture(pb, plane: 0, format: .r8Unorm, width: w, height: h, write: true),
              let (cRef, cTex) = planeTexture(pb, plane: 1, format: .rg8Unorm, width: w / 2, height: h / 2, write: true)
        else { return false }
        _ = (yRef, cRef)
        return finish(scene, style: style, width: w, height: h) { cb, res in
            guard let enc = cb.makeComputeCommandEncoder() else { return }
            var dither: Float = MetalRenderer.ditherLevels
            enc.setComputePipelineState(self.nv12PSO)
            enc.setTexture(res.main, index: 0)
            enc.setTexture(yTex, index: 1)
            enc.setTexture(cTex, index: 2)
            enc.setBytes(&dither, length: 4, index: 0)
            enc.dispatchThreads(MTLSize(width: w / 2, height: h / 2, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            enc.endEncoding()
        }
    }

    /// Draws into a plain bitmap (for tests): returns tightly packed BGRA bytes, top row first.
    func renderToBytes(_ scene: FrameScene, style: Style, dither: Float = 0) -> [UInt8]? {
        let w = Int(scene.size.width), h = Int(scene.size.height)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = [.shaderWrite, .shaderRead]
        d.storageMode = .shared
        guard let out = device.makeTexture(descriptor: d) else { return nil }
        guard finish(scene, style: style, width: w, height: h, { cb, res in
            self.convertToBGRA(res.main, into: out, dither: dither, commandBuffer: cb)
        }) else { return nil }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        out.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        return bytes
    }

    /// Draws the scene into the working texture, lets `after` add the final conversion, and waits for the GPU.
    private func finish(_ scene: FrameScene, style: Style, width: Int, height: Int,
                        _ after: (MTLCommandBuffer, Resources) -> Void) -> Bool {
        let res = acquire(width, height)
        defer { release(res) }
        guard let cb = queue.makeCommandBuffer() else { return false }
        encode(scene, style: style, target: res.main, resources: res, commandBuffer: cb)
        after(cb, res)
        cb.commit()
        cb.waitUntilCompleted()
        return cb.status == .completed
    }

    private func convertToBGRA(_ src: MTLTexture, into dst: MTLTexture, dither: Float, commandBuffer cb: MTLCommandBuffer) {
        guard let enc = cb.makeComputeCommandEncoder() else { return }
        var amount = dither
        enc.setComputePipelineState(bgraPSO)
        enc.setTexture(src, index: 0)
        enc.setTexture(dst, index: 1)
        enc.setBytes(&amount, length: 4, index: 0)
        enc.dispatchThreads(MTLSize(width: dst.width, height: dst.height, depth: 1),
                            threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        enc.endEncoding()
    }

    // MARK: Resources

    private func planeTexture(_ pb: CVPixelBuffer, plane: Int, format: MTLPixelFormat, width: Int, height: Int,
                              write: Bool) -> (CVMetalTexture, MTLTexture)? {
        var ref: CVMetalTexture?
        let usage: MTLTextureUsage = write ? [.shaderWrite, .shaderRead] : [.renderTarget, .shaderRead]
        let attrs = [kCVMetalTextureUsage as String: usage.rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(nil, textureCache, pb, attrs, format, width, height, plane, &ref)
                == kCVReturnSuccess, let ref, let tex = CVMetalTextureGetTexture(ref) else { return nil }
        return (ref, tex)
    }

    private func acquire(_ w: Int, _ h: Int) -> Resources {
        inFlight.wait()
        lock.lock()
        if let i = free.firstIndex(where: { $0.width == w && $0.height == h }) {
            let r = free.remove(at: i)
            lock.unlock()
            return r
        }
        lock.unlock()
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
        d.usage = [.renderTarget, .shaderRead]
        d.storageMode = .private
        let main = device.makeTexture(descriptor: d)!
        let buf = device.makeBuffer(length: 4096 * MemoryLayout<Inst>.stride, options: .storageModeShared)!
        return Resources(width: w, height: h, instances: buf, main: main)
    }

    private func release(_ r: Resources) {
        lock.lock()
        free.append(r)
        if free.count > 6 { free.removeFirst() }   // keep a few for reuse, drop stale sizes
        lock.unlock()
        inFlight.signal()
    }

    /// The legend panel, drawn once with CoreGraphics and kept as a texture while it doesn't change.
    private func legendTexture(_ scene: FrameScene, style: Style) -> MTLTexture? {
        let w = Int(scene.size.width), h = Int(scene.size.height)
        let key = "\(w)x\(h)|\(style.legendCorner.rawValue)|\(style.faintOpacity)|"
            + style.legend.map { "\($0.title)/\($0.faint)/\($0.color.components ?? [])" }.joined(separator: ";")
        lock.lock()
        if let hit = legendCache.first(where: { $0.key == key }) { lock.unlock(); return hit.texture }
        lock.unlock()
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = ctx.data else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        drawLegend(ctx, size: scene.size, scale: scene.scale, style: style)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        lock.lock()
        legendCache.append((key, tex))
        if legendCache.count > 4 { legendCache.removeFirst() }
        lock.unlock()
        return tex
    }

    /// An image as a texture (premultiplied BGRA, sRGB values), kept while it is in use: text, logos and the frames of
    /// a background video are placed again and again.
    private func pictureTexture(_ image: CGImage) -> MTLTexture? {
        let id = ObjectIdentifier(image)
        lock.lock()
        if let hit = pictureCache.first(where: { ObjectIdentifier($0.image) == id }) { lock.unlock(); return hit.texture }
        lock.unlock()
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
              let data = ctx.data else { return nil }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let tex = device.makeTexture(descriptor: d) else { return nil }
        tex.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: w * 4)
        lock.lock()
        pictureCache.append((image, tex))
        if pictureCache.count > 160 { pictureCache.removeFirst(40) }
        lock.unlock()
        return tex
    }

    // MARK: Encoding

    private var grayCache: [SIMD2<Float>: SIMD4<Float>] = [:]

    private func floats(_ c: CGColor) -> SIMD4<Float> {
        guard let comps = c.components else { return SIMD4(0, 0, 0, 1) }
        if comps.count == 4, c.colorSpace?.name == CGColorSpace.sRGB {
            return SIMD4(Float(comps[0]), Float(comps[1]), Float(comps[2]), Float(comps[3]))
        }
        // Anything else (gray colours, mostly) is converted to sRGB the way CoreGraphics does when it draws it.
        let key = SIMD2<Float>(Float(comps[0]), Float(comps[comps.count - 1]))
        if comps.count == 2 {
            lock.lock()
            if let hit = grayCache[key] { lock.unlock(); return hit }
            lock.unlock()
        }
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        var out = SIMD4<Float>(0, 0, 0, 1)
        if let x = c.converted(to: srgb, intent: .defaultIntent, options: nil)?.components, x.count == 4 {
            out = SIMD4(Float(x[0]), Float(x[1]), Float(x[2]), Float(x[3]))
        }
        if comps.count == 2 { lock.lock(); grayCache[key] = out; lock.unlock() }
        return out
    }

    private func instance(_ d: Draw) -> Inst {
        var i = Inst()
        if let c = d.clip { i.clip = SIMD4(Float(c.minX), Float(c.minY), Float(c.maxX), Float(c.maxY)) }
        let colors = d.colors.map(floats)
        if colors.count > 0 { i.c0 = colors[0] }
        if colors.count > 1 { i.c1 = colors[1] }
        if colors.count > 2 { i.c2 = colors[2] }
        i.g = SIMD4(Float(d.y0), Float(d.y1), d.locs.count > 2 ? Float(d.locs[1]) : 0.5, Float(colors.count))
        let box = SIMD4(Float(d.rect.minX), Float(d.rect.minY), Float(d.rect.width), Float(d.rect.height))
        switch d.kind {
        case .rect:
            i.box = box; i.h = SIMD4(0, 0, 0, 0)
        case .rrect:
            i.box = box
            i.h = SIMD4(1, Float(d.radius), d.stroke == nil ? 0 : Float(d.strokeWidth), 0)
            if let s = d.stroke { i.stroke = floats(s) }
        case .linear:
            i.box = box; i.h = SIMD4(2, 0, 0, 0)
        case .rrectLinear:
            i.box = box; i.h = SIMD4(3, Float(d.radius), 0, 0)
        case .radial:
            i.box = box; i.k = SIMD4(Float(d.center.x), Float(d.center.y), 0, 0)
            i.h = SIMD4(4, Float(d.endRadius), 0, d.extend ? 1 : 0)
        case .line:
            i.box = SIMD4(Float(d.p0.x), Float(d.p0.y), Float(d.p1.x), Float(d.p1.y))
            i.h = SIMD4(5, 0, 0, Float(d.width))
        }
        return i
    }

    private func encode(_ scene: FrameScene, style: Style, target: MTLTexture, resources: Resources, commandBuffer cb: MTLCommandBuffer) {
        // Turn the ops into instances and runs of instances that share a blend mode.
        var insts: [Inst] = []
        insts.reserveCapacity(scene.ops.count)
        var items: [Item] = []
        for op in scene.ops {
            switch op {
            case .draw(let d):
                let n = insts.count
                insts.append(instance(d))
                if case .run(let r, let add)? = items.last, add == d.additive, r.upperBound == n {
                    items[items.count - 1] = .run(r.lowerBound..<(n + 1), additive: add)
                } else {
                    items.append(.run(n..<(n + 1), additive: d.additive))
                }
            case .beginGroup:
                items.append(.beginGroup)
            case .endGroup:
                items.append(.endGroup)
            case .legend:
                items.append(.legend)
            case .picture(let p):
                items.append(.picture(p))
            }
        }
        // The group's fade amount comes with its begin op; pair them up.
        var alphas: [Float] = []
        for op in scene.ops { if case .beginGroup(let a, _) = op { alphas.append(Float(a)) } }
        var nextAlpha = 0

        let bytes = insts.count * MemoryLayout<Inst>.stride
        if bytes > resources.instances.length {
            resources.instances = device.makeBuffer(length: max(bytes, resources.instances.length * 2), options: .storageModeShared)!
        }
        if bytes > 0 { insts.withUnsafeBytes { resources.instances.contents().copyMemory(from: $0.baseAddress!, byteCount: bytes) } }

        let w = target.width, h = target.height
        var size = SIMD2<Float>(Float(w), Float(h))
        func descriptor(_ tex: MTLTexture, clear: Bool) -> MTLRenderPassDescriptor {
            let d = MTLRenderPassDescriptor()
            d.colorAttachments[0].texture = tex
            d.colorAttachments[0].loadAction = clear ? .clear : .load
            d.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
            d.colorAttachments[0].storeAction = .store
            return d
        }
        guard var enc = cb.makeRenderCommandEncoder(descriptor: descriptor(target, clear: true)) else { return }
        enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
        let stride = MemoryLayout<Inst>.stride

        func composite(_ tex: MTLTexture, alpha: Float) {
            var one = Inst()
            one.box = SIMD4(0, 0, Float(w), Float(h))
            one.h = SIMD4(6, 0, 0, 0)
            one.g = SIMD4(alpha, 0, 0, 0)
            enc.setRenderPipelineState(compositePSO)
            enc.setVertexBytes(&one, length: stride, index: 0)
            enc.setFragmentBytes(&one, length: stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        func drawPicture(_ p: Picture, _ tex: MTLTexture) {
            var one = Inst()
            let iw = Float(tex.width), ih = Float(tex.height)
            let s = p.src ?? CGRect(x: 0, y: 0, width: CGFloat(iw), height: CGFloat(ih))
            one.box = SIMD4(Float(p.dest.minX), Float(p.dest.minY), Float(p.dest.width), Float(p.dest.height))
            one.c0 = SIMD4(Float(s.minX) / iw, Float(s.minY) / ih, Float(s.maxX) / iw, Float(s.maxY) / ih)
            one.h = SIMD4(7, 0, 0, 0)
            one.g = SIMD4(Float(p.alpha), 0, 0, 0)
            enc.setRenderPipelineState(picturePSO)
            enc.setVertexBytes(&one, length: stride, index: 0)
            enc.setFragmentBytes(&one, length: stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: 1)
        }

        for item in items {
            switch item {
            case .run(let range, let additive):
                enc.setRenderPipelineState(additive ? additivePSO : shapePSO)
                enc.setVertexBuffer(resources.instances, offset: range.lowerBound * stride, index: 0)
                enc.setFragmentBuffer(resources.instances, offset: range.lowerBound * stride, index: 0)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: range.count)
            case .beginGroup:
                enc.endEncoding()
                if resources.group == nil {
                    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: w, height: h, mipmapped: false)
                    d.usage = [.renderTarget, .shaderRead]
                    d.storageMode = .private
                    resources.group = device.makeTexture(descriptor: d)
                }
                guard let g = resources.group, let e = cb.makeRenderCommandEncoder(descriptor: descriptor(g, clear: true)) else { return }
                enc = e
                enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
            case .endGroup:
                enc.endEncoding()
                guard let e = cb.makeRenderCommandEncoder(descriptor: descriptor(target, clear: false)) else { return }
                enc = e
                enc.setVertexBytes(&size, length: MemoryLayout<SIMD2<Float>>.size, index: 1)
                if let g = resources.group, nextAlpha < alphas.count {
                    composite(g, alpha: alphas[nextAlpha])
                    nextAlpha += 1
                }
            case .legend:
                if let tex = legendTexture(scene, style: style) { composite(tex, alpha: 1) }
            case .picture(let p):
                if let tex = pictureTexture(p.image) { drawPicture(p, tex) }
            }
        }
        enc.endEncoding()
    }

    // MARK: Shaders

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Inst {
        float4 box; float4 clip; float4 c0; float4 c1; float4 c2; float4 stroke; float4 g; float4 h; float4 k;
    };
    struct VOut { float4 pos [[position]]; uint inst [[flat]]; };

    vertex VOut vs_shape(uint vid [[vertex_id]], uint iid [[instance_id]],
                         device const Inst* insts [[buffer(0)]], constant float2& size [[buffer(1)]]) {
        Inst I = insts[iid];
        int kind = int(I.h.x);
        float4 bb;
        if (kind == 5) {
            float hw = I.h.w * 0.5 + 2.0;
            bb = float4(min(I.box.x, I.box.z) - hw, min(I.box.y, I.box.w) - hw,
                        max(I.box.x, I.box.z) + hw, max(I.box.y, I.box.w) + hw);
        } else {
            float m = 2.0 + I.h.z;
            bb = float4(I.box.x - m, I.box.y - m, I.box.x + I.box.z + m, I.box.y + I.box.w + m);
        }
        bb = float4(max(bb.xy, I.clip.xy - 1.0), min(bb.zw, I.clip.zw + 1.0));
        float2 corner = float2((vid & 1) ? bb.z : bb.x, (vid & 2) ? bb.w : bb.y);
        VOut o;
        o.pos = float4(corner.x / size.x * 2.0 - 1.0, 1.0 - corner.y / size.y * 2.0, 0.0, 1.0);
        o.inst = iid;
        return o;
    }

    // Coverage of a pixel (centre p) by an axis-aligned box r = (x0, y0, x1, y1).
    float boxCov(float2 p, float4 r) {
        float2 c = (r.xy + r.zw) * 0.5, h = (r.zw - r.xy) * 0.5;
        float2 q = abs(p - c) - h;
        float d = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0);
        return clamp(0.5 - d, 0.0, 1.0);
    }
    float sdRound(float2 p, float4 box, float r) {
        float2 h = box.zw * 0.5;
        float2 q = abs(p - (box.xy + h)) - h + r;
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }
    float4 gradient(Inst I, float t) {
        t = clamp(t, 0.0, 1.0);
        if (I.g.w < 2.5) return mix(I.c0, I.c1, t);
        float m = I.g.z;
        return t < m ? mix(I.c0, I.c1, t / m) : mix(I.c1, I.c2, (t - m) / (1.0 - m));
    }

    fragment float4 fs_shape(VOut in [[stage_in]], device const Inst* insts [[buffer(0)]]) {
        Inst I = insts[in.inst];
        float2 p = in.pos.xy;
        int kind = int(I.h.x);
        float4 col = I.c0;
        float cov = 1.0;
        float4 outv;
        if (kind == 0) {
            cov = boxCov(p, float4(I.box.xy, I.box.xy + I.box.zw));
        } else if (kind == 1) {
            float d = sdRound(p, I.box, I.h.y);
            float cf = clamp(0.5 - d, 0.0, 1.0);
            if (I.h.z > 0.0) {
                float cs = clamp(0.5 - (abs(d) - I.h.z * 0.5), 0.0, 1.0) * I.stroke.a;
                float af = cf * col.a;
                float a = cs + af * (1.0 - cs);
                float3 rgb = I.stroke.rgb * cs + col.rgb * af * (1.0 - cs);
                float k = boxCov(p, I.clip);
                return float4(rgb * k, a * k);
            }
            cov = cf;
        } else if (kind == 2) {
            cov = boxCov(p, float4(I.box.xy, I.box.xy + I.box.zw));
            col = gradient(I, (p.y - I.g.x) / (I.g.y - I.g.x));
        } else if (kind == 3) {
            cov = clamp(0.5 - sdRound(p, I.box, I.h.y), 0.0, 1.0);
            col = gradient(I, (p.y - I.g.x) / (I.g.y - I.g.x));
        } else if (kind == 4) {
            cov = boxCov(p, float4(I.box.xy, I.box.xy + I.box.zw));
            float t = length(p - I.k.xy) / I.h.y;
            if (t > 1.0 && I.h.w < 0.5) return float4(0.0);
            col = gradient(I, t);
        } else {
            float2 a = I.box.xy, b = I.box.zw;
            float2 pa = p - a, ba = b - a;
            float t = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-6), 0.0, 1.0);
            cov = clamp(0.5 - (length(pa - ba * t) - I.h.w * 0.5), 0.0, 1.0);
        }
        cov *= boxCov(p, I.clip);
        float a = col.a * cov;
        return float4(col.rgb * a, a);
    }

    fragment float4 fs_composite(VOut in [[stage_in]], device const Inst* insts [[buffer(0)]],
                                 texture2d<float, access::read> tex [[texture(0)]]) {
        float4 c = tex.read(uint2(in.pos.xy));
        return c * insts[in.inst].g.x;
    }

    // An image placed in a box: I.box is where it goes, I.c0 the part of the texture shown (u0, v0, u1, v1).
    constexpr sampler pictureSampler(filter::linear, address::clamp_to_edge);
    fragment float4 fs_picture(VOut in [[stage_in]], device const Inst* insts [[buffer(0)]],
                               texture2d<float> tex [[texture(0)]]) {
        Inst I = insts[in.inst];
        float2 p = in.pos.xy;
        float2 t = clamp((p - I.box.xy) / I.box.zw, 0.0, 1.0);
        float cov = boxCov(p, float4(I.box.xy, I.box.xy + I.box.zw));
        return tex.sample(pictureSampler, mix(I.c0.xy, I.c0.zw, t)) * (I.g.x * cov);
    }

    // A fixed pattern (the same on every frame, so it can't shimmer) of noise between -1 and 1 that is
    // added before rounding to 8 bits, turning the steps of slow gradients into fine grain.
    float ign(float2 p, float off) { return fract(52.9829189 * fract(dot(p + off, float2(0.06711056, 0.00583715)))); }
    float tpdf(uint2 p, float off) { return ign(float2(p), off) + ign(float2(p), off + 41.0) - 1.0; }

    // RGB (sRGB-encoded, as drawn) to NV12: BT.709, video range. Each thread handles a 2x2 block.
    kernel void nv12(texture2d<float, access::read> src [[texture(0)]],
                     texture2d<float, access::write> yT [[texture(1)]],
                     texture2d<float, access::write> cT [[texture(2)]],
                     constant float& dither [[buffer(0)]],
                     uint2 gid [[thread_position_in_grid]]) {
        uint2 o = gid * 2;
        float3 sum = float3(0.0);
        for (uint dy = 0; dy < 2; dy++) {
            for (uint dx = 0; dx < 2; dx++) {
                uint2 q = o + uint2(dx, dy);
                float3 c = clamp(src.read(q).rgb, 0.0, 1.0);
                float y = dot(c, float3(0.2126, 0.7152, 0.0722));
                yT.write(float4((16.0 + 219.0 * y + dither * tpdf(q, 0.0)) / 255.0, 0.0, 0.0, 0.0), q);
                sum += c;
            }
        }
        float3 a = sum * 0.25;
        float y = dot(a, float3(0.2126, 0.7152, 0.0722));
        float cb = (a.b - y) / 1.8556;
        float cr = (a.r - y) / 1.5748;
        cT.write(float4((128.0 + 224.0 * cb + dither * 0.7 * tpdf(gid, 13.0)) / 255.0,
                        (128.0 + 224.0 * cr + dither * 0.7 * tpdf(gid, 29.0)) / 255.0, 0.0, 0.0), gid);
    }

    // The 16-bit working image to the 8-bit BGRA of the preview (and tests).
    kernel void to_bgra(texture2d<float, access::read> src [[texture(0)]],
                        texture2d<float, access::write> dst [[texture(1)]],
                        constant float& dither [[buffer(0)]],
                        uint2 gid [[thread_position_in_grid]]) {
        float3 c = clamp(src.read(gid).rgb, 0.0, 1.0) * 255.0;
        c += dither * float3(tpdf(gid, 0.0), tpdf(gid, 17.0), tpdf(gid, 31.0));
        dst.write(float4(c / 255.0, 1.0), gid);
    }
    """
}
