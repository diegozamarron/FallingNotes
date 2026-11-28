// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import SwiftUI
import Foundation

/// The standard About window (name, version and the copyright line come from the app's Info.plist) plus a credit.
@MainActor func showAboutPanel() {
    let centered = NSMutableParagraphStyle()
    centered.alignment = .center
    let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .paragraphStyle: centered,
                                               .foregroundColor: NSColor.secondaryLabelColor]
    let credits = NSMutableAttributedString(string: "Made by Diego Zamarron\n",
                                            attributes: [.font: NSFont.systemFont(ofSize: 13, weight: .semibold),
                                                         .paragraphStyle: centered, .foregroundColor: NSColor.labelColor])
    credits.append(NSAttributedString(string: "zamarron.com",
                                      attributes: body.merging([.link: URL(string: "https://zamarron.com")!]) { $1 }))
    credits.append(NSAttributedString(string: "\nSource code and license: ", attributes: body))
    credits.append(NSAttributedString(string: "github.com/diegozamarron/FallingNotes",
                                      attributes: body.merging([.link: URL(string: "https://github.com/diegozamarron/FallingNotes")!]) { $1 }))
    credits.append(NSAttributedString(string: "\nFree software under the GNU GPL v3 or later. Includes the x264 encoder.", attributes: body))
    NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
}

struct FallingNotesApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Also put the app's colours into the system colour panel's "Color Palettes" tab, for "Custom…" pickers.
        let list = NSColorList(name: "Falling Notes")
        for (name, color) in Palette.named + Palette.backgrounds {
            if let c = NSColor(cgColor: color) { list.setColor(c, forKey: name) }
        }
        NSColorPanel.shared.attachColorList(list)
    }

    var body: some Scene {
        // A single-instance Window, not a WindowGroup: this app has one shared model and one preview, so extra
        // windows (new-window commands, restored windows, one per opened file) would each run a full copy of the
        // UI and its render loop.
        Window("Falling Notes", id: "main") {
            ContentView()
                .environmentObject(model)
                .onOpenURL { model.launchedWithFile = true; model.load(url: $0) }
                .onAppear {
                    _ = model.installKeyHandling()
                    // Pick up where you left off, unless the app was started to open a particular file.
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if !CommandLine.arguments.contains("--autoexport") { model.reopenLastSong() } }
                    // Testing hook: `open -a FallingNotes.app file.mid --args --autoplay`
                    if CommandLine.arguments.contains("--autoplay") {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { model.play() }
                    }
                    // Testing hook: runs a real GUI-path export and reports the longest main-thread stall
                    // (how long the window would have frozen): `--autoexport /path/out.mp4`
                    let args = CommandLine.arguments
                    if let i = args.firstIndex(of: "--autoexport"), args.count > i + 1 {
                        let out = URL(fileURLWithPath: args[i + 1])
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            var last = CFAbsoluteTimeGetCurrent(), worst = 0.0
                            let started = last
                            model.startExport(to: out)
                            Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { timer in
                                let now = CFAbsoluteTimeGetCurrent()
                                worst = max(worst, now - last - 0.01)
                                last = now
                                if model.exportProgress == nil {
                                    timer.invalidate()
                                    let o = model.exportOptions
                                    let est = ByteCountFormatter.string(
                                        fromByteCount: Int64(o.estimatedBytes(of: model.song!)), countStyle: .file)
                                    print(String(format: "export took %.1fs; longest main-thread stall %.0f ms; %@ (estimate was %@)",
                                                 now - started, worst * 1000, model.lastExportSummary ?? "no summary", est))
                                    fflush(stdout)
                                    exit(0)
                                }
                            }
                        }
                    }
                }
        }
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About Falling Notes") { showAboutPanel() }
            }
            CommandGroup(replacing: .newItem) {
                Button("Open MIDI File…") { model.openPanel() }
                    .keyboardShortcut("o")
                Menu("Open Recent") {
                    ForEach(model.recentFiles, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) { model.load(url: url) }
                    }
                    Divider()
                    Button("Clear Menu") { model.clearRecents() }.disabled(model.recentFiles.isEmpty)
                }
                Button(model.exportProgress == nil ? "Export Video…" : "Add to Export Queue…") { model.startExport() }
                    .keyboardShortcut("e")
                    .disabled(model.song == nil)
                Button("Export Several Files…") { model.chooseFilesToExport() }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Export Audio Only…") { model.exportAudio() }
                    .disabled(model.song == nil || model.exportingAudio)
                Button("Save Frame as PNG…") { model.saveFrame() }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(model.song == nil)
            }
            CommandGroup(after: .sidebar) {
                Button(model.showSidebar ? "Hide Sidebar" : "Show Sidebar") { model.showSidebar.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
            }
        }
    }
}

