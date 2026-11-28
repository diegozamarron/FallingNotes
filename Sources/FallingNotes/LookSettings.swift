// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The look and export choices that are remembered between launches and can be saved as a preset.
/// Newer settings are optional so that what an older version saved still loads.
struct LookSettings: Codable {
    var visualMode: String, resolution: String, codec: String, encodingMode: String
    var fps: Int
    var keyFade: Double, fallSeconds: Double, faintOpacity: Double
    var fullKeyboard: Bool?                     // older versions: 88 keys or fitted to the song
    var keyboard: String?
    var glow: Bool, includeAudio: Bool, showKey: Bool
    var keyCorner: String
    var background: [Double]
    var tail: Double?
    var velocity: Bool?, measureLines: Bool?, noteNames: Bool?
    var backgroundPath: String?, backgroundDim: Double?
    var showTitleCard: Bool?, cardSeconds: Double?
    var showWatermark: Bool?, watermarkText: String?, watermarkLogoPath: String?, watermarkCorner: String?
    var master: Double?, fadeIn: Double?, fadeOut: Double?
}

extension AppModel {
    var currentLook: LookSettings {
        let c = NSColor(background).usingColorSpace(.sRGB) ?? NSColor.black
        return LookSettings(
            visualMode: visualMode.rawValue, resolution: resolution.rawValue, codec: codec.rawValue,
            encodingMode: encodingMode.rawValue, fps: fps, keyFade: keyFade, fallSeconds: fallSeconds,
            faintOpacity: faintOpacity, fullKeyboard: nil, keyboard: keyboard.rawValue, glow: glow,
            includeAudio: includeAudio, showKey: showKey, keyCorner: keyCorner.rawValue,
            background: [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)], tail: tailSeconds,
            velocity: velocityBrightness, measureLines: measureLines, noteNames: noteNames,
            backgroundPath: backgroundMedia?.url.path, backgroundDim: backgroundDim,
            showTitleCard: showTitleCard, cardSeconds: cardSeconds,
            showWatermark: showWatermark, watermarkText: watermarkText,
            watermarkLogoPath: watermarkLogo == nil ? nil : watermarkLogoID, watermarkCorner: watermarkCorner.rawValue,
            master: masterVolume, fadeIn: fadeIn, fadeOut: fadeOut)
    }

    /// `loadMedia: false` leaves the background and logo alone (the caller sets them).
    func apply(_ s: LookSettings, loadMedia: Bool = true) {
        visualMode = VisualMode(rawValue: s.visualMode) ?? visualMode
        resolution = Resolution(rawValue: s.resolution) ?? resolution
        codec = VideoCodec(rawValue: s.codec) ?? codec
        encodingMode = EncodingMode(rawValue: s.encodingMode) ?? encodingMode
        keyCorner = LegendCorner(rawValue: s.keyCorner) ?? keyCorner
        fps = s.fps == 60 ? 60 : 30
        keyFade = min(max(s.keyFade, 0), 1.5)
        fallSeconds = min(max(s.fallSeconds, 0.5), 10)
        faintOpacity = min(max(s.faintOpacity, 0), 1)
        tailSeconds = min(max(s.tail ?? Song.defaultTail, 0), 10)
        keyboard = s.keyboard.flatMap(KeyboardRange.init) ?? ((s.fullKeyboard ?? true) ? .keys88 : .fit)
        glow = s.glow; includeAudio = s.includeAudio; showKey = s.showKey
        velocityBrightness = s.velocity ?? false
        measureLines = s.measureLines ?? false
        noteNames = s.noteNames ?? false
        backgroundDim = min(max(s.backgroundDim ?? 0.55, 0), 0.95)
        showTitleCard = s.showTitleCard ?? false
        cardSeconds = min(max(s.cardSeconds ?? 5, 2), 15)
        showWatermark = s.showWatermark ?? false
        watermarkText = s.watermarkText ?? ""
        watermarkCorner = s.watermarkCorner.flatMap(ScreenCorner.init) ?? .topRight
        masterVolume = min(max(s.master ?? 1, 0), 1.5)
        fadeIn = min(max(s.fadeIn ?? 0, 0), 20)
        fadeOut = min(max(s.fadeOut ?? 0, 0), 20)
        if s.background.count == 3 { background = Color(.sRGB, red: s.background[0], green: s.background[1], blue: s.background[2]) }
        guard loadMedia else { return }
        setLogo(path: s.watermarkLogoPath)
        if let path = s.backgroundPath, FileManager.default.fileExists(atPath: path) {
            setBackground(URL(fileURLWithPath: path))
        } else {
            clearBackground()
        }
    }
}

// MARK: - Presets

extension AppModel {
    static let presetsKey = "lookPresets.v1"

