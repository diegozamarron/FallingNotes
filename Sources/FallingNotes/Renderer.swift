// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import CoreText
import CoreGraphics
import Foundation

struct Style {
    var fallSeconds: Double = 2.0
    var background: CGColor = CGColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1)
    var trackColors: [CGColor] = Palette.defaults
    var keyboard: KeyboardRange = .keys88
    var glow = true
    /// Louder notes are brighter, softer ones dimmer.
    var velocity = false
    /// Faint lines at every beat, stronger at every measure.
    var gridLines = false
    /// The note's name on each white key.
    var noteNames = false
    /// A picture or video behind the notes, dimmed by `backgroundDim` (0...1) towards the background colour.
    var backgroundMedia: BackgroundMedia?
    var backgroundDim: CGFloat = 0.55
    var titleCard: TitleCard?
    var watermark: Watermark?
    var hidden: Set<Int> = []          // part indices that are not drawn
    var faint: Set<Int> = []           // part indices drawn translucent behind the others
    var faintOpacity: CGFloat = 0.3
    /// The key: one line per instrument (colour + title). Empty = no key.
    var legend: [LegendEntry] = []
    var legendCorner: LegendCorner = .topLeft
    var mode: VisualMode = .simple
    /// How long a key takes to fade out after its note ends (Polished and Cinematic).
    var keyFade: Double = 0.3
    /// Where each part stands in the instrument list (0 = top). Where notes overlap, the one nearer the top is drawn
    /// on top and lights the key. Empty = by start time only (the later note on top).
    var rank: [Int] = []

    func rank(of part: Int) -> Int { rank.indices.contains(part) ? rank[part] : part }

    func color(_ index: Int) -> CGColor {
        trackColors.isEmpty ? Palette.defaults[0] : trackColors[index % trackColors.count]
    }
}

/// How elaborate the video looks. Simple is the plain, very readable look; the others add depth and effects.
enum VisualMode: String, CaseIterable, Identifiable {
    case simple, polished, cinematic
    var id: String { rawValue }
    var label: String {
        switch self {
        case .simple: return "Simple"
        case .polished: return "Polished"
        case .cinematic: return "Cinematic"
        }
    }
    var detail: String {
        switch self {
        case .simple: return "Flat colours. Clean and very readable."
        case .polished: return "Clean flat notes, glossy keys, a soft gradient background and a fade at the top."
        case .cinematic: return "Polished with the keyboard as the light source: notes come out of the dark, sounding keys glow, the lighting slowly shifts colour, embers on note starts, soft vignette. For presentations and videos."
        }
    }
}

struct LegendEntry: Equatable {
    var title: String
    var color: CGColor
    var faint: Bool
}

enum LegendCorner: String, CaseIterable, Identifiable {
    case topLeft, topRight
    var id: String { rawValue }
    var label: String { self == .topLeft ? "Top left" : "Top right" }
}

enum Palette {
    /// Note colours. The first three are the defaults: Synthesia-style lime green and sky blue, plus a warm
    /// coral-orange as the third (it's opposite blue on the colour wheel, so it stands out against both).
    static let named: [(name: String, color: CGColor)] = [
        ("Green", CGColor(srgbRed: 0.47, green: 0.84, blue: 0.27, alpha: 1)),
        ("Blue", CGColor(srgbRed: 0.27, green: 0.58, blue: 0.96, alpha: 1)),
        ("Coral Orange", CGColor(srgbRed: 1.00, green: 0.56, blue: 0.30, alpha: 1)),
        ("Pink", CGColor(srgbRed: 1.00, green: 0.38, blue: 0.62, alpha: 1)),
        ("Purple", CGColor(srgbRed: 0.70, green: 0.48, blue: 1.00, alpha: 1)),
        ("Yellow", CGColor(srgbRed: 1.00, green: 0.88, blue: 0.30, alpha: 1)),
        ("Teal", CGColor(srgbRed: 0.25, green: 0.85, blue: 0.85, alpha: 1)),
        ("Red", CGColor(srgbRed: 1.00, green: 0.35, blue: 0.35, alpha: 1)),
    ]
    static let defaults: [CGColor] = named.map(\.color)

    /// Background choices (the first is the default).
    static let backgrounds: [(name: String, color: CGColor)] = [
        ("Midnight", CGColor(srgbRed: 0.05, green: 0.06, blue: 0.09, alpha: 1)),
        ("Black", CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)),
        ("Deep Navy", CGColor(srgbRed: 0.04, green: 0.07, blue: 0.16, alpha: 1)),
        ("Charcoal", CGColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)),
        ("Plum", CGColor(srgbRed: 0.10, green: 0.05, blue: 0.14, alpha: 1)),
        ("Forest", CGColor(srgbRed: 0.04, green: 0.10, blue: 0.08, alpha: 1)),
    ]
}

private func isBlack(_ p: Int) -> Bool { [1, 3, 6, 8, 10].contains(p % 12) }

/// Keyboard layout for a range of pitches (both ends are white keys).
struct KeyLayout {
    let lo: Int
    let hi: Int
    let width: CGFloat
    let whiteWidth: CGFloat
    private let whiteIndex: [Int]  // index = pitch - lo, value = number of white keys before it