// Testing hook: renders the real window offscreen to a PNG.
//   FallingNotes --snapshot in.mid out.png [--autogroup] [--select 0,1] [--collapse] [--expand]
if let i = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > i + 2 {
    let args = CommandLine.arguments
    MainActor.assumeIsolated {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let model = AppModel()
        model.load(url: URL(fileURLWithPath: args[i + 1]), remember: false)
        if args.contains("--autogroup") { model.autoGroup() }
        if let s = args.firstIndex(of: "--select"), args.count > s + 1 {
            model.selection = Set(args[s + 1].split(separator: ",").compactMap { Int($0) })
        }
        let host = NSHostingView(rootView: ContentView().environmentObject(model))
        model.seek(to: 30)    // show some notes instead of the empty lead-in
        let size = NSSize(width: 1200, height: args.contains("--tall") ? 1900 : 800)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(1.2))
        host.layoutSubtreeIfNeeded()
        if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: args[i + 2]))
            print("wrote \(args[i + 2])")
        }
        exit(0)
    }
}

// Testing hook: checks the group/selection operations. FallingNotes --selftest in.mid
if let i = CommandLine.arguments.firstIndex(of: "--selftest"), CommandLine.arguments.count > i + 1 {
    MainActor.assumeIsolated {
        // The test must not touch what the app has remembered for this file: start clean, and put it back at the end.
        let songKey = "song.v1." + URL(fileURLWithPath: CommandLine.arguments[i + 1]).standardizedFileURL.path
        let remembered = UserDefaults.standard.data(forKey: songKey)
        UserDefaults.standard.removeObject(forKey: songKey)
        let m = AppModel()
        m.load(url: URL(fileURLWithPath: CommandLine.arguments[i + 1]), remember: false)
        @MainActor func vols(_ ix: [Int]) -> String { ix.map { String(format: "%.2f", m.parts[$0].volume) }.joined(separator: " ") }
        m.setVolume(0, 1.0); m.setVolume(1, 0.5); m.setVolume(2, 0.8)
        print("before            volumes: \(vols([0, 1, 2]))  avg \(String(format: "%.2f", m.averageVolume([0, 1, 2])))")
        m.scaleVolumes([0, 1, 2], toAverage: 0.4)
        print("group -> avg 0.40 volumes: \(vols([0, 1, 2]))  avg \(String(format: "%.2f", m.averageVolume([0, 1, 2])))  (ratios kept)")
        m.scaleVolumes([0, 1, 2], toAverage: 1.5)
        print("group -> avg 1.50 volumes: \(vols([0, 1, 2]))  (each member capped at 1.50)")
        m.autoGroup()
        print("auto-group: " + m.groups.map { "\($0.name)=\($0.members)" }.joined(separator: ", "))
        let gid = m.createGroup(from: [0, 5], name: "Mix")
        print("after moving parts 0,5 into 'Mix': " + m.groups.map { "\($0.name)=\($0.members)" }.joined(separator: ", "))
        m.setLook([0, 5], .faint); m.setAudible([0, 5], false)
        print("bulk look/audible -> parts 0,5: \(m.parts[0].look)/\(m.parts[0].audible), \(m.parts[5].look)/\(m.parts[5].audible); part 1: \(m.parts[1].look)/\(m.parts[1].audible)")
        print("common look of [0,1] = \(String(describing: m.commonLook([0, 1]))) (nil = differ)")
        m.setProgram([0, 1], 41)
        print("bulk instrument -> \(m.parts[0].program), \(m.parts[1].program) (41 = Viola)")
        m.ungroup(gid!)
        print("after ungroup: " + m.groups.map { "\($0.name)=\($0.members)" }.joined(separator: ", "))

        // Solo: only the soloed instrument is heard, and muting is remembered underneath.
        m.setAudible([0, 1, 2], true); m.setSolo(1, true)
        print("solo part 1 -> heard: \(m.parts.indices.prefix(3).map { m.effectiveAudible($0) })  (expect false true false)")
        m.setSolo(1, false)
        print("solo off -> heard: \(m.parts.indices.prefix(3).map { m.effectiveAudible($0) })  (expect true true true)")

        // Transpose and speed change the notes the preview, audio and export all use.
        let before = m.song!
        m.setTranspose(2); m.setTempo(2)
        let after = m.song!
        let pitched = before.notes.firstIndex { !before.parts[$0.part].isDrums }!
        print("transpose +2, speed 2x: pitch \(before.notes[pitched].pitch) -> \(after.notes[pitched].pitch), start \(before.notes[pitched].start) -> \(after.notes[pitched].start), length \(String(format: "%.1f", before.duration)) -> \(String(format: "%.1f", after.duration))")

        // Remembered per song: colours, titles, volumes, groups, transpose and speed come back after reopening the file.
        m.parts[0].title = "Remembered"; m.setVolume(0, 0.7); m.parts[1].color = .pink
        m.saveSongSettings()
        let m2 = AppModel()
        m2.load(url: URL(fileURLWithPath: CommandLine.arguments[i + 1]), remember: false)
        print("reopened: title \(m2.parts[0].title), volume \(m2.parts[0].volume), transpose \(m2.transpose), speed \(m2.tempo), groups \(m2.groups.count), color kept \(m2.commonColor([1]).flatMap { NSColor($0).usingColorSpace(.sRGB) }.map { abs($0.redComponent - NSColor.systemPink.usingColorSpace(.sRGB)!.redComponent) < 0.01 } ?? false)")

        // Reordering: the key lists instruments in list order; only instruments sharing a list can swap.
        m.groups = []; m.setLook(Array(m.parts.indices), .shown); m.showKey = true
        m.move(3, onto: 0)
        print("move part 3 to the top -> order \(m.displayOrder), key: \(m.style.legend.map(\.title).prefix(3))")
        m.nudge(3, by: 1)
        print("nudge down -> \(m.displayOrder.prefix(3))")
        m.createGroup(from: [5, 6], name: "G")
        print("grouped 5,6 -> \(m.displayOrder); across lists refused: \(!m.canReorder(0, with: 5))")

        // Precedence: where two instruments play the same key at once, the one nearer the top of the list ends up on top.
        let shown = m.song!, count = m.parts.count
        let notes = shown.notes
        var pair: (Note, Note)?
        search: for (k, a) in notes.enumerated() {
            for b in notes[(k + 1)...].prefix(400) where b.pitch == a.pitch && b.part != a.part && b.start < a.end - 0.2 {
                pair = (a, b); break search
            }
            if k > 2000 { break }
        }
        if let (a, b) = pair {
            var style = Style()
            style.trackColors = (0..<count).map { CGColor(srgbRed: CGFloat($0) / 10, green: 0.5, blue: 0.2, alpha: 1) }
            func lastDrawn(_ part: Int, _ rank: [Int]) -> Int {
                style.rank = rank
                let scene = buildScene(size: CGSize(width: 1280, height: 720), videoTime: Song.leadIn + a.start - 0.5, song: shown, style: style)
                return scene.ops.lastIndex { op in
                    if case .draw(let d) = op, d.kind == .rrect, let c = d.colors.first { return c == style.color(part) }
                    return false
                } ?? -1
            }
            var upright = Array(0..<count), flipped = upright
            upright[a.part] = 0; upright[b.part] = 1; flipped[a.part] = 1; flipped[b.part] = 0
            let aOnTop = lastDrawn(a.part, upright) > lastDrawn(b.part, upright)
            let bOnTop = lastDrawn(b.part, flipped) > lastDrawn(a.part, flipped)
            print("overlap of parts \(a.part) and \(b.part): top of list is drawn last: \(aOnTop && bOnTop)")
        } else { print("overlap check skipped: no overlapping notes found") }

        // Looks: everything survives a save and reload (as a preset does), and settings saved by older versions still load.
        m.noteNames = true; m.velocityBrightness = true; m.measureLines = true; m.keyboard = .keys61
        m.showWatermark = true; m.watermarkText = "mark"; m.masterVolume = 0.8; m.fadeOut = 3; m.resolution = .square
        let copy = AppModel()
        copy.apply(try! JSONDecoder().decode(LookSettings.self, from: JSONEncoder().encode(m.currentLook)))
        print("look round trip: \(copy.noteNames && copy.velocityBrightness && copy.measureLines && copy.keyboard == .keys61 && copy.showWatermark && copy.watermarkText == "mark" && copy.masterVolume == 0.8 && copy.fadeOut == 3 && copy.resolution == .square)")
        let old = #"{"visualMode":"cinematic","resolution":"p1080","codec":"h264","encodingMode":"cpu","fps":30,"keyFade":0.3,"fallSeconds":2,"faintOpacity":0.3,"fullKeyboard":false,"glow":true,"includeAudio":true,"showKey":false,"keyCorner":"topLeft","background":[0.05,0.06,0.09]}"#
        copy.apply(try! JSONDecoder().decode(LookSettings.self, from: Data(old.utf8)))
        print("older settings: keyboard \(copy.keyboard.rawValue) (expect fit), extras off: \(!copy.noteNames && !copy.showWatermark)")

        // Beats and measures come from the file.
        print("grid: \(shown.grid.count) beats, \(shown.grid.filter(\.bar).count) measures, first beats \(shown.grid.prefix(4).map { String(format: "%.2f", $0.time) })")

        // Batch export prepares each file on a scratch model: no sound engine, and the open song stays as it is.
        let openSong = m.song?.url, openScrub = m.scrubTime, openRange = m.rangeIn
        let scratch = AppModel(scratch: true)
        scratch.apply(m.currentLook, loadMedia: false)
        scratch.load(url: URL(fileURLWithPath: CommandLine.arguments[i + 1]), remember: false)
        let job = scratch.makeJob(to: URL(fileURLWithPath: "/tmp/never-written.mp4"))
        print("scratch model: job ready \(job != nil), no sound engine \(scratch.player == nil), open song untouched \(m.song?.url == openSong && m.scrubTime == openScrub && m.rangeIn == openRange)")

        // Export range: ends are kept in order and snap back to "whole song" at the edges.
        m.setRangeIn(10); m.setRangeOut(25)
        print("range \(String(describing: m.rangeIn)) to \(String(describing: m.rangeOut)), exports \(String(format: "%.1f", m.exportOptions.window(total: m.total).length)) s")
        m.setRangeOut(5)
        print("end before start -> start cleared: \(m.rangeIn == nil), end \(String(describing: m.rangeOut))")
        if let remembered { UserDefaults.standard.set(remembered, forKey: songKey) } else { UserDefaults.standard.removeObject(forKey: songKey) }
        exit(0)
    }
}

