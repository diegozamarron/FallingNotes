// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 Diego Zamarron
import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// 75 -> "1:15", 3725 -> "1:02:05"
func formatClock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s >= 3600
        ? String(format: "%d:%02d:%02d", s / 3600, (s % 3600) / 60, s % 60)
        : String(format: "%d:%02d", s / 60, s % 60)
}

/// How an instrument's notes appear in the video.
enum PartLook: String, CaseIterable, Identifiable {
    case shown, faint, hidden
    var id: String { rawValue }
    var label: String {
        switch self {
        case .shown: return "Visible"
        case .faint: return "Faint (background)"
        case .hidden: return "Hidden"
        }
    }
    var icon: String {
        switch self {
        case .shown: return "eye"
        case .faint: return "eye.circle"
        case .hidden: return "eye.slash"
        }
    }
}

/// Per-instrument settings the user can change.
struct PartState {
    var program: Int
    var look: PartLook
    var audible: Bool
    var volume: Double = 1     // 0...1.5
    var color: Color
    var title = ""             // what the key calls this instrument; empty = the instrument's own name
}

@MainActor
final class Transport: ObservableObject {
    @Published var isPlaying = false
    @Published var scrubTime = 0.0
}

/// Everything an export needs, captured when it was queued so later changes to the settings don't affect it.
struct ExportJob: Identifiable, @unchecked Sendable {
    let id = UUID()
    let name: String
    let song: Song
    let style: Style
    let audio: AudioSettings
    let options: ExportOptions
    let config: ExportPlan
    let url: URL
}

@MainActor
final class AppModel: ObservableObject {
    @Published var song: Song?
    @Published var parts: [PartState] = []
    @Published var soundFont: URL?
    @Published var errorMessage: String?

    // Organising instruments (see Groups.swift)
    @Published var groups: [PartGroup] = []
    @Published var selection: Set<Int> = []

    // Look
    @Published var background = Color(red: 0.05, green: 0.06, blue: 0.09)
    @Published var fallSeconds = 2.0
    @Published var fullKeyboard = true
    @Published var glow = true
    @Published var visualMode: VisualMode = .simple
    @Published var keyFade = 0.3
    @Published var faintOpacity = 0.3
    @Published var showKey = false
    @Published var keyCorner: LegendCorner = .topLeft

    // The user's own recording instead of the synthesised instruments
    @Published var customAudio: CustomAudio?

    // Export
    @Published var resolution: Resolution = .p1080
    @Published var fps = 30
    @Published var codec: VideoCodec = .h264
    @Published var includeAudio = true
    /// Where the video is encoded: on the CPU (best quality) or with the hardware encoder.
    @Published var encodingMode: EncodingMode = .cpu
    @Published var cacheBytes: Int64 = 0
    @Published var exportProgress: Double?
    @Published var exportStart: Date?          // when the export began (includes preparing the audio)
    @Published var exportVideoStart: Date?     // when the first video frames were done; used for the time estimate
    @Published var exportQueue: [ExportJob] = []   // waiting to run, in order
    @Published var currentJob: ExportJob?          // the export in progress
    @Published var lastExport: URL?
    @Published var lastExportSummary: String?

    var exportOptions: ExportOptions {
        ExportOptions(resolution: resolution, fps: fps, codec: codec, includeAudio: includeAudio)
    }

    // Transport. Kept in its own object so the 30 Hz position updates only redraw the preview and the
    // slider, not the whole settings panel.
    let transport = Transport()
    var isPlaying: Bool {
        get { transport.isPlaying }
        set { transport.isPlaying = newValue }
    }
    /// Position on the video timeline.
    var scrubTime: Double {
        get { transport.scrubTime }
        set { transport.scrubTime = newValue }
    }

    private var player: AudioPlayer?
    private var exportActivity: NSObjectProtocol?      // keeps the Mac awake while exporting
    private var completedInRun = 0                     // videos finished since the queue last started
    private var settingsSaver: AnyCancellable?

