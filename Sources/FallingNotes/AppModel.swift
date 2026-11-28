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
    var audible: Bool          // false = muted
    var solo = false           // while any instrument is soloed, only the soloed ones are heard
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
    /// The song as shown and played: the file's song with transpose and speed applied.
    @Published var song: Song?
    @Published var parts: [PartState] = [] {
        didSet { noteInstrumentChange(before: InstrumentSnapshot(parts: oldValue, groups: groups, order: order)) }
    }
    /// The order instruments are listed in (a permutation of the part indices). The key in the video follows it.
    @Published var order: [Int] = [] {
        didSet { noteInstrumentChange(before: InstrumentSnapshot(parts: parts, groups: groups, order: oldValue)) }
    }
    @Published var soundFont: URL?
    @Published var errorMessage: String?

    // Organising instruments (see Groups.swift)
    @Published var groups: [PartGroup] = [] {
        didSet { noteInstrumentChange(before: InstrumentSnapshot(parts: parts, groups: oldValue, order: order)) }
    }
    @Published var selection: Set<Int> = []

    // Look
    @Published var background = Color(red: 0.05, green: 0.06, blue: 0.09)
    @Published var fallSeconds = 2.0
    @Published var keyboard: KeyboardRange = .keys88
    @Published var glow = true
    @Published var visualMode: VisualMode = .simple
    @Published var keyFade = 0.3
    @Published var faintOpacity = 0.3
    @Published var showKey = false
    @Published var keyCorner: LegendCorner = .topLeft
    @Published var velocityBrightness = false
    @Published var measureLines = false
    @Published var noteNames = false
    // A picture or video behind the notes
    @Published var backgroundMedia: BackgroundMedia?
    @Published var backgroundDim = 0.55
    @Published var loadingBackground = false
    // A title at the start, and a mark that stays in a corner
    @Published var showTitleCard = false
    @Published var cardTitle = ""              // remembered for each song
    @Published var cardSubtitle = ""
    @Published var cardSeconds = 5.0
    @Published var showWatermark = false
    @Published var watermarkText = ""
    @Published var watermarkLogo: CGImage?
    @Published var watermarkLogoID = ""        // the logo file's path, to tell logos apart
    @Published var watermarkCorner: ScreenCorner = .topRight
    // The sound as a whole
    @Published var masterVolume = 1.0 { didSet { player?.setMaster(Float(masterVolume)) } }
    @Published var fadeIn = 0.0
    @Published var fadeOut = 0.0
    @Published var presetNames: [String] = []

    // The user's own recording instead of the synthesised instruments
    @Published var customAudio: CustomAudio?

    // Changes to the song itself (not available with your own recording, which can't follow them)
    @Published var transpose = 0       // semitones
    @Published var tempo = 1.0         // 1 = as written, 2 = twice as fast

    /// Seconds of stillness after the last note.
    @Published var tailSeconds = Song.defaultTail { didSet { song?.tail = tailSeconds } }

    // Open Recent
    @Published var recentFiles: [URL] = []
    @Published var showSidebar = true

    // Export
    @Published var resolution: Resolution = .p1080
    @Published var fps = 30
    @Published var codec: VideoCodec = .h264
    @Published var includeAudio = true
    /// Where the video is encoded: on the CPU (best quality) or with the hardware encoder.
    @Published var encodingMode: EncodingMode = .cpu
    @Published var cacheBytes: Int64 = 0
    @Published var exportingAudio = false
    @Published var exportProgress: Double?
    @Published var exportStart: Date?          // when the export began (includes preparing the audio)
    @Published var exportVideoStart: Date?     // when the first video frames were done; used for the time estimate
    @Published var exportQueue: [ExportJob] = []   // waiting to run, in order
    @Published var currentJob: ExportJob?          // the export in progress
    @Published var lastExport: URL?
    @Published var lastExportSummary: String?
    /// The part of the timeline to export (nil = from the start / to the end).
    @Published var rangeIn: Double?
    @Published var rangeOut: Double?

    var exportOptions: ExportOptions {
        var o = ExportOptions(resolution: resolution, fps: fps, codec: codec, includeAudio: includeAudio)
        o.from = rangeIn ?? 0
        o.to = rangeOut
        return o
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

    var player: AudioPlayer?
    var source: Song?
    /// Undo for instrument edits goes through the window's undo manager, so Edit ▸ Undo and ⌘Z work as everywhere else.
    var undoManager: UndoManager? {
        guard !isScratch, let app = NSApp else { return nil }      // nil without a window (headless tests)
        return (app.mainWindow ?? app.windows.first(where: { $0.isVisible && $0.canBecomeMain }))?.undoManager
    }
    var loading = false                // a song is being set up: that isn't an edit
    var restoringInstruments = false   // an undo is being applied: that isn't an edit either
    var lastInstrumentEdit = Date.distantPast
    private var exportActivity: NSObjectProtocol?      // keeps the Mac awake while exporting
    private var completedInRun = 0                     // videos finished since the queue last started
    private var settingsSaver: AnyCancellable?

    /// A scratch model only prepares a song for export (batch export): no sound engine, no undo, nothing remembered.
    let isScratch: Bool
    var launchedWithFile = false       // the app was started to open a particular file
    var backgroundRequest = 0          // identifies the latest background load, so an older, slower one can't win

    init(scratch: Bool = false) {
        isScratch = scratch
        if scratch { return }
        loadSettings()
        recentFiles = (UserDefaults.standard.stringArray(forKey: Self.recentsKey) ?? [])
            .map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        SegmentCache.removeAbandonedWorkFolders()
        // Remember the look and export choices between launches (saved a moment after the last change).
        settingsSaver = objectWillChange
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.saveSettings() }
        // Anything changed in the last second still gets saved when the app quits.
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveSettings() }
        }
    }
    private var ticker: Timer?
    private var exportTask: Task<Void, Never>?

    var style: Style {
        var s = Style()
        s.fallSeconds = fallSeconds
        s.background = NSColor(background).usingColorSpace(.sRGB)?.cgColor ?? s.background
        s.trackColors = parts.map { NSColor($0.color).usingColorSpace(.sRGB)?.cgColor ?? Palette.defaults[0] }
        s.keyboard = keyboard
        s.velocity = velocityBrightness
        s.gridLines = measureLines
        s.noteNames = noteNames
        s.backgroundMedia = backgroundMedia
        s.backgroundDim = CGFloat(backgroundDim)
        if showTitleCard, !cardTitle.isEmpty || !cardSubtitle.isEmpty {
            s.titleCard = TitleCard(title: cardTitle, subtitle: cardSubtitle, seconds: cardSeconds)
        }
        if showWatermark, !watermarkText.isEmpty || watermarkLogo != nil {
            s.watermark = Watermark(text: watermarkText, logo: watermarkLogo, logoID: watermarkLogoID, corner: watermarkCorner)
        }
        s.glow = glow
        s.mode = visualMode
        s.keyFade = keyFade
        s.hidden = Set(parts.indices.filter { parts[$0].look == .hidden })
        s.faint = Set(parts.indices.filter { parts[$0].look == .faint })
        s.faintOpacity = CGFloat(faintOpacity)
        s.legendCorner = keyCorner
        let listed = displayOrder
        s.rank = parts.indices.map { listed.firstIndex(of: $0) ?? $0 }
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
        for i in displayOrder where parts[i].look != .hidden {
            let color = NSColor(parts[i].color).usingColorSpace(.sRGB)?.cgColor ?? Palette.defaults[0]
            let entry = LegendEntry(title: displayName(i), color: color, faint: parts[i].look == .faint)
            if !entries.contains(entry) { entries.append(entry) }
        }
        return entries
    }

    var audioSettings: AudioSettings {
        AudioSettings(soundFont: soundFont, programs: parts.map(\.program), audible: parts.indices.map(effectiveAudible),
                      volumes: parts.map { Float($0.volume) }, custom: customAudio,
                      master: Float(masterVolume), fadeIn: fadeIn, fadeOut: fadeOut)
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

    func load(url: URL, remember: Bool = true) {
        do {
            let file = try MIDIParser.load(url: url)
            pause()
            if !isScratch { saveSongSettings() }       // what was changed in the last second must not be lost
            let saved = loadSongSettings(for: url, partCount: file.parts.count)
            var newParts = file.parts.enumerated().map { (i, p) in
                PartState(program: p.program,
                          look: p.isDrums ? .hidden : .shown,   // drums have no sensible place on a keyboard
                          audible: true,
                          color: Color(cgColor: Palette.defaults[i % Palette.defaults.count]))
            }
            if let saved {
                for (i, p) in saved.parts.enumerated() {
                    newParts[i].program = p.program
                    newParts[i].look = PartLook(rawValue: p.look) ?? newParts[i].look
                    newParts[i].audible = p.audible
                    newParts[i].volume = min(max(p.volume, 0), 1.5)
                    newParts[i].title = p.title
                    if p.color.count == 3 { newParts[i].color = Color(.sRGB, red: p.color[0], green: p.color[1], blue: p.color[2]) }
                }
            }
            let ownAudio = saved?.audioPath.map { CustomAudio(url: URL(fileURLWithPath: $0), offset: saved?.audioOffset ?? 0) }
                .flatMap { FileManager.default.fileExists(atPath: $0.url.path) ? $0 : nil }
            let newTranspose = ownAudio == nil ? min(max(saved?.transpose ?? 0, -24), 24) : 0
            let newTempo = ownAudio == nil ? min(max(saved?.tempo ?? 1, 0.25), 4) : 1
            var shown = file.adjusted(transpose: newTranspose, tempo: newTempo)
            shown.tail = tailSeconds

            let settings = AudioSettings(soundFont: soundFont, programs: newParts.map(\.program),
                                         audible: newParts.map(\.audible), volumes: newParts.map { Float($0.volume) },
                                         master: Float(masterVolume))
            customAudio = nil   // a recording belongs to one song
            if isScratch {
                customAudio = ownAudio                  // nothing is played; the export reads the settings
            } else {
                let p: AudioPlayer
                do { p = try AudioPlayer(song: shown, settings: settings) }
                catch {
                    // A custom soundfont that can't be loaded shouldn't block opening a song.
                    soundFont = nil
                    var fallback = settings
                    fallback.soundFont = nil
                    p = try AudioPlayer(song: shown, settings: fallback)
                    errorMessage = "The soundfont couldn't be loaded, so the built-in sounds are being used."
                }
                player = p
                if let ownAudio, (try? p.setCustomAudio(ownAudio)) != nil { customAudio = ownAudio }
            }
            loading = true
            parts = newParts
            order = saved?.order.flatMap { Set($0) == Set(newParts.indices) && $0.count == newParts.count ? $0 : nil }
                ?? Array(newParts.indices)
            groups = (saved?.groups ?? []).map { g in
                var group = PartGroup(name: g.name, members: g.members.filter { newParts.indices.contains($0) })
                group.collapsed = g.collapsed
                return group
            }.filter { !$0.members.isEmpty }
            loading = false
            undoManager?.removeAllActions()
            selection = []
            source = file
            transpose = newTranspose
            tempo = newTempo
            song = shown
            rangeIn = nil
            rangeOut = nil
            refreshCacheSize()
            scrubTime = 0
            cardTitle = saved?.cardTitle ?? url.deletingPathExtension().lastPathComponent
            cardSubtitle = saved?.cardSubtitle ?? ""
            if remember && !isScratch { rememberRecent(url) }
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
        refreshAudibility()
    }

    func setSolo(_ i: Int, _ on: Bool) {
        guard parts.indices.contains(i) else { return }
        parts[i].solo = on
        refreshAudibility()
    }

    var anySolo: Bool { parts.contains { $0.solo } }

    /// What is actually heard: with any instrument soloed, only the soloed ones; otherwise the ones not muted.
    func effectiveAudible(_ i: Int) -> Bool { anySolo ? parts[i].solo : parts[i].audible }

    private func refreshAudibility() {
        for i in parts.indices { player?.setAudible(i, effectiveAudible(i)) }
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
        if audio != nil, transpose != 0 || tempo != 1 { changeSong(transpose: 0, tempo: 1) }   // a recording can't follow them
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

    static let settingsKey = "savedSettings.v1"
    static let recentsKey = "recentFiles.v1"

    func saveSettings() {
        saveSongSettings()
        guard let data = try? JSONEncoder().encode(currentLook), data != UserDefaults.standard.data(forKey: Self.settingsKey) else { return }
        UserDefaults.standard.set(data, forKey: Self.settingsKey)
    }

    private func loadSettings() {
        presetNames = Self.storedPresets().keys.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        guard let data = UserDefaults.standard.data(forKey: Self.settingsKey),
              let s = try? JSONDecoder().decode(LookSettings.self, from: data) else { return }
        apply(s)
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
        guard let job = makeJob(to: url) else { return }
        enqueue(job)
    }

    /// Everything an export needs, as things are now.
    func makeJob(to url: URL) -> ExportJob? {
        guard let song else { return nil }
        let options = exportOptions
        return ExportJob(name: url.lastPathComponent, song: song, style: style, audio: audioSettings, options: options,
                         config: SegmentedExporter.plan(codec: options.codec, mode: encodingMode), url: url)
    }

    func enqueue(_ job: ExportJob) {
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
        return Double(options.frameCount(of: song)) * Double(w * h) / 1e6 / throughput(for: mode)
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