// Benchmark: FallingNotes --bench in.mid   (times parsing, audio setup and per-frame drawing)
if let i = CommandLine.arguments.firstIndex(of: "--bench"), CommandLine.arguments.count > i + 1 {
    func ms(_ block: () throws -> Void) rethrows -> Double {
        let t = CFAbsoluteTimeGetCurrent(); try block(); return (CFAbsoluteTimeGetCurrent() - t) * 1000
    }
    let url = URL(fileURLWithPath: CommandLine.arguments[i + 1])
    var song: Song!
    print(String(format: "parse            %7.0f ms", try ms { song = try MIDIParser.load(url: url) }))
    print("                 \(song.notes.count) notes, \(song.parts.count) parts")
    var player: AudioPlayer?
    print(String(format: "audio setup      %7.0f ms", try ms {
        player = try AudioPlayer(song: song, settings: .defaults(for: song)) }))
    _ = player
    var w = 1280, h = 720
    if let r = CommandLine.arguments.firstIndex(of: "--size"), CommandLine.arguments.count > r + 1 {
        let wh = CommandLine.arguments[r + 1].split(separator: "x").compactMap { Int($0) }
        if wh.count == 2 { (w, h) = (wh[0], wh[1]) }
    }
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(h)); ctx.scaleBy(x: 1, y: -1)
    let frames = 120
    let draw = ms {
        for f in 0..<frames {
            drawFrame(ctx, size: CGSize(width: w, height: h),
                      videoTime: Song.leadIn + Double(f) * song.duration / Double(frames), song: song, style: Style())
        }
    }
    print(String(format: "drawFrame (%dx%d) %7.2f ms/frame  = %.0f frames/s on one core", w, h, draw / Double(frames), 1000 * Double(frames) / draw))
    exit(0)
}

