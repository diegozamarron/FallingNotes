// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import AVFoundation
import CoreGraphics
import CoreText
import Foundation
import ImageIO

// Things drawn on top of (or behind) the waterfall that aren't shapes: pictures, text, the background media.
// They all reach the renderers as `Picture` operations, so the CoreGraphics and Metal renderers share one description.

/// An image placed in the frame. `src` (in the image's pixels) selects the part shown, `dest` is where it goes.
struct Picture {
    var image: CGImage
    var dest: CGRect
    var src: CGRect?
    var alpha: CGFloat = 1
}

enum ScreenCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight, bottomLeft, bottomRight
    var id: String { rawValue }
    var label: String {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }
}

/// A title shown at the start of the video: fades in, stays, fades out.
struct TitleCard: Equatable {
    var title: String
    var subtitle: String
    var seconds: Double

    /// How visible the card is `time` seconds into the video (0...1).
    func opacity(at time: Double) -> Double {
        guard time >= 0, time < seconds else { return 0 }
        return min(time / 0.7, 1) * min((seconds - time) / 0.9, 1)
    }
}

/// A small mark that stays in a corner for the whole video: some text, a logo, or both.
struct Watermark: Equatable {
    var text: String
    var logo: CGImage?
    var logoID: String                // identifies the logo file in the render cache key
    var corner: ScreenCorner

    static func == (a: Watermark, b: Watermark) -> Bool {
        a.text == b.text && a.logoID == b.logoID && a.corner == b.corner
    }
}

/// Which keys the keyboard shows.
enum KeyboardRange: String, CaseIterable, Identifiable {
    case fit, keys88, keys76, keys61, keys49
    var id: String { rawValue }
    var label: String {
        switch self {
        case .fit: return "Fit to the song"
        case .keys88: return "88 keys"
        case .keys76: return "76 keys"
        case .keys61: return "61 keys"
        case .keys49: return "49 keys"
        }
    }
    /// Lowest and highest key of the standard keyboard of that size (nil: chosen from the song).
    var span: (lo: Int, hi: Int)? {
        switch self {
        case .fit: return nil
        case .keys88: return (21, 108)
        case .keys76: return (28, 103)
        case .keys61: return (36, 96)
        case .keys49: return (36, 84)
        }
    }
}

// MARK: - Text as images

/// Text drawn once with CoreText into a transparent image and kept, so each frame only places it.
enum TextImage {
    private static let lock = NSLock()
    private static var cache: [String: CGImage] = [:]

    /// `size` is the font size in pixels; the text is made smaller if it would be wider than `maxWidth`.
    static func make(_ text: String, size: CGFloat, color: CGColor = CGColor(gray: 1, alpha: 1), shadow: Bool = true,
                     maxWidth: CGFloat = .greatestFiniteMagnitude) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let key = "\(text)|\(Int(size.rounded()))|\(color.components ?? [])|\(shadow)|\(Int(min(maxWidth, 1e6)))"
        lock.lock()
        if let hit = cache[key] { lock.unlock(); return hit }
        lock.unlock()

        func line(_ s: CGFloat) -> (CTLine, CGFloat, CGFloat, CGFloat) {
            let font = CTFontCreateWithName("Helvetica Neue Medium" as CFString, s, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            ]
            let l = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
            var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
            let w = CGFloat(CTLineGetTypographicBounds(l, &ascent, &descent, &leading))
            return (l, w, ascent, descent)
        }
        var fontSize = size
        var (ctLine, width, ascent, descent) = line(fontSize)
        if width > maxWidth {
            fontSize *= maxWidth / width
            (ctLine, width, ascent, descent) = line(fontSize)
        }
        let pad = shadow ? fontSize * 0.5 : 2
        let w = Int(ceil(width + pad * 2)), h = Int(ceil(ascent + descent + pad * 2))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        if shadow {
            ctx.setShadow(offset: CGSize(width: 0, height: -fontSize * 0.06), blur: fontSize * 0.2,
                          color: CGColor(gray: 0, alpha: 0.75))
        }
        ctx.textPosition = CGPoint(x: pad, y: pad + descent)
        CTLineDraw(ctLine, ctx)
        guard let image = ctx.makeImage() else { return nil }
        lock.lock()
        if cache.count > 400 { cache.removeAll() }
        cache[key] = image
        lock.unlock()
        return image
    }
}

