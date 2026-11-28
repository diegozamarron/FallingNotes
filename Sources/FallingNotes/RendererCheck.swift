// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import CoreGraphics
import Foundation

/// Test hook (`FallingNotes --check-renderers song.mid`): draws the same frames with CoreGraphics (the reference)
/// and with Metal and reports how far apart they are. Run it after changing anything in the renderer.
/// Returns false if the Metal renderer is unavailable or has drifted from the reference.
func checkRenderers(song: Song) -> Bool {
    guard let gpu = MetalRenderer.shared else { print("Metal is not available"); return false }
    let (w, h) = (1280, 720)
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    var ok = true
    for mode in VisualMode.allCases {
        for (label, variant) in [("plain", false), ("faint part, hidden part, legend, short keyboard", true)] {
            for t in [3.0, 40.0, 100.0] {
                var style = Style()
                style.mode = mode
                style.trackColors = Palette.defaults
                if variant {
                    style.faint = [1]; style.hidden = [2]; style.fullKeyboard = false
                    style.legend = [LegendEntry(title: "Piano", color: Palette.defaults[0], faint: false),
                                    LegendEntry(title: "Strings", color: Palette.defaults[1], faint: true)]
                }
                let scene = buildScene(size: CGSize(width: w, height: h), videoTime: t, song: song, style: style)
                guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
                      let reference = ctx.data?.assumingMemoryBound(to: UInt8.self),
                      let metal = gpu.renderToBytes(scene, style: style) else { print("could not draw a frame"); return false }
                ctx.translateBy(x: 0, y: CGFloat(h))
                ctx.scaleBy(x: 1, y: -1)
                replay(scene, in: ctx, style: style)
                var total = 0, far = 0
                for i in 0..<(w * h * 4) {
                    let d = abs(Int(reference[i]) - Int(metal[i]))
                    total += d
                    if d > 16 { far += 1 }
                }
                let mean = Double(total) / Double(w * h * 4)
                let farShare = Double(far) / Double(w * h * 4)
                // Edges are anti-aliased slightly differently, so a few thousandths of the bytes may differ a lot.
                let pass = mean < 1 && farShare < 0.005
                ok = ok && pass
                print(String(format: "%@ %@ t=%.0f: mean difference %.3f, bytes off by more than 16: %.3f%% %@",
                             mode.rawValue, label, t, mean, farShare * 100, pass ? "ok" : "FAILED"))
            }
        }
    }
    return ok
}