// Test hook: FallingNotes --check-renderers song.mid  (CoreGraphics against Metal; exit status 1 on drift)
if let i = CommandLine.arguments.firstIndex(of: "--check-renderers"), CommandLine.arguments.count > i + 1 {
    do {
        let song = try MIDIParser.load(url: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
        exit(checkRenderers(song: song) ? 0 : 1)
    } catch {
        print("Error: \(error.localizedDescription)")
        exit(1)
    }
}

// Headless mode for testing: FallingNotes --export in.mid out.mp4 [--fps 30] [--res 720|1080|2160|vertical] [--hevc] [--silent]
//   [--look simple|polished|cinematic] [--mode cpu|hardware] [--no-cache] [--bitrate-scale 1.0] ...
let args = CommandLine.arguments
if let i = args.firstIndex(of: "--export"), args.count > i + 2 {
    let input = URL(fileURLWithPath: args[i + 1])
    let output = URL(fileURLWithPath: args[i + 2])
    var options = ExportOptions()
    if let f = args.firstIndex(of: "--fps"), args.count > f + 1, let v = Int(args[f + 1]) { options.fps = v }
    if let r = args.firstIndex(of: "--res"), args.count > r + 1 {
        switch args[r + 1] {
        case "720": options.resolution = .p720
        case "2160": options.resolution = .p2160
        case "1440": options.resolution = .p1440
        case "square": options.resolution = .square
        case "vertical": options.resolution = .vertical
        default: options.resolution = .p1080
        }
    }
    if args.contains("--hevc") { options.codec = .hevc }
    if args.contains("--silent") { options.includeAudio = false }
    // --from 10 --to 40: only that part of the timeline (seconds on the preview's timeline, which starts with a 3 s lead-in)
    if let f = args.firstIndex(of: "--from"), args.count > f + 1, let v = Double(args[f + 1]) { options.from = v }
    if let t = args.firstIndex(of: "--to"), args.count > t + 1, let v = Double(args[t + 1]) { options.to = v }
    if let b = args.firstIndex(of: "--bitrate-scale"), args.count > b + 1, let v = Double(args[b + 1]) { options.bitrateScale = v }
    func list(_ flag: String) -> [Int] {
        guard let i = args.firstIndex(of: flag), args.count > i + 1 else { return [] }
        return args[i + 1].split(separator: ",").compactMap { Int($0) }
    }
    Task {
        do {
            var song = try MIDIParser.load(url: input)
            // --transpose 2 (semitones), --speed 1.25, --tail 4 (seconds of stillness after the last note)
            func number(_ flag: String) -> Double? {
                args.firstIndex(of: flag).flatMap { args.count > $0 + 1 ? Double(args[$0 + 1]) : nil }
            }
            song = song.adjusted(transpose: Int(number("--transpose") ?? 0), tempo: max(number("--speed") ?? 1, 0.1))
            if let t = number("--tail") { song.tail = max(t, 0) }
            print("Loaded \(song.notes.count) notes, \(String(format: "%.1f", song.duration))s")
            for (i, p) in song.parts.enumerated() {
                print("  part \(i): \(p.name) (track \(p.track), ch \(p.channel + 1), \(p.noteCount) notes)")
            }
            var style = Style()
            // --order 3,0,1,...: the instrument list's order, top first. The key follows it, and where instruments
            // overlap the one nearer the top is drawn on top. Without it, the later note is on top.
            var listed = Array(song.parts.indices)
            let wanted = list("--order")
            if Set(wanted) == Set(listed), wanted.count == listed.count {
                listed = wanted
                style.rank = song.parts.indices.map { wanted.firstIndex(of: $0)! }
            }
            // Extras: --velocity --grid --names --keyboard fit|88|76|61|49 --bg file --bg-dim 0.55 --card-title "…" --card-subtitle "…"
            //   --watermark "text" --logo file.png --corner topLeft|topRight|bottomLeft|bottomRight
            style.velocity = args.contains("--velocity")
            style.gridLines = args.contains("--grid")
            style.noteNames = args.contains("--names")
            func text(_ flag: String) -> String? { args.firstIndex(of: flag).flatMap { args.count > $0 + 1 ? args[$0 + 1] : nil } }
            if let k = text("--keyboard") { style.keyboard = KeyboardRange(rawValue: k == "fit" ? "fit" : "keys\(k)") ?? .keys88 }
            if let path = text("--bg") {
                guard let media = await BackgroundMedia.load(url: URL(fileURLWithPath: path)) else {
                    throw NSError(domain: "FallingNotes", code: 4, userInfo: [NSLocalizedDescriptionKey: "Couldn't use \(path) as a background."])
                }
                style.backgroundMedia = media
            }
            if let d = text("--bg-dim").flatMap(Double.init) { style.backgroundDim = CGFloat(min(max(d, 0), 0.95)) }
            if let title = text("--card-title") {
                style.titleCard = TitleCard(title: title, subtitle: text("--card-subtitle") ?? "", seconds: text("--card-seconds").flatMap(Double.init) ?? 5)
            }
            let logoPath = text("--logo")
            if let logoPath, loadLogo(url: URL(fileURLWithPath: logoPath)) == nil {
                throw NSError(domain: "FallingNotes", code: 5, userInfo: [NSLocalizedDescriptionKey: "Couldn't read the logo \(logoPath)."])
            }
            if text("--watermark") != nil || logoPath != nil {
                style.watermark = Watermark(text: text("--watermark") ?? "", logo: logoPath.flatMap { loadLogo(url: URL(fileURLWithPath: $0)) },
                                            logoID: logoPath ?? "", corner: text("--corner").flatMap(ScreenCorner.init) ?? .topRight)
            }
            style.hidden = Set(list("--hide"))
            style.faint = Set(list("--faint"))
            if let l = args.firstIndex(of: "--look"), args.count > l + 1, let m = VisualMode(rawValue: args[l + 1]) { style.mode = m }
            var audio = AudioSettings.defaults(for: song)
            for i in list("--mute") where i < audio.audible.count { audio.audible[i] = false }
            // --volume 0=0.5,2=1.2  (part index = gain, 1 is normal)
            audio.volumes = [Float](repeating: 1, count: song.parts.count)
            if let v = args.firstIndex(of: "--volume"), args.count > v + 1 {
                for pair in args[v + 1].split(separator: ",") {
                    let kv = pair.split(separator: "=")
                    if kv.count == 2, let i = Int(kv[0]), let g = Float(kv[1]), i < audio.volumes.count { audio.volumes[i] = g }
                }
            }
            audio.master = Float(number("--master") ?? 1)
            audio.fadeIn = number("--fade-in") ?? 0
            audio.fadeOut = number("--fade-out") ?? 0
            if let s = args.firstIndex(of: "--soundfont"), args.count > s + 1 {
                audio.soundFont = URL(fileURLWithPath: args[s + 1])
            }
            // --key [--key-right] [--title 0=Violin I,1=Cello]: a key listing each visible instrument
            if args.contains("--key") {
                var titles: [Int: String] = [:]
                if let t = args.firstIndex(of: "--title"), args.count > t + 1 {
                    for pair in args[t + 1].split(separator: ",") {
                        let kv = pair.split(separator: "=", maxSplits: 1)
                        if kv.count == 2, let i = Int(kv[0]) { titles[i] = String(kv[1]) }
                    }
                }
                for i in listed where !style.hidden.contains(i) {
                    style.legend.append(LegendEntry(title: titles[i] ?? song.parts[i].name, color: style.color(i),
                                                    faint: style.faint.contains(i)))
                }
                if args.contains("--key-right") { style.legendCorner = .topRight }
            }
            // --audio file.wav [--audio-offset 0.1]: use a recording instead of the synthesised instruments
            if let a = args.firstIndex(of: "--audio"), args.count > a + 1 {
                var custom = CustomAudio(url: URL(fileURLWithPath: args[a + 1]))
                if let o = args.firstIndex(of: "--audio-offset"), args.count > o + 1, let v = Double(args[o + 1]) { custom.offset = v }
                audio.custom = custom
            }
            let tick: @Sendable (Double) -> Void = { p in
                print(String(format: "\rprogress %.0f%%", p * 100), terminator: "")
                fflush(stdout)
            }
            if args.contains("--audio-only") {      // just the sound, as .m4a or .wav (by the file name's ending)
                let window = options.window(total: song.totalDuration)
                try await AudioPlayer.exportMix(song: song, settings: audio, to: output, from: window.start, duration: window.length)
                print("Wrote \(output.path)")
                exit(0)
            }
            // The same export the app does. --mode cpu|hardware picks the encoder; --no-cache re-encodes everything.
            var config = SegmentedExporter.plan(codec: options.codec,
                                                mode: args.firstIndex(of: "--mode").flatMap { args.count > $0 + 1 ? EncodingMode(rawValue: args[$0 + 1]) : nil } ?? .cpu)
            config.verbose = true
            if args.contains("--no-cache") { config.useCache = false }
            try await SegmentedExporter.export(song: song, style: style, audio: audio, options: options,
                                               config: config, to: output, progress: tick)
            print("\nWrote \(output.path)")
            exit(0)
        } catch {
            print("\nError: \(error.localizedDescription)")
            exit(1)
        }
    }
    dispatchMain()
} else {
    FallingNotesApp.main()
}