// MARK: - Background picture or video

/// A picture or a short video drawn behind the notes (dimmed). A video is decoded once into small frames kept in
/// memory and repeats when it is shorter than the song.
final class BackgroundMedia: @unchecked Sendable {
    let url: URL
    /// Identifies the file (and its state on disk) in the render cache key.
    let id: String
    private let frames: [CGImage]
    private let fps: Double

    init(url: URL, id: String, frames: [CGImage], fps: Double) {
        self.url = url; self.id = id; self.frames = frames; self.fps = fps
    }

    func frame(at time: Double) -> CGImage {
        guard frames.count > 1 else { return frames[0] }
        let index = Int((max(time, 0) * fps).rounded(.down)) % frames.count
        return frames[index]
    }

    /// Frames are kept small (this much memory in all); a long clip is thinned out to fit.
    private static let memoryBudget = 320 * 1024 * 1024
    private static let longSide = 640

    static func load(url: URL) async -> BackgroundMedia? {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let id = "\(url.path)|\((attrs?[.size] as? Int) ?? 0)|\((attrs?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0,
           let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary) {
            return BackgroundMedia(url: url, id: id, frames: [normalized(image, maxSide: 4096)], fps: 1)
        }
        return await loadVideo(url: url, id: id)
    }

    private static func loadVideo(url: URL, id: String) async -> BackgroundMedia? {
        let asset = AVURLAsset(url: url)
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize), let rate = try? await track.load(.nominalFrameRate),
              let duration = try? await asset.load(.duration), size.width > 0, size.height > 0 else { return nil }
        let scale = CGFloat(longSide) / max(size.width, size.height)
        let w = max(Int(size.width * min(scale, 1)) & ~1, 2), h = max(Int(size.height * min(scale, 1)) & ~1, 2)
        let sourceFPS = rate > 0 ? Double(rate) : 30
        let total = max(1, Int(duration.seconds * sourceFPS))
        let maxFrames = max(2, memoryBudget / (w * h * 4))
        let stride = max(1, Int(ceil(Double(total) / Double(maxFrames))))
        guard let reader = try? AVAssetReader(asset: asset) else { return nil }
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        reader.add(output)
        guard reader.startReading() else { return nil }
        var frames: [CGImage] = []
        var n = 0
        while let sample = output.copyNextSampleBuffer() {
            defer { n += 1 }
            guard n % stride == 0, let pixels = CMSampleBufferGetImageBuffer(sample) else { continue }
            CVPixelBufferLockBaseAddress(pixels, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
            guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pixels), width: CVPixelBufferGetWidth(pixels),
                                      height: CVPixelBufferGetHeight(pixels), bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(pixels), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                  let image = ctx.makeImage() else { continue }       // makeImage copies, so the buffer can be released
            frames.append(image)
        }
        guard !frames.isEmpty else { return nil }
        return BackgroundMedia(url: url, id: id, frames: frames, fps: sourceFPS / Double(stride))
    }

    /// Redraws the image in sRGB, no larger than `maxSide`, so every renderer receives the same pixels.
    private static func normalized(_ image: CGImage, maxSide: Int) -> CGImage {
        let scale = min(1, CGFloat(maxSide) / CGFloat(max(image.width, image.height)))
        let w = max(Int(CGFloat(image.width) * scale), 1), h = max(Int(CGFloat(image.height) * scale), 1)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? image
    }
}

/// The part of an image that fills a frame of the given size without stretching (the rest is cropped).
func coverCrop(of image: CGImage, fillingAspect frame: CGSize) -> CGRect {
    let iw = CGFloat(image.width), ih = CGFloat(image.height)
    let target = frame.width / frame.height
    if iw / ih > target {
        let w = ih * target
        return CGRect(x: (iw - w) / 2, y: 0, width: w, height: ih)
    }
    let h = iw / target
    return CGRect(x: 0, y: (ih - h) / 2, width: iw, height: h)
}

/// Loads a logo from an image file as an sRGB image no taller than needed for 4K.
func loadLogo(url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let ctx = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return ctx.makeImage()
}
