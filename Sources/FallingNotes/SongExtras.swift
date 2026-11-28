// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// Everything around the song that makes the app pleasant to live in: undo, recent files, settings remembered per
// song, transpose and speed, the export range, saving a still frame and the keyboard.

// MARK: - Undo

/// The instrument list as it was: what an undo goes back to.
struct InstrumentSnapshot {
    var parts: [PartState]
    var groups: [PartGroup]
    var order: [Int]
}

extension AppModel {
    /// Called whenever the instruments change. A burst of changes (dragging a slider, picking several colours in a
    /// row) is one undo step: only the first change of a burst saves the state to go back to.
    func noteInstrumentChange(before: InstrumentSnapshot) {
        guard !loading, !restoringInstruments else { return }
        let now = Date()
        defer { lastInstrumentEdit = now }
        guard now.timeIntervalSince(lastInstrumentEdit) > 0.7, let manager = undoManager else { return }
        registerUndo(before, with: manager)
    }

    private func registerUndo(_ snapshot: InstrumentSnapshot, with manager: UndoManager) {
        manager.registerUndo(withTarget: self) { model in
            MainActor.assumeIsolated { model.restore(snapshot) }
        }
        if !manager.isUndoing && !manager.isRedoing { manager.setActionName("Change Instruments") }
    }

    private func restore(_ snapshot: InstrumentSnapshot) {
        let current = InstrumentSnapshot(parts: parts, groups: groups, order: order)
        restoringInstruments = true
        parts = snapshot.parts
        groups = snapshot.groups
        order = snapshot.order
        restoringInstruments = false
        for i in parts.indices {
            player?.setVolume(i, Float(parts[i].volume))
            if current.parts.indices.contains(i), current.parts[i].program != parts[i].program {
                try? player?.setProgram(i, parts[i].program)
            }
        }
        for i in parts.indices { player?.setAudible(i, effectiveAudible(i)) }
        lastInstrumentEdit = .distantPast       // the next edit starts a new step, however soon it comes
        selection = selection.filter { parts.indices.contains($0) }
        if let manager = undoManager { registerUndo(current, with: manager) }   // the way back
    }
}

// MARK: - Recent files

extension AppModel {
    func rememberRecent(_ url: URL) {
        let url = url.standardizedFileURL
        recentFiles.removeAll { $0.standardizedFileURL == url }
        recentFiles.insert(url, at: 0)
        recentFiles = Array(recentFiles.prefix(10))
        UserDefaults.standard.set(recentFiles.map(\.path), forKey: Self.recentsKey)
        NSDocumentController.shared.noteNewRecentDocumentURL(url)     // also puts it in the Dock icon's menu
    }

    func clearRecents() {
        recentFiles = []
        UserDefaults.standard.removeObject(forKey: Self.recentsKey)
        NSDocumentController.shared.clearRecentDocuments(nil)
    }

    /// Opens the song that was open when the app was last closed.
    func reopenLastSong() {
        guard song == nil, !launchedWithFile, let url = recentFiles.first else { return }
        load(url: url)
    }
}

// MARK: - Settings remembered for each song

/// What you did to one song (colours, titles, volumes, groups, a recording, transpose and speed), remembered by file path.
struct SongSettings: Codable {
    struct PartSaved: Codable {
        var program: Int
        var look: String
        var audible: Bool
        var volume: Double
        var color: [Double]
        var title: String
    }
    struct GroupSaved: Codable {
        var name: String
        var members: [Int]
        var collapsed: Bool
    }
    var parts: [PartSaved]
    var groups: [GroupSaved]
    var audioPath: String?
    var audioOffset: Double
    var transpose: Int
    var tempo: Double
    var order: [Int]?
    var cardTitle: String?
    var cardSubtitle: String?
}

extension AppModel {
    private static func songKey(_ url: URL) -> String { "song.v1." + url.standardizedFileURL.path }

    /// What was saved for this file, if it still fits the file (same number of instruments).
    func loadSongSettings(for url: URL, partCount: Int) -> SongSettings? {
        guard let data = UserDefaults.standard.data(forKey: Self.songKey(url)),
              let saved = try? JSONDecoder().decode(SongSettings.self, from: data),
              saved.parts.count == partCount else { return nil }
        return saved
    }

    func saveSongSettings() {
        guard let song, !parts.isEmpty else { return }
        let saved = SongSettings(
            parts: parts.map { p in
                let c = NSColor(p.color).usingColorSpace(.sRGB) ?? NSColor.white
                return .init(program: p.program, look: p.look.rawValue, audible: p.audible, volume: p.volume,
                             color: [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)], title: p.title)
            },
            groups: groups.map { .init(name: $0.name, members: $0.members, collapsed: $0.collapsed) },
            audioPath: customAudio?.url.path, audioOffset: customAudio?.offset ?? 0,
            transpose: transpose, tempo: tempo, order: order,
            cardTitle: cardTitle, cardSubtitle: cardSubtitle)
        let key = Self.songKey(song.url)
        guard let data = try? JSONEncoder().encode(saved), data != UserDefaults.standard.data(forKey: key) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - Transpose and speed

extension AppModel {
    func setTranspose(_ semitones: Int) { changeSong(transpose: min(max(semitones, -24), 24), tempo: tempo) }
    func setTempo(_ factor: Double) { changeSong(transpose: transpose, tempo: min(max(factor, 0.25), 4)) }