    init(song: Song, keyboard: KeyboardRange, width: CGFloat) {
        var lo = 21, hi = 108
        if let span = keyboard.span {
            (lo, hi) = span
        } else {
            lo = (song.minPitch / 12) * 12
            hi = (song.maxPitch / 12) * 12 + 11
            // Keep at least 4 octaves so tiny pieces don't look huge.
            while hi - lo + 1 < 48 {
                if lo > 24 { lo -= 12 }
                if hi - lo + 1 < 48 && hi < 100 { hi += 12 }
                if lo <= 24 && hi >= 100 { break }
            }
            lo = max(21, lo)
            hi = min(108, hi)
        }
        while isBlack(lo) { lo += 1 }
        while isBlack(hi) { hi -= 1 }
        var idx: [Int] = []
        var count = 0
        for p in lo...hi {
            idx.append(count)
            if !isBlack(p) { count += 1 }
        }
        self.lo = lo
        self.hi = hi
        self.width = width
        self.whiteIndex = idx
        self.whiteWidth = width / CGFloat(max(count, 1))
    }

    func contains(_ pitch: Int) -> Bool { pitch >= lo && pitch <= hi }

    /// Left edge and width of the key (black keys are narrower and straddle two white keys).
    func keyX(_ pitch: Int) -> (x: CGFloat, w: CGFloat, black: Bool) {
        let i = whiteIndex[pitch - lo]
        if isBlack(pitch) {
            let bw = whiteWidth * 0.62
            return (CGFloat(i) * whiteWidth - bw / 2, bw, true)
        }
        return (CGFloat(i) * whiteWidth, whiteWidth, false)
    }
}

private func lowerBound(_ notes: [Note], start: Double) -> Int {
    var lo = 0, hi = notes.count
    while lo < hi {
        let mid = (lo + hi) / 2
        if notes[mid].start < start { lo = mid + 1 } else { hi = mid }
    }
    return lo
}

private func lighten(_ c: CGColor, _ amount: CGFloat) -> CGColor {
    let comps = c.components ?? [1, 1, 1, 1]
    guard comps.count >= 3 else { return c }
    return CGColor(srgbRed: comps[0] + (1 - comps[0]) * amount,
                   green: comps[1] + (1 - comps[1]) * amount,
                   blue: comps[2] + (1 - comps[2]) * amount, alpha: 1)
}

private func darken(_ c: CGColor, _ amount: CGFloat) -> CGColor {
    let comps = c.components ?? [1, 1, 1, 1]
    guard comps.count >= 3 else { return c }
    return CGColor(srgbRed: comps[0] * (1 - amount), green: comps[1] * (1 - amount),
                   blue: comps[2] * (1 - amount), alpha: 1)
}

private let srgb = CGColorSpace(name: CGColorSpace.sRGB)!