    init() {
        loadSettings()
        SegmentCache.removeAbandonedWorkFolders()
        // Remember the look and export choices between launches (saved a moment after the last change).
        settingsSaver = objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveSettings() }
    }
    private var ticker: Timer?
    private var exportTask: Task<Void, Never>?

    var style: Style {
        var s = Style()
        s.fallSeconds = fallSeconds
        s.background = NSColor(background).usingColorSpace(.sRGB)?.cgColor ?? s.background
        s.trackColors = parts.map { NSColor($0.color).usingColorSpace(.sRGB)?.cgColor ?? Palette.defaults[0] }
        s.fullKeyboard = fullKeyboard
        s.glow = glow
        s.mode = visualMode
        s.keyFade = keyFade
        s.hidden = Set(parts.indices.filter { parts[$0].look == .hidden })
        s.faint = Set(parts.indices.filter { parts[$0].look == .faint })
        s.faintOpacity = CGFloat(faintOpacity)
        s.legendCorner = keyCorner
        if showKey { s.legend = legendEntries() }
        return s
    }

    /// What a part is called: the title the user typed, otherwise the instrument's name.
    func displayName(_ i: Int) -> String {
        guard parts.indices.contains(i), let song, song.parts.indices.contains(i) else { return "" }
        let typed = parts[i].title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { return typed }
        return song.parts[i].isDrums ? "Drums" : GM.names[min(max(parts[i].program, 0), 127)]
    }

    /// One line per visible instrument; instruments with the same title and colour share a line.
    private func legendEntries() -> [LegendEntry] {
        var entries: [LegendEntry] = []
        for i in parts.indices where parts[i].look != .hidden {
            let color = NSColor(parts[i].color).usingColorSpace(.sRGB)?.cgColor ?? Palette.defaults[0]
            let entry = LegendEntry(title: displayName(i), color: color, faint: parts[i].look == .faint)
            if !entries.contains(entry) { entries.append(entry) }
        }
        return entries
    }

    var audioSettings: AudioSettings {
        AudioSettings(soundFont: soundFont, programs: parts.map(\.program), audible: parts.map(\.audible),
                      volumes: parts.map { Float($0.volume) }, custom: customAudio)
    }

    var total: Double { song?.totalDuration ?? 0 }

    /// Current position for drawing; reads the audio clock while playing.
    func videoTime() -> Double {
        if isPlaying, let player { return min(player.position, total) }
        return scrubTime
    }

    // MARK: Loading

    func openPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["mid", "midi"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { load(url: url) }
    }

    func load(url: URL) {
        do {
            let s = try MIDIParser.load(url: url)
            pause()
            let newParts = s.parts.enumerated().map { (i, p) in
                PartState(program: p.program,
                          look: p.isDrums ? .hidden : .shown,   // drums have no sensible place on a keyboard
                          audible: true,
                          color: Color(cgColor: Palette.defaults[i % Palette.defaults.count]))
            }
            customAudio = nil   // a recording belongs to one song
            let settings = AudioSettings(soundFont: soundFont, programs: newParts.map(\.program),
                                         audible: newParts.map(\.audible))
            let p: AudioPlayer
            do { p = try AudioPlayer(song: s, settings: settings) }
            catch {
                // A custom soundfont that can't be loaded shouldn't block opening a song.
                soundFont = nil
                var fallback = settings
                fallback.soundFont = nil
                p = try AudioPlayer(song: s, settings: fallback)
                errorMessage = "The soundfont couldn't be loaded, so the built-in sounds are being used."
            }
            player = p
            parts = newParts
            groups = []
            selection = []
            song = s
            refreshCacheSize()
            scrubTime = 0
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Instruments

    func setLook(_ i: Int, _ look: PartLook) {
        guard parts.indices.contains(i) else { return }
        parts[i].look = look
    }

    func setVolume(_ i: Int, _ volume: Double) {
        guard parts.indices.contains(i) else { return }
        parts[i].volume = volume
        player?.setVolume(i, Float(volume))
    }

    func setAudible(_ i: Int, _ on: Bool) {
        guard parts.indices.contains(i) else { return }
        parts[i].audible = on
        player?.setAudible(i, on)
    }

    func setProgram(_ i: Int, _ program: Int) {
        guard parts.indices.contains(i) else { return }
        let old = parts[i].program
        parts[i].program = program
        do { try player?.setProgram(i, program) } catch {
            parts[i].program = old
            errorMessage = "That instrument isn't available in the current soundfont."
        }
    }

    func setTitle(_ i: Int, _ title: String) {
        guard parts.indices.contains(i) else { return }
        parts[i].title = title
    }

    // MARK: Your own audio

    func chooseAudio() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a recording of this song (for example exported from MuseScore)"
        if panel.runModal() == .OK, let url = panel.url { setCustomAudio(CustomAudio(url: url, offset: customAudio?.offset ?? 0)) }
    }

    func setCustomAudio(_ audio: CustomAudio?) {
        do {
            try player?.setCustomAudio(audio)
            customAudio = audio
        } catch {
            errorMessage = "Couldn't open that audio file: \(error.localizedDescription)"
        }
    }

    func setAudioOffset(_ seconds: Double) {
        guard var c = customAudio else { return }
        c.offset = max(-10, min(10, seconds))
        customAudio = c
        player?.setCustomOffset(c.offset)
    }

    func resetInstruments() {
        guard let song else { return }
        for i in parts.indices where parts[i].program != song.parts[i].program {
            setProgram(i, song.parts[i].program)
        }
    }

    func chooseSoundFont() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["sf2", "dls", "sf3"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.message = "Choose a SoundFont (.sf2) or DLS (.dls) file"
        if panel.runModal() == .OK, let url = panel.url { setSoundFont(url) }
    }

    func setSoundFont(_ url: URL?) {
        do {
            try player?.setSoundFont(url)
            soundFont = url
        } catch {
            errorMessage = "Couldn't load that soundfont: \(error.localizedDescription)"
        }
    }

    // MARK: Transport

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let player, song != nil else { return }
        if scrubTime >= total - 0.05 { scrubTime = 0 }
        player.position = scrubTime
        do { try player.play() } catch { errorMessage = error.localizedDescription; return }
        isPlaying = true
        // Only drives the slider and time label (the preview reads the audio clock directly each frame),
        // so a low rate is plenty and keeps SwiftUI from re-laying out the window constantly.
        ticker = Timer.scheduledTimer(withTimeInterval: 1.0 / 10, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let player = self.player else { return }
                let t = player.position
                if t >= self.total {
                    self.pause()
                    self.scrubTime = self.total
                } else {
                    self.scrubTime = t
                }
            }
        }
    }

    func pause() {
        guard isPlaying else { return }
        scrubTime = min(player?.position ?? scrubTime, total)
        player?.pause()
        isPlaying = false
        ticker?.invalidate()
        ticker = nil
    }

    func seek(to t: Double) {
        scrubTime = max(0, min(t, total))
        if isPlaying { player?.position = scrubTime }
    }

    // MARK: Remembered settings

    private struct SavedSettings: Codable {
        var visualMode: String, resolution: String, codec: String, encodingMode: String
        var fps: Int
        var keyFade: Double, fallSeconds: Double, faintOpacity: Double
        var fullKeyboard: Bool, glow: Bool, includeAudio: Bool, showKey: Bool
        var keyCorner: String
        var background: [Double]
    }

    private static let settingsKey = "savedSettings.v1"

    private func saveSettings() {
        let c = NSColor(background).usingColorSpace(.sRGB) ?? NSColor.black
        let saved = SavedSettings(visualMode: visualMode.rawValue, resolution: resolution.rawValue, codec: codec.rawValue,
                                  encodingMode: encodingMode.rawValue, fps: fps, keyFade: keyFade, fallSeconds: fallSeconds,
                                  faintOpacity: faintOpacity, fullKeyboard: fullKeyboard, glow: glow,
                                  includeAudio: includeAudio, showKey: showKey, keyCorner: keyCorner.rawValue,
                                  background: [Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent)])
        guard let data = try? JSONEncoder().encode(saved), data != UserDefaults.standard.data(forKey: Self.settingsKey) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    private func loadSettings() {
        guard let data = UserDefaults.standard.data(forKey: Self.settingsKey),
              let s = try? JSONDecoder().decode(SavedSettings.self, from: data) else { return }
        visualMode = VisualMode(rawValue: s.visualMode) ?? visualMode
        resolution = Resolution(rawValue: s.resolution) ?? resolution
        codec = VideoCodec(rawValue: s.codec) ?? codec
        encodingMode = EncodingMode(rawValue: s.encodingMode) ?? encodingMode
        keyCorner = LegendCorner(rawValue: s.keyCorner) ?? keyCorner
        fps = s.fps == 60 ? 60 : 30
        keyFade = min(max(s.keyFade, 0), 1.5)
        fallSeconds = min(max(s.fallSeconds, 0.5), 10)
        faintOpacity = min(max(s.faintOpacity, 0), 1)
        fullKeyboard = s.fullKeyboard; glow = s.glow; includeAudio = s.includeAudio; showKey = s.showKey
        if s.background.count == 3 { background = Color(.sRGB, red: s.background[0], green: s.background[1], blue: s.background[2]) }
    }

    // MARK: Export

    /// Asks where to save (unless `destination` is given, which the test hook uses), then renders the video now,
    /// or, when an export is already running, adds it to the queue with the settings as they are at this moment.
    func startExport(to destination: URL? = nil) {
        guard let song else { return }
        let url: URL
        if let destination {
            url = destination
        } else {
            pause()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.mpeg4Movie, .quickTimeMovie]
            var base = song.url.deletingPathExtension().lastPathComponent
            if exportProgress != nil || !exportQueue.isEmpty { base += " (\(exportQueue.count + 2))" }
            panel.nameFieldStringValue = base + ".mp4"
            guard panel.runModal() == .OK, let chosen = panel.url else { return }
            url = chosen
        }
        let options = exportOptions
        let job = ExportJob(name: url.lastPathComponent, song: song, style: style, audio: audioSettings, options: options,
                            config: SegmentedExporter.plan(codec: options.codec, mode: encodingMode), url: url)
        exportQueue.append(job)
        if exportProgress == nil { runNextJob() }
    }

    func removeQueued(_ id: UUID) { exportQueue.removeAll { $0.id == id } }
    func clearQueue() { exportQueue.removeAll() }

    private func runNextJob() {
        guard exportProgress == nil, !exportQueue.isEmpty else { return }
        let job = exportQueue.removeFirst()
        currentJob = job
        if exportActivity == nil {
            // Without this the Mac could go to sleep (and the export stall) during a long render.
            exportActivity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled],
                                                                   reason: "Rendering a video")
            completedInRun = 0
            if Bundle.main.bundleURL.pathExtension == "app" {
                UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
            }
        }
        let (song, style, audio, options, config, url) = (job.song, job.style, job.audio, job.options, job.config, job.url)
        let model = self
        exportProgress = 0
        exportStart = Date()
        exportVideoStart = nil
        lastExport = nil
        lastExportSummary = nil
        // Detached so the render loop runs on a background thread. A plain `Task {}` here would inherit the main
        // actor and freeze the whole window for the length of the export.
        exportTask = Task.detached(priority: .userInitiated) {
            let report: @Sendable (Double) -> Void = { p in Task { @MainActor in model.exportUpdate(p) } }
            do {
                do {
                    let stats = try await SegmentedExporter.export(song: song, style: style, audio: audio, options: options,
                                                                   config: config, to: url, progress: report)
                    await MainActor.run { model.learnSpeed(stats, options: options) }
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // If the segmented path fails for any reason, fall back to the plain single-encoder export.
                    try await Exporter.export(song: song, style: style, audio: audio, options: options, to: url, progress: report)
                }
                await MainActor.run { model.exportFinished(url: url) }
            } catch is CancellationError {
                await MainActor.run { model.exportEnded() }   // cancelled by the user
            } catch {
                let message = "\(job.name): \(error.localizedDescription)"
                await MainActor.run { model.errorMessage = message; model.exportEnded() }
            }
        }
    }

    // MARK: Render-time estimate and cache

    /// Megapixels per second this Mac has encoded at (remembered from earlier exports), or a typical M-series figure.
    func throughput(for mode: String) -> Double {
        // Speeds learned before the GPU renderer (Metal) are far too low; forget them once.
        let d = UserDefaults.standard
        if d.integer(forKey: "throughput.generation") < 2 {
            for key in d.dictionaryRepresentation().keys where key.hasPrefix("throughput.") { d.removeObject(forKey: key) }
            d.set(2, forKey: "throughput.generation")
        }
        let saved = d.double(forKey: "throughput.\(mode)")
        if saved > 50 { return saved }
        switch mode {                       // typical M-series figures until this Mac has measured its own
        case "x264": return 1100
        case "x265": return 260
        default: return 430               // the hardware encoder
        }
    }

    func learnSpeed(_ stats: ExportStats, options: ExportOptions) {
        guard stats.encodedFrames > 600, stats.encodeSeconds > 2 else { return }     // too little real encoding to learn from
        let (w, h) = options.resolution.size
        let rate = Double(stats.encodedFrames) * Double(w * h) / 1e6 / stats.encodeSeconds
        let old = UserDefaults.standard.double(forKey: "throughput.\(stats.mode)")
        UserDefaults.standard.set(old > 50 ? (old + rate) / 2 : rate, forKey: "throughput.\(stats.mode)")
    }

    /// About how long rendering will take, not counting segments that may be reused from the cache.
    func estimatedRenderSeconds() -> Double? {
        guard let song else { return nil }
        let options = exportOptions
        let (w, h) = options.resolution.size
        let mode = SegmentedExporter.mode(for: SegmentedExporter.plan(codec: options.codec, mode: encodingMode))
        return Double(options.frameCount(duration: song.totalDuration)) * Double(w * h) / 1e6 / throughput(for: mode)
    }

    func refreshCacheSize() { cacheBytes = SegmentCache.sizeOnDisk }

    func clearCache() {
        SegmentCache.clear()
        refreshCacheSize()
    }

    private func exportUpdate(_ p: Double) {
        guard exportProgress != nil else { return }   // a late update after the export ended
        if exportVideoStart == nil && p > 0 { exportVideoStart = Date() }
        exportProgress = p
        NSApp.dockTile.badgeLabel = "\(Int(p * 100))%"          // progress shows on the Dock icon
    }

    private func exportFinished(url: URL) {
        let seconds = Date().timeIntervalSince(exportStart ?? Date())
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        lastExportSummary = "Done in \(formatClock(seconds)) · \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))"
        lastExport = url
        completedInRun += 1
        if exportQueue.isEmpty { announceDone(lastName: url.lastPathComponent, summary: lastExportSummary ?? "") }
        exportEnded()
    }

    /// Tells you the render is finished when you're in another app: a notification and a bouncing Dock icon.
    private func announceDone(lastName: String, summary: String) {
        guard !NSApp.isActive, Bundle.main.bundleURL.pathExtension == "app" else { return }
        NSApp.requestUserAttention(.informationalRequest)
        let content = UNMutableNotificationContent()
        content.title = completedInRun > 1 ? "\(completedInRun) videos finished" : "Video finished"
        content.body = completedInRun > 1 ? "Last: \(lastName)" : "\(lastName) · \(summary)"
        content.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    private func exportEnded() {
        refreshCacheSize()
        exportProgress = nil
        exportStart = nil
        exportVideoStart = nil
        currentJob = nil
        runNextJob()   // the next queued export, if any
        if exportProgress == nil {                       // nothing left to render
            if let activity = exportActivity { ProcessInfo.processInfo.endActivity(activity); exportActivity = nil }
            NSApp.dockTile.badgeLabel = nil
        }
    }

    func cancelExport() { exportTask?.cancel() }
}