    /// Rebuilds the song with new transpose / speed settings. The position in the song stays where it was.
    func changeSong(transpose newTranspose: Int, tempo newTempo: Double) {
        guard let source, newTranspose != transpose || newTempo != tempo else { return }
        let wasPlaying = isPlaying
        pause()
        var shown = source.adjusted(transpose: newTranspose, tempo: newTempo)
        shown.tail = tailSeconds
        let settings = AudioSettings(soundFont: soundFont, programs: parts.map(\.program),
                                     audible: parts.indices.map(effectiveAudible), volumes: parts.map { Float($0.volume) },
                                     master: Float(masterVolume))
        guard let rebuilt = try? AudioPlayer(song: shown, settings: settings) else {
            errorMessage = "Couldn't change the song."
            return
        }
        // Times inside the song scale with the speed; the lead-in doesn't.
        let ratio = tempo / newTempo
        func moved(_ t: Double) -> Double { t <= Song.leadIn ? t : Song.leadIn + (t - Song.leadIn) * ratio }
        player = rebuilt
        transpose = newTranspose
        tempo = newTempo
        song = shown
        scrubTime = min(moved(scrubTime), shown.totalDuration)
        rangeIn = rangeIn.map(moved)
        rangeOut = rangeOut.map(moved)
        if wasPlaying { play() }
    }
}

// MARK: - Export range

extension AppModel {
    func setRangeIn(_ t: Double) {
        let t = min(max(t, 0), total)
        rangeIn = t <= 0.01 ? nil : t
        if let out = rangeOut, out <= t + 0.2 { rangeOut = nil }
    }

    func setRangeOut(_ t: Double) {
        let t = min(max(t, 0), total)
        rangeOut = t >= total - 0.01 ? nil : t
        if let start = rangeIn, t <= start + 0.2 { rangeIn = nil }
    }

    func clearRange() { rangeIn = nil; rangeOut = nil }
}

// MARK: - Still frame

extension AppModel {
    /// Saves the frame on screen as a PNG at the export size.
    func saveFrame() {
        guard let song else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = song.url.deletingPathExtension().lastPathComponent + " \(formatClock(max(0, scrubTime - Song.leadIn))).png"
            .replacingOccurrences(of: ":", with: "-")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let (w, h) = resolution.size
        let size = CGSize(width: w, height: h)
        let style = self.style
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        var image: CGImage?
        if let gpu = MetalRenderer.shared,
           let bytes = gpu.renderToBytes(buildScene(size: size, videoTime: scrubTime, song: song, style: style), style: style, dither: 1),
           let provider = CGDataProvider(data: Data(bytes) as CFData) {
            image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: space,
                            bitmapInfo: CGBitmapInfo(rawValue: info), provider: provider, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent)
        } else if let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: info) {
            ctx.translateBy(x: 0, y: CGFloat(h))
            ctx.scaleBy(x: 1, y: -1)
            drawFrame(ctx, size: size, videoTime: scrubTime, song: song, style: style)
            image = ctx.makeImage()
        }
        guard let image, let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
            errorMessage = "Couldn't save the picture."
            return
        }
        CGImageDestinationAddImage(dest, image, nil)
        if !CGImageDestinationFinalize(dest) { errorMessage = "Couldn't save the picture." }
    }
}

// MARK: - Keyboard

extension AppModel {
    /// Keys that work anywhere in the window except while typing in a text field:
    /// ← → jump 5 s (⇧ 1 s), Home / End, M mute and S solo the selected instruments, I / O mark the export range.
    func installKeyHandling() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, MainActor.assumeIsolated({ self.handleKey(event) }) else { return event }
            return nil
        }
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === NSApp.mainWindow, window.isKeyWindow,
              !(window.firstResponder is NSText), !(window.firstResponder is NSControl),   // typing, or a slider / stepper in use
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty, song != nil else { return false }
        let step = event.modifierFlags.contains(.shift) ? 1.0 : 5.0
        switch event.keyCode {
        case 123: seek(to: videoTime() - step); return true          // ←
        case 124: seek(to: videoTime() + step); return true          // →
        case 115: seek(to: 0); return true                           // Home
        case 119: seek(to: total); return true                       // End
        default: break
        }
        guard !event.isARepeat else { return false }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "m":
            let ix = selectedIndices
            guard !ix.isEmpty else { return false }
            setAudible(ix, !(commonAudible(ix) ?? false))
            return true
        case "s":
            let ix = selectedIndices
            guard !ix.isEmpty else { return false }
            setSolo(ix, !(commonSolo(ix) ?? false))
            return true
        case "i": setRangeIn(videoTime()); return true
        case "o": setRangeOut(videoTime()); return true
        default: return false
        }
    }
}