/// Fills the current clip with a linear gradient.
private func fillGradient(_ ctx: CGContext, _ colors: [CGColor], from a: CGPoint, to b: CGPoint, locations: [CGFloat]? = nil) {
    guard let g = CGGradient(colorsSpace: srgb, colors: colors as CFArray, locations: locations) else { return }
    ctx.drawLinearGradient(g, start: a, end: b, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

private func mix(_ a: CGColor, _ b: CGColor, _ f: CGFloat) -> CGColor {
    guard let x = a.components, let y = b.components, x.count >= 3, y.count >= 3 else { return b }
    return CGColor(srgbRed: x[0] + (y[0] - x[0]) * f, green: x[1] + (y[1] - x[1]) * f, blue: x[2] + (y[2] - x[2]) * f, alpha: 1)
}

private func gray(_ v: CGFloat, _ a: CGFloat = 1) -> CGColor { CGColor(srgbRed: v, green: v, blue: v, alpha: a) }

private func hsv(_ h: CGFloat, _ sat: CGFloat, _ v: CGFloat, _ a: CGFloat = 1) -> CGColor {
    let hh = (h - floor(h)) * 6
    let f = hh - floor(hh)
    let p = v * (1 - sat), q = v * (1 - sat * f), u = v * (1 - sat * (1 - f))
    let rgb: (CGFloat, CGFloat, CGFloat)
    switch Int(hh) {
    case 0: rgb = (v, u, p)
    case 1: rgb = (q, v, p)
    case 2: rgb = (p, v, u)
    case 3: rgb = (p, q, v)
    case 4: rgb = (u, p, v)
    default: rgb = (v, p, q)
    }
    return CGColor(srgbRed: rgb.0, green: rgb.1, blue: rgb.2, alpha: a)
}

/// A repeatable pseudo-random number in 0..<1, so effects look the same in the preview and in every exported piece.
private func hash01(_ a: Int, _ b: Int) -> CGFloat {
    var x = UInt64(truncatingIfNeeded: a) &* 0x9E3779B97F4A7C15 ^ UInt64(truncatingIfNeeded: b) &* 0xC2B2AE3D27D4EB4F
    x ^= x >> 29
    x = x &* 0xBF58476D1CE4E5B9
    x ^= x >> 32
    return CGFloat(x % 10000) / 10000
}

// MARK: - Scene description
//
// A frame is first described as a list of simple drawing operations (`FrameScene`), by `buildScene`. Two backends draw
// that list: `replay` (CoreGraphics, on the CPU) and `MetalRenderer` (on the GPU). The look is defined only once,
// here, so the two can't drift apart.

/// One filled shape. Which fields matter depends on `kind`.
struct Draw {
    enum Kind { case rect, rrect, linear, rrectLinear, radial, line }
    var kind: Kind = .rect
    var rect = CGRect.zero              // the shape; for `linear`/`radial` the region that is filled
    var radius: CGFloat = 0             // corner radius (rrect, rrectLinear)
    var colors: [CGColor] = []          // one colour, or the gradient's colours (2 or 3)
    var locs: [CGFloat] = []            // gradient stop positions (same count as colors)
    var y0: CGFloat = 0, y1: CGFloat = 0           // linear gradient axis (vertical)
    var center = CGPoint.zero, endRadius: CGFloat = 0   // radial gradient
    var extend = false                  // radial: keep the last colour beyond endRadius
    var stroke: CGColor?                // rrect outline
    var strokeWidth: CGFloat = 0
    var p0 = CGPoint.zero, p1 = CGPoint.zero, width: CGFloat = 0   // line with round caps
    var additive = false                // plusLighter blending
    var clip: CGRect?                   // nothing is drawn outside this
}

enum Op {
    case draw(Draw)
    /// Everything up to `endGroup` is drawn opaque into one group, then the group is faded as a whole.
    case beginGroup(alpha: CGFloat, clip: CGRect)
    case endGroup
    case legend
    case picture(Picture)
}

struct FrameScene {
    var size: CGSize
    var scale: CGFloat
    var ops: [Op] = []
}

/// Describes one frame. `videoTime` is the position on the preview/export timeline (0 = start of lead-in).
func buildScene(size: CGSize, videoTime: Double, song: Song, style: Style) -> FrameScene {
    let W = size.width, H = size.height
    let t = videoTime - Song.leadIn            // song time
    let scale = min(W, H) / 1080
    var scene = FrameScene(size: size, scale: scale)

    let layout = KeyLayout(song: song, keyboard: style.keyboard, width: W)
    let kbH = min(H * 0.18, layout.whiteWidth * 5.6)
    let waterH = H - kbH

    var clip: CGRect?
    var additive = false
    func emit(_ d: Draw) {
        var d = d
        d.clip = clip
        d.additive = additive
        scene.ops.append(.draw(d))
    }
    func rect(_ r: CGRect, _ c: CGColor) { emit(Draw(kind: .rect, rect: r, colors: [c])) }
    func rrect(_ r: CGRect, _ radius: CGFloat, _ c: CGColor, stroke: CGColor? = nil, strokeWidth: CGFloat = 0) {
        emit(Draw(kind: .rrect, rect: r, radius: radius, colors: [c], stroke: stroke, strokeWidth: strokeWidth))
    }
    /// Fills `r` with a vertical gradient running from `y0` to `y1` (and the end colours beyond them).
    func linear(_ r: CGRect, _ colors: [CGColor], y0: CGFloat, y1: CGFloat, locs: [CGFloat]? = nil) {
        emit(Draw(kind: .linear, rect: r, colors: colors, locs: locs ?? [0, 1], y0: y0, y1: y1))
    }
    func rrectLinear(_ r: CGRect, _ radius: CGFloat, _ colors: [CGColor], y0: CGFloat, y1: CGFloat, locs: [CGFloat]) {
        emit(Draw(kind: .rrectLinear, rect: r, radius: radius, colors: colors, locs: locs, y0: y0, y1: y1))
    }
    func radial(_ r: CGRect, center: CGPoint, radius: CGFloat, _ colors: [CGColor], locs: [CGFloat], extend: Bool) {
        emit(Draw(kind: .radial, rect: r, colors: colors, locs: locs, center: center, endRadius: radius, extend: extend))
    }
    func line(_ a: CGPoint, _ b: CGPoint, width: CGFloat, _ c: CGColor) {
        emit(Draw(kind: .line, colors: [c], p0: a, p1: b, width: width))
    }

    rect(CGRect(x: 0, y: 0, width: W, height: H), style.background)

    let rich = style.mode != .simple
    let cinematic = style.mode == .cinematic
    let bgTop = darken(style.background, 0.45)
    let water = CGRect(x: 0, y: 0, width: W, height: waterH)
    let hasMedia = style.backgroundMedia != nil
    if let media = style.backgroundMedia {
        // A picture or video behind everything, dimmed towards the background colour so the notes stay readable.
        let image = media.frame(at: videoTime)
        scene.ops.append(.picture(Picture(image: image, dest: CGRect(x: 0, y: 0, width: W, height: H),
                                          src: coverCrop(of: image, fillingAspect: size))))
        rect(water, style.background.copy(alpha: style.backgroundDim) ?? style.background)
    }
    if rich {
        clip = water
        if !hasMedia {
            linear(water, [bgTop, style.background, lighten(style.background, 0.06)],
                   y0: 0, y1: waterH, locs: [0, 0.55, 1])
        }
        if cinematic {
            // A quiet pool of light on the floor, where the keyboard is.
            radial(water, center: CGPoint(x: W / 2, y: waterH), radius: max(W * 0.55, waterH * 0.9),
                   [gray(1, 0.07), gray(1, 0)], locs: [0, 1], extend: false)
            // The light at the bottom slowly drifts through a few hues over the length of the song.
            let hue = 0.60 + 0.14 * CGFloat(sin(t * 0.08))
            linear(water, [hsv(hue, 0.7, 0.9, 0), hsv(hue, 0.7, 0.9, 0.16)], y0: waterH * 0.25, y1: waterH)
        }
        clip = nil
    }

    // Faint octave lines on the waterfall. Snapped to whole pixels and drawn as crisp rectangles: a thin,
    // faint, anti-aliased line sits across two pixel columns, which a video encoder renders as a shimmer.
    let lineW = max(1, scale.rounded())
    let octaveColor = CGColor(gray: 1, alpha: rich ? 0.11 : 0.08)
    for p in layout.lo...layout.hi where p % 12 == 0 {
        rect(CGRect(x: layout.keyX(p).x.rounded(), y: 0, width: lineW, height: waterH), octaveColor)
    }

    // Beat and measure lines, snapped to whole pixels like the octave lines.
    if style.gridLines {
        clip = water
        let barColor = CGColor(gray: 1, alpha: rich ? 0.16 : 0.13)
        let beatColor = CGColor(gray: 1, alpha: rich ? 0.055 : 0.05)
        var first = 0, end = song.grid.count
        while first < end {                         // the lines are in time order: find the first one in view
            let mid = (first + end) / 2
            if song.grid[mid].time < t - 0.1 { first = mid + 1 } else { end = mid }
        }
        for g in song.grid[first...] {
            if g.time > t + style.fallSeconds { break }
            let y = (waterH - CGFloat((g.time - t) / style.fallSeconds) * waterH).rounded()
            rect(CGRect(x: 0, y: y - (g.bar ? lineW : 0), width: W, height: lineW), g.bar ? barColor : beatColor)
        }
        clip = nil
    }

    // Falling notes.
    var activeColor = [CGColor?](repeating: nil, count: 128)
    var lit = [CGFloat](repeating: 0, count: 128)   // 1 while a key sounds, then fades out after it is released
    let release = rich ? max(style.keyFade, 0) : 0
    clip = water
    let notes = song.notes
    let firstIndex = lowerBound(notes, start: t - song.maxDuration - release - 0.01)
    let gap = max(1.5, 2.5 * scale)
    let strokeColors = style.trackColors.map { darken($0, 0.35) }
    let strokeW = max(1, 1.2 * scale)
    /// A note's colour: its instrument's, dimmer when it is played softly (if that is switched on).
    func colorOf(_ n: Note) -> CGColor {
        let base = style.color(n.part)
        return style.velocity ? darken(base, (1 - CGFloat(min(max(n.velocity, 1), 127)) / 127) * 0.6) : base
    }
    // Where instruments overlap, the one nearer the top of the list is drawn on top (and lights the key), so the notes
    // in view are drawn from the bottom of the list upwards; each instrument's own notes stay in start order.
    var lastIndex = firstIndex
    while lastIndex < notes.count, notes[lastIndex].start <= t + style.fallSeconds { lastIndex += 1 }
    var drawOrder = Array(firstIndex..<lastIndex)
    if !style.rank.isEmpty {
        drawOrder.sort { a, b in
            let (ra, rb) = (style.rank(of: notes[a].part), style.rank(of: notes[b].part))
            return ra != rb ? ra > rb : a < b
        }
    }
    // Two passes: faint background parts first (translucent, no glow, don't light keys), then the main parts on top.
    for pass in 0..<2 {
    if pass == 0 && style.faint.isEmpty { continue }
    if pass == 0 {
        // Draw the faint notes opaque into one group and fade the group as a whole, so overlapping
        // notes don't stack up and look brighter than the rest.
        scene.ops.append(.beginGroup(alpha: style.faintOpacity, clip: water))
    }
    for index in drawOrder {
        let n = notes[index]
        if release > 0, pass == 1, n.end < t, n.end >= t - release, layout.contains(n.pitch),
           !style.hidden.contains(n.part), !style.faint.contains(n.part) {
            // Just released: the key fades out instead of switching off.
            let amount = 1 - CGFloat((t - n.end) / release)
            if amount > lit[n.pitch] { lit[n.pitch] = amount; activeColor[n.pitch] = lighten(colorOf(n), 0.25) }
            continue
        }
        guard n.end >= t, layout.contains(n.pitch), !style.hidden.contains(n.part),
              style.faint.contains(n.part) == (pass == 0) else { continue }
        let isFaint = pass == 0
        let key = layout.keyX(n.pitch)
        let inset = key.w * 0.08
        let x = key.x + inset
        let w = key.w - inset * 2
        let yBottom = waterH - CGFloat((n.start - t) / style.fallSeconds) * waterH - gap / 2
        let yTop = waterH - CGFloat((n.end - t) / style.fallSeconds) * waterH + gap / 2
        let r = CGRect(x: x, y: yTop, width: w, height: max(yBottom - yTop, 4 * scale))
        let active = !isFaint && n.start <= t && t < n.end
        let base = colorOf(n)
        let color = active ? lighten(base, 0.25) : base
        if active { activeColor[n.pitch] = color; lit[n.pitch] = 1 }

        let radius = min(w * 0.28, 7 * scale, r.height / 2)
        if active && style.glow {
            // Cheap glow: a few translucent halos.
            let halos: [(CGFloat, CGFloat)] = cinematic
                ? [(14, 0.06), (8, 0.11), (4, 0.18)]
                : [(10, 0.10), (6, 0.14), (3, 0.22)]
            for (grow, alpha) in halos {
                let g = grow * scale
                let hr = r.insetBy(dx: -g, dy: -g)
                let hrad = min(radius + g, hr.width / 2, hr.height / 2)
                rrect(hr, hrad, base.copy(alpha: alpha) ?? base)
            }
        }
        if rich {
            // Clean: one flat colour, no outline or texture. Sounding notes are simply brighter.
            rrect(r, radius, color)
        } else {
            rrect(r, radius, color, stroke: strokeColors.isEmpty ? base : strokeColors[n.part % strokeColors.count],
                  strokeWidth: strokeW)
        }
    }
    if pass == 0 { scene.ops.append(.endGroup) }
    }

    if rich {
        // Depth: far notes sit dim in the dark and come into the light as they near the keyboard.
        let fadeH = waterH * (cinematic ? 0.72 : 0.10)
        let fade = CGRect(x: 0, y: 0, width: W, height: fadeH)
        if cinematic {
            linear(fade, [bgTop.copy(alpha: 0.88) ?? bgTop, bgTop.copy(alpha: 0.4) ?? bgTop, bgTop.copy(alpha: 0) ?? bgTop],
                   y0: 0, y1: fadeH, locs: [0, 0.55, 1])
        } else {
            linear(fade, [bgTop, bgTop.copy(alpha: 0) ?? bgTop], y0: 0, y1: fadeH)
        }
    }
    if cinematic {
        additive = true
        // The light the keys give off: a thin band along the strike line with a hot edge. On busy passages the
        // bands of neighbouring keys merge into one glow that follows the music.
        let bandH = max(24 * scale, waterH * 0.05)
        for p in layout.lo...layout.hi {
            guard let c = activeColor[p], lit[p] > 0 else { continue }
            let k = layout.keyX(p)
            let a = lit[p]
            linear(CGRect(x: k.x - k.w * 0.2, y: waterH - bandH, width: k.w * 1.4, height: bandH),
                   [c.copy(alpha: 0.6 * a) ?? c, c.copy(alpha: 0) ?? c], y0: waterH, y1: waterH - bandH)
            rect(CGRect(x: k.x, y: waterH - 2 * scale, width: k.w, height: 2 * scale), lighten(c, 0.6).copy(alpha: 0.9 * a) ?? c)
        }
        // Embers kicked up when a note starts. They behave like real ones: thrown up in a narrow cone at different
        // speeds, slowed by drag, pulled down by gravity, drawn as short streaks along their path (not dots),
        // hot white-yellow at first and cooling to the note's colour as they die.
        let maxLife = 0.6
        var j = lowerBound(notes, start: t - maxLife)
        var onsets = 0
        for q in j..<notes.count { if notes[q].start > t { break }; onsets += 1 }
        let emberCount = onsets > 40 ? 1 : (onsets > 15 ? 2 : 4)
        while j < notes.count, notes[j].start <= t {
            let n = notes[j]
            defer { j += 1 }
            guard layout.contains(n.pitch), !style.hidden.contains(n.part), !style.faint.contains(n.part) else { continue }
            let age = t - n.start
            let key = layout.keyX(n.pitch)
            let cool = lighten(style.color(n.part), 0.35)
            let hot = CGColor(srgbRed: 1, green: 0.93, blue: 0.75, alpha: 1)
            for q in 0..<emberCount {
                let life = 0.22 + Double(hash01(j, q * 5 + 3)) * (maxLife - 0.22)
                guard age < life else { continue }
                let spread = (hash01(j, q * 5 + 1) - 0.5) * 0.9              // radians off vertical
                let speed = (160 + hash01(j, q * 5 + 2) * hash01(j, q * 5 + 2) * 620) * scale   // mostly slow, a few fast
                let x0 = key.x + key.w * (0.25 + hash01(j, q * 5 + 4) * 0.5)
                func position(_ a: Double) -> CGPoint {
                    let d = CGFloat(1 - exp(-a * 3.2)) / 3.2                       // drag
                    let g = 0.5 * 520 * scale * CGFloat(a * a)                    // gravity
                    return CGPoint(x: x0 + sin(spread) * speed * d, y: waterH - 2 * scale - cos(spread) * speed * d + g)
                }
                let head = position(age), tail = position(max(age - 0.07, 0))
                let life01 = CGFloat(age / life)
                let size = (1.3 + hash01(j, q * 5 + 5) * 1.8) * scale
                line(tail, head, width: size * (1 - life01 * 0.5),
                     mix(hot, cool, min(1, life01 * 1.8)).copy(alpha: pow(1 - life01, 0.9)) ?? cool)
            }
        }
        additive = false
        // Vignette.
        radial(water, center: CGPoint(x: W / 2, y: waterH * 0.6), radius: hypot(W / 2, waterH * 0.7),
               [gray(0, 0), gray(0, 0), gray(0, 0.42)], locs: [0, 0.5, 1], extend: true)
    }
    clip = nil

    // Keyboard.
    let whiteTop = waterH
    let keyboard = CGRect(x: 0, y: whiteTop, width: W, height: kbH)
    if rich {
        linear(keyboard, [gray(0.99), gray(0.97), gray(0.84)], y0: whiteTop, y1: whiteTop + kbH, locs: [0, 0.6, 1])
    } else {
        rect(keyboard, CGColor(gray: 0.96, alpha: 1))
    }
    for p in layout.lo...layout.hi where !isBlack(p) {
        if var c = activeColor[p] {
            if lit[p] > 0 && lit[p] < 1 { c = mix(gray(0.97), c, lit[p]) }
            let k = layout.keyX(p)
            let kr = CGRect(x: k.x, y: whiteTop, width: k.w, height: kbH)
            if rich {
                linear(kr, [lighten(c, 0.15), c, darken(c, 0.18)], y0: whiteTop, y1: whiteTop + kbH, locs: [0, 0.5, 1])
            } else {
                rect(kr, c)
            }
        }
    }
    // Key separators: whole-pixel filled rects. A 1px stroke at a fractional x is bright where it lands on one
    // pixel column and half as bright where it straddles two, so neighbouring keys' outlines would alternate.
    let sepColor = rich ? gray(0.62) : CGColor(gray: 0.45, alpha: 1)
    let sepW = max(1, scale.rounded())
    for p in layout.lo...layout.hi where !isBlack(p) && p != layout.lo {
        rect(CGRect(x: layout.keyX(p).x.rounded(), y: whiteTop, width: sepW, height: kbH), sepColor)
    }

    if rich {
        // The felt strip casts a soft shadow onto the keys.
        linear(CGRect(x: 0, y: whiteTop, width: W, height: 14 * scale), [gray(0, 0.45), gray(0, 0)],
               y0: whiteTop, y1: whiteTop + 14 * scale)
    }
    let blackH = kbH * 0.62
    let blackRadius = 2.5 * scale
    for p in layout.lo...layout.hi where isBlack(p) {
        let k = layout.keyX(p)
        let bx = k.x.rounded(), bx2 = (k.x + k.w).rounded()
        let r = CGRect(x: bx, y: whiteTop, width: bx2 - bx, height: blackH)   // whole-pixel edges: same sharpness on every key
        let c: CGColor?, idle: Bool
        if let ac = activeColor[p] {
            c = lit[p] < 1 ? mix(gray(0.09), darken(ac, 0.25), lit[p]) : darken(ac, 0.25); idle = false
        } else { c = nil; idle = true }
        if rich {
            let col = c ?? gray(0.09)
            rrectLinear(r, blackRadius, idle ? [gray(0.26), gray(0.09), gray(0.03)] : [lighten(col, 0.1), col, darken(col, 0.4)],
                        y0: r.minY, y1: r.maxY, locs: [0, 0.6, 1])
            rect(CGRect(x: r.minX + r.width * 0.16, y: r.minY, width: r.width * 0.2, height: r.height * 0.86),
                 gray(1, idle ? 0.13 : 0.2))
        } else {
            rrect(r, blackRadius, c ?? CGColor(gray: 0.09, alpha: 1))
        }
    }
    if style.noteNames {
        let names = ["C", "", "D", "", "E", "F", "", "G", "", "A", "", "B"]
        let fontSize = min(layout.whiteWidth * 0.4, kbH * 0.15)
        if fontSize >= 6 {
            for p in layout.lo...layout.hi where !isBlack(p) {
                let label = p % 12 == 0 ? "C\(p / 12 - 1)" : names[p % 12]
                guard let image = TextImage.make(label, size: fontSize, color: gray(0.28), shadow: false) else { continue }
                let k = layout.keyX(p)
                let w = CGFloat(image.width), h = CGFloat(image.height)
                scene.ops.append(.picture(Picture(image: image, dest: CGRect(x: (k.x + (k.w - w) / 2).rounded(),
                                                                             y: (whiteTop + kbH - h - kbH * 0.03).rounded(),
                                                                             width: w, height: h))))
            }
        }
    }
    // Red felt strip along the top of the keys.
    let felt = CGRect(x: 0, y: whiteTop - 3 * scale, width: W, height: 3 * scale)
    if rich {
        linear(felt, [CGColor(srgbRed: 0.9, green: 0.16, blue: 0.2, alpha: 1), CGColor(srgbRed: 0.5, green: 0.05, blue: 0.09, alpha: 1)],
               y0: whiteTop - 3 * scale, y1: whiteTop)
    } else {
        rect(felt, CGColor(srgbRed: 0.72, green: 0.1, blue: 0.14, alpha: 1))
    }
    if !style.legend.isEmpty { scene.ops.append(.legend) }

    if let card = style.titleCard, case let opacity = card.opacity(at: videoTime), opacity > 0.001 {
        var y = waterH * 0.34
        if let image = TextImage.make(card.title, size: 72 * scale, maxWidth: W * 0.84) {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            scene.ops.append(.picture(Picture(image: image, dest: CGRect(x: ((W - w) / 2).rounded(), y: (y - h / 2).rounded(), width: w, height: h),
                                              alpha: CGFloat(opacity))))
            y += h * 0.62
        }
        if let image = TextImage.make(card.subtitle, size: 34 * scale, color: gray(1, 0.85), maxWidth: W * 0.8) {
            let w = CGFloat(image.width), h = CGFloat(image.height)
            scene.ops.append(.picture(Picture(image: image, dest: CGRect(x: ((W - w) / 2).rounded(), y: (y - h / 2).rounded(), width: w, height: h),
                                              alpha: CGFloat(opacity))))
        }
    }
    if let mark = style.watermark {
        let margin = 26 * scale, gap = 12 * scale
        let text = TextImage.make(mark.text, size: 26 * scale, color: gray(1, 0.95), maxWidth: W * 0.4)
        var logoSize = CGSize.zero
        if let logo = mark.logo {
            let h = min(70 * scale, waterH * 0.2)
            logoSize = CGSize(width: min(CGFloat(logo.width) / CGFloat(logo.height) * h, W * 0.25), height: h)
        }
        let textW = text.map { CGFloat($0.width) } ?? 0, textH = text.map { CGFloat($0.height) } ?? 0
        let total = logoSize.width + (logoSize.width > 0 && textW > 0 ? gap : 0) + textW
        let rowH = max(logoSize.height, textH)
        let right = mark.corner == .topRight || mark.corner == .bottomRight
        let x0 = right ? W - margin - total : margin
        let y0 = (mark.corner == .topLeft || mark.corner == .topRight) ? margin : waterH - margin - rowH
        var x = x0
        if let logo = mark.logo, logoSize.width > 0 {
            scene.ops.append(.picture(Picture(image: logo, dest: CGRect(x: x.rounded(), y: (y0 + (rowH - logoSize.height) / 2).rounded(),
                                                                        width: logoSize.width, height: logoSize.height), alpha: 0.85)))
            x += logoSize.width + gap
        }
        if let text {
            scene.ops.append(.picture(Picture(image: text, dest: CGRect(x: x.rounded(), y: (y0 + (rowH - textH) / 2).rounded(),
                                                                        width: textW, height: textH), alpha: 0.85)))
        }
    }
    return scene
}

/// Draws one frame with CoreGraphics. `ctx` must use a top-left origin (y grows downward).
/// `videoTime` is the position on the preview/export timeline (0 = start of lead-in).
func drawFrame(_ ctx: CGContext, size: CGSize, videoTime: Double, song: Song, style: Style) {
    let scene = buildScene(size: size, videoTime: videoTime, song: song, style: style)
    replay(scene, in: ctx, style: style)
}

/// Draws a scene with CoreGraphics. The reference rendering: the Metal renderer is checked against this.
func replay(_ scene: FrameScene, in ctx: CGContext, style: Style) {
    ctx.saveGState()
    var clip: CGRect?
    var additive = false
    var inGroup = false
    /// Puts the graphics state back to "no clip, normal blending", then applies what the next shape needs.
    func apply(_ newClip: CGRect?, _ newAdditive: Bool) {
        if inGroup { return }       // inside a group the state must stay as it was when the group began
        if newClip == clip && newAdditive == additive { return }
        ctx.restoreGState()
        ctx.saveGState()
        if let newClip { ctx.clip(to: newClip) }
        if newAdditive { ctx.setBlendMode(.plusLighter) }
        clip = newClip
        additive = newAdditive
    }
    for op in scene.ops {
        switch op {
        case .beginGroup(let alpha, let groupClip):
            apply(groupClip, false)
            ctx.setAlpha(alpha)
            ctx.beginTransparencyLayer(auxiliaryInfo: nil)
            ctx.setAlpha(1)
            inGroup = true
        case .endGroup:
            ctx.endTransparencyLayer()
            inGroup = false
            ctx.restoreGState()      // also drops the group's alpha
            ctx.saveGState()
            clip = nil; additive = false
        case .legend:
            apply(nil, false)
            drawLegend(ctx, size: scene.size, scale: scene.scale, style: style)
        case .picture(let p):
            apply(nil, false)
            ctx.saveGState()
            ctx.setAlpha(p.alpha)
            ctx.interpolationQuality = .high
            // The context's origin is the top left, so the image has to be flipped back upright.
            ctx.translateBy(x: p.dest.minX, y: p.dest.maxY)
            ctx.scaleBy(x: 1, y: -1)
            let shown = p.src.flatMap { p.image.cropping(to: $0) } ?? p.image
            ctx.draw(shown, in: CGRect(x: 0, y: 0, width: p.dest.width, height: p.dest.height))
            ctx.restoreGState()
        case .draw(let d):
            apply(d.clip, d.additive)
            switch d.kind {
            case .rect:
                ctx.setFillColor(d.colors[0])
                ctx.fill(d.rect)
            case .rrect:
                ctx.setFillColor(d.colors[0])
                ctx.addPath(CGPath(roundedRect: d.rect, cornerWidth: d.radius, cornerHeight: d.radius, transform: nil))
                if let stroke = d.stroke {
                    ctx.setStrokeColor(stroke)
                    ctx.setLineWidth(d.strokeWidth)
                    ctx.drawPath(using: .fillStroke)
                } else {
                    ctx.fillPath()
                }
            case .linear:
                ctx.saveGState()
                ctx.clip(to: d.rect)
                fillGradient(ctx, d.colors, from: CGPoint(x: 0, y: d.y0), to: CGPoint(x: 0, y: d.y1), locations: d.locs)
                ctx.restoreGState()
            case .rrectLinear:
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: d.rect, cornerWidth: d.radius, cornerHeight: d.radius, transform: nil))
                ctx.clip()
                fillGradient(ctx, d.colors, from: CGPoint(x: 0, y: d.y0), to: CGPoint(x: 0, y: d.y1), locations: d.locs)
                ctx.restoreGState()
            case .radial:
                guard let g = CGGradient(colorsSpace: srgb, colors: d.colors as CFArray, locations: d.locs) else { break }
                ctx.saveGState()
                ctx.clip(to: d.rect)
                ctx.drawRadialGradient(g, startCenter: d.center, startRadius: 0, endCenter: d.center, endRadius: d.endRadius,
                                       options: d.extend ? [.drawsAfterEndLocation] : [])
                ctx.restoreGState()
            case .line:
                ctx.setLineCap(.round)
                ctx.setStrokeColor(d.colors[0])
                ctx.setLineWidth(d.width)
                ctx.move(to: d.p0)
                ctx.addLine(to: d.p1)
                ctx.strokePath()
            }
        }
    }
    ctx.restoreGState()
}