    static func storedPresets() -> [String: Data] {
        UserDefaults.standard.dictionary(forKey: presetsKey) as? [String: Data] ?? [:]
    }

    /// Saves the current look and export choices under a name (asks for it).
    func saveLookAsPreset() {
        let alert = NSAlert()
        alert.messageText = "Save this look as a preset"
        alert.informativeText = "Style, colours, extras and export choices. Instruments and titles stay with each song."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = "Name"
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let data = try? JSONEncoder().encode(currentLook) else { return }
        var all = Self.storedPresets()
        all[name] = data
        UserDefaults.standard.set(all, forKey: Self.presetsKey)
        presetNames = all.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    func applyPreset(_ name: String) {
        guard let data = Self.storedPresets()[name], let look = try? JSONDecoder().decode(LookSettings.self, from: data) else { return }
        apply(look)
    }

    func deletePreset(_ name: String) {
        var all = Self.storedPresets()
        all[name] = nil
        UserDefaults.standard.set(all, forKey: Self.presetsKey)
        presetNames = all.keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }
}

// MARK: - Background and logo

extension AppModel {
    func chooseBackground() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .movie]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a picture or a video to show behind the notes"
        if panel.runModal() == .OK, let url = panel.url { setBackground(url) }
    }

    /// Loads a picture or video behind the notes (a video is decoded first, which takes a moment).
    func setBackground(_ url: URL) {
        backgroundRequest += 1
        let request = backgroundRequest
        loadingBackground = true
        Task {
            let media = await BackgroundMedia.load(url: url)
            guard request == backgroundRequest else { return }     // something newer was chosen or cleared meanwhile
            loadingBackground = false
            if let media { backgroundMedia = media } else { errorMessage = "Couldn't use that file as a background." }
        }
    }

    func clearBackground() {
        backgroundRequest += 1
        loadingBackground = false
        backgroundMedia = nil
    }

    func chooseLogo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a logo (a PNG with a transparent background works best)"
        if panel.runModal() == .OK, let url = panel.url { setLogo(path: url.path) }
    }

    func setLogo(path: String?) {
        guard let path, let image = loadLogo(url: URL(fileURLWithPath: path)) else {
            watermarkLogo = nil
            watermarkLogoID = ""
            return
        }
        watermarkLogo = image
        watermarkLogoID = path
    }
}

// MARK: - Several files at once, and audio only

extension AppModel {
    func chooseFilesToExport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = true
        panel.message = "Choose the MIDI files to export with the current look"
        if panel.runModal() == .OK { exportSeveral(panel.urls) }
    }

    /// Queues a video for each file, using the current look and export choices and whatever was remembered for each
    /// song. The files are prepared on the side, so the song that is open (and its playhead, range and undo history)
    /// stays as it is.
    func exportSeveral(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to save the \(urls.count) videos"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let look = currentLook
        for url in urls {
            let scratch = AppModel(scratch: true)
            scratch.apply(look, loadMedia: false)
            scratch.backgroundMedia = backgroundMedia
            scratch.watermarkLogo = watermarkLogo
            scratch.watermarkLogoID = watermarkLogoID
            scratch.soundFont = soundFont
            scratch.load(url: url, remember: false)
            guard scratch.song?.url.standardizedFileURL == url.standardizedFileURL else {
                errorMessage = scratch.errorMessage ?? "Couldn't open \(url.lastPathComponent)."
                continue
            }
            var target = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".mp4")
            var n = 2
            while FileManager.default.fileExists(atPath: target.path) || exportQueue.contains(where: { $0.url == target }) || currentJob?.url == target {
                target = folder.appendingPathComponent(url.deletingPathExtension().lastPathComponent + " (\(n)).mp4")
                n += 1
            }
            if let job = scratch.makeJob(to: target) { enqueue(job) }
        }
    }

    /// Saves only the sound (what the export would contain for the chosen range), as .m4a or .wav.
    func exportAudio() {
        guard let song, !exportingAudio else { return }
        pause()
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio, .wav]
        panel.nameFieldStringValue = song.url.deletingPathExtension().lastPathComponent + ".m4a"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let window = exportOptions.window(total: song.totalDuration)
        let audio = audioSettings
        exportingAudio = true
        Task.detached(priority: .userInitiated) {
            do {
                try await AudioPlayer.exportMix(song: song, settings: audio, to: url, from: window.start, duration: window.length)
                await MainActor.run { self.finishedAudio(url) }
            } catch {
                await MainActor.run { self.exportingAudio = false; self.errorMessage = "Couldn't save the audio: \(error.localizedDescription)" }
            }
        }
    }

    private func finishedAudio(_ url: URL) {
        exportingAudio = false
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }
}