/// The key: a rounded panel with a colour swatch and a title for each instrument. `ctx` has a top-left origin.
func drawLegend(_ ctx: CGContext, size: CGSize, scale: CGFloat, style: Style) {
    let fontSize = 22 * scale
    let font = CTFontCreateWithName("Helvetica Neue Medium" as CFString, fontSize, nil)
    let rowH = fontSize * 1.55
    let pad = 14 * scale
    let swatch = fontSize * 0.8
    let gapX = 10 * scale

    var lines: [(CTLine, CGFloat)] = []
    var textW: CGFloat = 0
    for e in style.legend {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: e.faint ? 0.6 : 0.95),
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: e.title, attributes: attrs))
        var ascent: CGFloat = 0, descent: CGFloat = 0, leading: CGFloat = 0
        let w = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, &leading))
        lines.append((line, ascent))
        textW = max(textW, w)
    }
    let panelW = min(pad * 2 + swatch + gapX + textW, size.width * 0.5)
    let panelH = pad * 2 + rowH * CGFloat(lines.count) - (rowH - swatch)
    let margin = 20 * scale
    let x0 = style.legendCorner == .topLeft ? margin : size.width - margin - panelW
    let y0 = margin

    let panel = CGPath(roundedRect: CGRect(x: x0, y: y0, width: panelW, height: panelH),
                       cornerWidth: 12 * scale, cornerHeight: 12 * scale, transform: nil)
    ctx.addPath(panel)
    ctx.setFillColor(CGColor(gray: 0, alpha: 0.55))
    ctx.fillPath()
    ctx.addPath(panel)
    ctx.setStrokeColor(CGColor(gray: 1, alpha: 0.12))
    ctx.setLineWidth(max(1, scale))
    ctx.strokePath()

    ctx.saveGState()
    ctx.clip(to: CGRect(x: x0, y: y0, width: panelW, height: panelH))
    for (i, e) in style.legend.enumerated() {
        let rowTop = y0 + pad + rowH * CGFloat(i)
        let r = CGRect(x: x0 + pad, y: rowTop, width: swatch, height: swatch)
        ctx.setFillColor(e.faint ? (e.color.copy(alpha: max(0.3, style.faintOpacity + 0.2)) ?? e.color) : e.color)
        ctx.addPath(CGPath(roundedRect: r, cornerWidth: swatch * 0.28, cornerHeight: swatch * 0.28, transform: nil))
        ctx.fillPath()

        // Text in a flipped coordinate system (the context's origin is the top left).
        let (line, ascent) = lines[i]
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x0 + pad + swatch + gapX, y: rowTop + swatch / 2 + ascent * 0.36)
        CTLineDraw(line, ctx)
    }
    ctx.restoreGState()
}
