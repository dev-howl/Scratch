import SwiftUI
import AVFoundation
import AppKit
import Observation
import UniformTypeIdentifiers
import ScratchCore

struct UndoPillState: Equatable { var text: String; var token: UUID; var created = Date() }
struct ExportProgress: Equatable { var fraction: Double; var message: String }

@MainActor @Observable
final class AppModel {
    enum SaveState { case saved, saving, failed }

    // MARK: project
    var projectName = "SUNSHINE_DEMO_01" { didSet { if oldValue != projectName { markDirty() } } }
    var bpm: Int?
    /// 4 = 4/4, 3 = 3/4. Drives the drum machine's bar, the click's accent, and the ruler's bar lines.
    var beatsPerBar = 4 {
        didSet {
            guard oldValue != beatsPerBar else { return }
            drums.instrument.engine.setBeatsPerBar(beatsPerBar)
            resetClick(); markDirty()
        }
    }
    var clickOn = false
    var layers: [Layer] = []

    private(set) var monitorIDs: Set<UUID> = []
    @ObservationIgnored private var monitor: InputMonitor?
    private var waitingForMic: Set<UUID> = []
    var monitored: [Layer] { layers.filter { monitorIDs.contains($0.id) } }

    func previewMonitor(_ layer: Layer, _ tuning: Tuning?) {
        monitor?.mix.tune(layer.id,tuning)
    }
    func stopMonitor() {
        monitor?.stop(); monitor = nil; monitorIDs.removeAll()
    }
    private func disableMonitor(_ layer: Layer) {
        guard monitorIDs.remove(layer.id) != nil else { return }
        monitor?.mix.disable(layer.id)
        if monitorIDs.isEmpty { stopMonitor() }
    }
    private func refreshMonitor() {
        for layer in monitored {
            let heard = audible(layer)
            monitor?.mix.set(layer.id, volume: heard ? layer.volume : 0, pan: layer.pan)
        }
    }
    func toggleMonitor(_ l: Layer) async {
        if monitorIDs.contains(l.id) { disableMonitor(l); return }
        guard waitingForMic.insert(l.id).inserted else { return }
        defer { waitingForMic.remove(l.id) }
        guard await requestMic() else { toast("ALLOW MICROPHONE ACCESS IN SYSTEM SETTINGS."); return }
        guard layers.contains(where: { $0.id == l.id }), l.roll == nil else { return }
        do {
            if monitor == nil {
                monitor = try InputMonitor(audio: audio, device: settings.inputDeviceID, channel: settings.effectiveChoice)
            }
            monitor?.mix.enable(l.id,tuning: l.monitorTuning)
            monitorIDs.insert(l.id)
            refreshMonitor()
        } catch { toast("INPUT MONITOR UNAVAILABLE. CHECK THE AUDIO DEVICE.") }
    }

    var audioTracks: [Layer] { layers.filter { $0.hasAudio && $0.roll == nil } }
    func commit(_ l: Layer, roll: Roll?, tuning: Tuning?, result: [Float]) {
        guard !isRecording, !isArming, layers.contains(where: { $0.id == l.id }) else { return }
        if let roll {
            l.roll = roll; l.setAudio(result)
            if let kit = roll.kit, roll.notes.isEmpty, armedID == l.id || layers.count == 1 { drums.load(kit) }
        }
        else { l.tuning = tuning; l.tuned = tuning == nil ? nil : result }
        if isPlaying {
            if !anyAudio && !drums.isOpen { stopTransport(); pausedPos = 0; displayPos = 0 }
            else {
                let item = AudioEngine.PlayItem(id: l.id, samples: l.playback, audible: audible(l), pan: Float(l.pan), volume: Float(l.volume))
                audio.replacePlaying(item, origin: t0Seconds - p0)
            }
        }
        markDirty()
    }

    var editorID: UUID?
    var editorLayer: Layer? { layers.first { $0.id == editorID } }
    var editorUndo = 0
    var editorDelete = 0
    func toggleEditor(_ layer: Layer) {
        guard !isRecording, !isArming else { return }
        if editorID == layer.id { editorID = nil; return }
        openInstrument(nil)
        editorID = layer.id
    }

    // Keep the previous audio playable until the latest edit is ready.
    func editNotes(_ layer: Layer, sequence: Roll, frames: Int) {
        guard !isRecording, !isArming else { return }
        layer.renderTask?.cancel()
        layer.pendingRoll = sequence
        layer.renderTask = Task {
            let job = Task.detached(priority: .userInitiated) {
                sequence.notes.isEmpty ? [Float]() : sequence.render(frames: frames)
            }
            let samples = await withTaskCancellationHandler(operation: { await job.value }, onCancel: { job.cancel() })
            guard !Task.isCancelled else { return }
            layer.pendingRoll = nil
            layer.renderTask = nil
            commit(layer, roll: sequence, tuning: nil, result: samples)
        }
    }

    private func finishEdits() async {
        while let task = layers.compactMap({ $0.renderTask }).first { await task.value }
    }

    var armedID: UUID?
    var choosingTrack = false
    private(set) var pendingFiles: [URL] = []
    func chooseTrack(files: [URL] = []) {
        guard !isRecording, !isArming, !importing, !choosingTrack, !showExport else { return }
        pendingFiles = files
        choosingTrack = true
    }
    func cancelTrackChoice() {
        pendingFiles = []
        choosingTrack = false
    }
    func addTrack(_ instrument: Instrument?) {
        guard !isRecording, !isArming, !importing, pendingFiles.isEmpty else { return }
        cancelTrackChoice()
        let layer = Layer(name: "", colorIndex: colorCursor)
        if let instrument {
            layer.roll = Roll(notes: [], bpm: bpm ?? 100,
                              kit: instrument == .drums ? drums.kit.withoutPattern() : nil,
                              patch: instrument == .synth ? synth.patch : nil)
        }
        colorCursor += 1
        layers.append(layer)
        setArmed(layer.id)
        markDirty()
    }

    // MARK: transport
    var isPlaying = false
    var isRecording = false
    var isArming = false
    var displayPos = 0.0
    var viewDuration = 16.0
    var level: Float = 0
    var inputLabel = "MIC"

    // MARK: UI state
    var saveState: SaveState = .saved
    var toastText: String?
    var showBPM = false
    var showExport = false
    var flashKey: String?
    var tapCount = 0
    var undoPill: UndoPillState?
    var exportProgress: ExportProgress?
    var exportBusy = false

    // MARK: internals
    @ObservationIgnored private let audio: AudioEngine
    /// The built-in synthesizer: played from the computer keyboard or the on-screen keys, recorded like any layer.
    let synth: SynthModel
    /// The built-in drum machine: sounds synthesised in code, a 16-step pattern, played on the transport's clock.
    let drums: DrumModel
    /// Audio devices and light/dark, chosen in Settings.
    let settings: SettingsModel
    @ObservationIgnored private var pausedPos = 0.0
    @ObservationIgnored private var t0Seconds = 0.0
    @ObservationIgnored private var p0 = 0.0
    @ObservationIgnored private var scrubbing = false
    @ObservationIgnored private var scrubWasPlaying = false
    @ObservationIgnored private var colorCursor = 0
    @ObservationIgnored private var deletes = DeleteStack<Layer>()
    @ObservationIgnored private var deleteExpiry: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var takeUndo: TakeUndo?
    @ObservationIgnored private var tapTimes: [Double] = []
    @ObservationIgnored private var clickIndex = 0
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var persistedRevision: [UUID: Int] = [:]
    @ObservationIgnored private var rec: RecordingState?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var tickCount = 0
    @ObservationIgnored private var projectURL: URL?          // the .scratch file last saved or opened this session
    private struct TakeUndo { let layer: Layer; let samples: [Float]; let peaks: [Float]; let roll: Roll?; let tuning: Tuning?; let at: Double; var task: Task<Void, Never>? }

    /// Everything about the take in progress.
    private final class RecordingState {
        let layer: Layer
        let prev: (samples: [Float], peaks: [Float])
        var capture: MicCapture?
        var liveSynth = false, liveDrums = false
        var peakMax: Float = 0, recentPeak: Float = 0
        var frames = 0
        init(layer: Layer) { self.layer = layer; self.prev = layer.snapshot() }
    }

    init() {
        #if DEBUG
        BeepDetector.install()
        #endif
        let engine = AudioEngine()
        audio = engine
        synth = SynthModel(instrument: SynthInstrument(audio: engine))
        drums = DrumModel(instrument: DrumInstrument(audio: engine))
        settings = SettingsModel()                                     // also applies the saved light/dark choice
        audio.onOutputPeak = { [weak self] p in DispatchQueue.main.async { MainActor.assumeIsolated { self?.level = max(self?.level ?? 0, p) } } }
        audio.onConfigurationChange = { [weak self] in MainActor.assumeIsolated { self?.engineChanged() } }

        drums.onKitChange = { [weak self] kit in
            guard let self, !self.isRecording,
                  let layer = self.layers.first(where: { $0.id == self.armedID }),
                  !layer.hasAudio, layer.roll?.kit != nil, layer.roll?.kit != kit else { return }
            layer.roll?.kit = kit
            self.markDirty()
        }
        settings.onInputChange = { [weak self] in self?.stopMonitor() }
        settings.onOutputChange = { [weak self] in MainActor.assumeIsolated { self?.applyOutputDevice() } }
        settings.onDevicesChanged = { [weak self] in MainActor.assumeIsolated { self?.devicesChanged() } }
        if settings.outputUID != nil { applyOutputDevice() }

        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(t, forMode: .common)
        let c = Timer(timeInterval: 0.025, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.pumpClick() } }
        RunLoop.main.add(c, forMode: .common)

        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.synth.allOff() }            // a key released in another app would leave a note stuck
        }
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { e in
            if let w = e.window, let editor = w.firstResponder as? NSText {
                let hit = w.contentView?.hitTest(e.locationInWindow)
                let onTheEditedText = hit === editor || (hit?.isDescendant(of: editor) ?? false) || hit is NSTextField
                if !onTheEditedText { releaseTextFocus(w) }
            }
            return e
        }
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
            MainActor.assumeIsolated { self?.handleKey(e) ?? e }
        }
        Task { await bootstrap() }
    }

    // MARK: - Derived

    var maxDuration: Double { layers.map(\.duration).max() ?? 0 }
    var anyAudio: Bool { layers.contains(where: \.hasAudio) }
    func audible(_ l: Layer) -> Bool { isAudible(l, in: layers) }
    func index(of l: Layer) -> Int { (layers.firstIndex { $0.id == l.id } ?? 0) + 1 }
    var armedName: String {
        guard let l = layers.first(where: { $0.id == armedID }) else { return "NONE" }
        return String(format: "%02d", index(of: l)) + (l.name.isEmpty ? "" : " " + l.name)
    }
    private func currentPos() -> Double { isPlaying ? p0 + max(0, Clock.now() - t0Seconds) : pausedPos }

    // MARK: - Boot + persistence

    private func bootstrap() async {
        if ProcessInfo.processInfo.arguments.contains("--reset") { Persistence.reset() }
        if let (project, audioByID) = Persistence.load() {
            projectName = project.name; bpm = project.bpm; clickOn = project.click; beatsPerBar = clamp(project.beatsPerBar ?? 4, 3, 4)
            for s in project.layers {
                let l = Layer(id: s.id, name: s.name, colorIndex: s.color, samples: audioByID[s.id] ?? [])
                l.loadEdits(s.roll, s.tuning); l.muted = s.muted; l.pan = s.pan ?? 0; l.volume = clamp(s.volume ?? 1,0,1)
                layers.append(l); persistedRevision[l.id] = l.revision
            }
            colorCursor = layers.count
            saveState = .saved
        }
        #if DEBUG
        let args = ProcessInfo.processInfo.arguments
        if args.contains("--open-synth") || args.contains("--synth-selftest") || args.contains("--key-selftest") {
            try? await Task.sleep(for: .milliseconds(800))
            toggleSynth()
        }
        KeyLog.write("bootstrap: args=\(args.dropFirst()) layers=\(layers.count) synthOpen=\(synth.isOpen) drumsOpen=\(drums.isOpen)")
        if args.contains("--open-drums") || args.contains("--drum-selftest") {
            try? await Task.sleep(for: .milliseconds(800))
            toggleDrums()
            KeyLog.write("after toggleDrums: drumsOpen=\(drums.isOpen) openInstrument=\(String(describing: openInstrument)) isRecording=\(isRecording) isArming=\(isArming)")
        }
        if args.contains("--three-four") { setMeter(3); if let w = DrumKit.factory34.first { loadDrumPreset(w) } }
        if args.contains("--snapshots") { try? await Task.sleep(for: .milliseconds(600)); renderSnapshots() }
        if args.contains("--space-selftest") { try? await Task.sleep(for: .milliseconds(900)); await runSpaceSelfTest() }
        if args.contains("--audio-selftest") { try? await Task.sleep(for: .milliseconds(800)); await runAudioSelfTest() }
        if args.contains("--drum-selftest") { try? await Task.sleep(for: .milliseconds(900)); await runDrumSelfTest() }
        if args.contains("--synth-selftest") { try? await Task.sleep(for: .milliseconds(900)); await runSynthSelfTest() }
        if args.contains("--key-selftest") { try? await Task.sleep(for: .milliseconds(900)); await runKeySelfTest() }
        #endif
    }

    #if DEBUG
    /// Developer check: posts real Space key presses while recording and while playing; Space must stop both.
    private func runSpaceSelfTest() async {
        var r: [String: Any] = [:]
        guard let w = NSApp.windows.first(where: { !($0 is NSPanel) && $0.isVisible }) else { return }
        func space() async {
            for down in [true, false] {
                if let ev = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49) { NSApp.postEvent(ev, atStart: false) }
                try? await Task.sleep(for: .milliseconds(80))
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        toggleDrums()
        let before = layers.count
        addTrack(.drums)
        toggleRecord()
        try? await Task.sleep(for: .milliseconds(600))
        r["recordingStarted"] = isRecording
        try? await Task.sleep(for: .milliseconds(1200))
        await space()
        r["recordingStoppedBySpace"] = !isRecording
        r["takeKept"] = layers.count == before + 1
        r["idleAfterStop"] = !isPlaying
        await space()
        r["spaceStartsPlayback"] = isPlaying
        await space()
        r["spaceStopsPlayback"] = !isPlaying
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("space-selftest.json")
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }

    /// Developer aid: renders the real interface to PNG files in light and dark, with each instrument panel, so the look can be
    /// checked without a screen. Run with `--snapshots`.
    private func renderSnapshots() {
        let dir = FileManager.default.temporaryDirectory
        func shot(_ name: String, dark: Bool, size: CGSize, _ view: some View) {
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
            NSApp.appearance = appearance
            let backdrop = dark ? Color(red: 0.05, green: 0.05, blue: 0.05) : Color(red: 0.93, green: 0.93, blue: 0.93)
            let content = view.environment(self).environment(\.snapshotting, true).environment(\.colorScheme, dark ? .dark : .light)
                .frame(width: size.width, height: size.height).padding(14).background(backdrop)
            let r = ImageRenderer(content: content); r.scale = 2
            appearance.performAsCurrentDrawingAppearance {
                if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                   let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: dir.appendingPathComponent("snap-\(name).png")) }
            }
        }
        bpm = 120
        for dark in [false, true] {
            let tag = dark ? "dark" : "light"
            synth.isOpen = false; drums.isOpen = false
            shot("\(tag)-home", dark: dark, size: CGSize(width: 1060, height: 840), WindowCard())
            synth.isOpen = true
            shot("\(tag)-synth", dark: dark, size: CGSize(width: 1060, height: 1170), WindowCard())
            synth.isOpen = false; drums.isOpen = true
            shot("\(tag)-drums", dark: dark, size: CGSize(width: 1060, height: 1170), WindowCard())
            shot("\(tag)-drums-34", dark: dark, size: CGSize(width: 1060, height: 1170), WindowCard().onAppear { })
            drums.isOpen = false
            shot("\(tag)-settings", dark: dark, size: CGSize(width: 640, height: 620), SettingsView())
            showExport = true
            shot("\(tag)-export", dark: dark, size: CGSize(width: 1060, height: 840), WindowCard())
            showExport = false
        }
        settings.appearance = settings.appearance                 // put the real window's appearance back
        KeyLog.write("snapshots written")
    }

    /// Developer check: switches the output device explicitly and records a drum pattern through it, to prove device switching
    /// works and keeps timing. Run with `--audio-selftest`.
    private func runAudioSelfTest() async {
        var r: [String: Any] = [:]
        r["devices"] = settings.devices.map { ["name": $0.name, "in": $0.inputChannels, "out": $0.outputChannels, "transport": $0.transport, "uid": $0.uid] }
        r["defaultInput"] = settings.defaultInput?.name ?? "none"; r["defaultOutput"] = settings.defaultOutput?.name ?? "none"
        if let out = settings.defaultOutput { settings.outputUID = out.uid }          // pick a specific device on purpose
        try? await Task.sleep(for: .milliseconds(500))
        r["outputSwitchedTo"] = settings.activeOutput?.name ?? "none"
        r["appliedExplicitOutput"] = appliedOutput != nil
        setBPM(120)
        var k = DrumKit.empty
        for s in [0, 4, 8, 12] { k.pattern[.hatClosed, s] = 1 }
        drums.kit = k; toggleDrums()
        addTrack(.drums)
        drums.kit = k
        await startRecording()
        try? await Task.sleep(for: .milliseconds(2600))
        await stopRecording()
        if let l = layers.last, l.hasAudio {
            let sr = NT.sampleRate, x = l.samples
            var on: [Double] = [], quiet = 1_000_000
            for i in 0..<x.count {
                let env = x[max(0, i - 23)...i].map(abs).max() ?? 0
                if env > 0.02 { if quiet >= Int(0.04 * sr) { on.append(Double(i) / sr) }; quiet = 0 } else { quiet += 1 }
            }
            r["onsets"] = on; r["errorsMs"] = on.enumerated().map { (i, t) in (t - Double(i) * 0.5) * 1000 }
        }
        settings.outputUID = nil                                                        // and back to following the system
        try? await Task.sleep(for: .milliseconds(300))
        r["backToDefault"] = settings.outputUID == nil
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audio-selftest.json")
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }

    /// Developer check: records a drum pattern through the real engine and reports how far each captured hit is from where the
    /// pattern says it should be. Run with `--drum-selftest`.
    private func runDrumSelfTest() async {
        var r: [String: Any] = [:]
        setBPM(120)
        var k = DrumKit.empty
        for s in [0, 4, 8, 12] { k.pattern[.hatClosed, s] = 1 }                // a hit every 0.5 s at 120 BPM
        drums.kit = k
        let before = layers.count
        addTrack(.drums)
        drums.kit = k
        await startRecording()
        r["recordingStarted"] = isRecording
        let t0 = t0Seconds
        try? await Task.sleep(for: .milliseconds(4400))
        let wasStep = drums.playStep
        await stopRecording()
        r["layersBefore"] = before; r["layersAfter"] = layers.count
        if let l = layers.last, l.hasAudio {
            let sr = NT.sampleRate, x = l.samples
            var onsets: [Double] = [], quiet = 1_000_000
            for i in 0..<x.count {
                let env = x[max(0, i - 23)...i].map(abs).max() ?? 0
                if env > 0.02 { if quiet >= Int(0.04 * sr) { onsets.append(Double(i) / sr) }; quiet = 0 } else { quiet += 1 }
            }
            r["takeSeconds"] = l.duration; r["peak"] = Double(x.map(abs).max() ?? 0)
            r["onsets"] = onsets
            r["errorsMs"] = onsets.enumerated().map { (i, t) in (t - Double(i) * 0.5) * 1000 }
            r["expectedHits"] = 9
            r["sawStepHighlight"] = wasStep >= 0
        } else { r["error"] = "no take" }
        _ = t0
        // Same again in 3/4: one hat on the downbeat only, so hits should fall every 1.5 s (a 3/4 bar at 120 BPM).
        setMeter(3)
        var w = DrumKit.empty; w.pattern[.hatClosed, 0] = 1; drums.kit = w
        let beforeWaltz = layers.count
        addTrack(.drums)
        drums.kit = w
        await startRecording()
        try? await Task.sleep(for: .milliseconds(4000))
        await stopRecording()
        if layers.count > beforeWaltz, let l = layers.last, l.hasAudio {
            let sr = NT.sampleRate, x = l.samples
            var on: [Double] = [], quiet = 1_000_000
            for i in 0..<x.count {
                let env = x[max(0, i - 23)...i].map(abs).max() ?? 0
                if env > 0.02 { if quiet >= Int(0.04 * sr) { on.append(Double(i) / sr) }; quiet = 0 } else { quiet += 1 }
            }
            r["threeFourOnsets"] = on
            r["threeFourErrorsMs"] = on.enumerated().map { (i, t) in (t - Double(i) * 1.5) * 1000 }
        }
        setMeter(4)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("drum-selftest.json")
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }

    /// Developer check: posts real key events through the app's event queue (as the keyboard would) with the synth open,
    /// so keys.log shows whether each one was consumed or leaked. Run with `--key-selftest`.
    private func runKeySelfTest() async {
        guard let w = NSApp.windows.first(where: { !($0 is NSPanel) && $0.isVisible }) else { KeyLog.write("selftest: no window"); return }
        func send(_ code: UInt16, _ ch: String) async {
            for down in [true, false] {
                if let ev = NSEvent.keyEvent(with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: w.windowNumber, context: nil, characters: ch, charactersIgnoringModifiers: ch, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(ev, atStart: false)
                }
                try? await Task.sleep(for: .milliseconds(down ? 90 : 60))
            }
        }
        KeyLog.write("selftest begins; synth open=\(synth.isOpen)")
        let scenarios: [(String, () -> Void)] = [
            ("A: normal (catch-all view has focus)", { releaseTextFocus(w) }),
            ("B: the SwiftUI view has focus (as after clicking a control)", { _ = w.makeFirstResponder(w.contentView) }),
            ("C: nothing has focus (the window itself)", { _ = w.makeFirstResponder(nil) }),
            ("D: CONTROL, both safety nets removed (a beep is expected here)", { KeySink.enabled = false; _ = w.makeFirstResponder(nil) }),
        ]
        for (name, setup) in scenarios {
            setup()
            KeyLog.write("=== scenario \(name) | first responder = \(w.firstResponder.map { String(describing: type(of: $0)) } ?? "nil")")
            for (code, ch) in [(0, "a"), (1, "s"), (13, "w"), (41, ";"), (11, "b")] as [(UInt16, String)] { await send(code, ch) }
        }
        KeySink.enabled = true; releaseTextFocus(w)
        KeyLog.write("selftest ends")
    }

    /// Developer check: plays notes into a live recording and reports whether the take is present, audible and aligned.
    /// Run with `--synth-selftest`; writes synth-selftest.json to the app's temp folder.
    private func runSynthSelfTest() async {
        var r: [String: Any] = [:]
        func ms(_ n: Int) async { try? await Task.sleep(for: .milliseconds(n)) }
        func mark(_ s: String) {
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("synth-selftest.progress")
            let line = "\(Date().timeIntervalSince1970) \(s)\n"
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close() }
            else { try? Data(line.utf8).write(to: url) }
        }
        mark("started")
        var quiet = SynthPatch.lead; quiet.volume = 0.25                       // audible, but not loud
        synth.load(quiet)
        let before = layers.count
        addTrack(.synth)
        mark("calling startRecording; synth.isOpen=\(synth.isOpen)")
        await startRecording()
        mark("startRecording returned; isRecording=\(isRecording)")
        r["recordingStarted"] = isRecording
        let t0 = t0Seconds
        await ms(900)
        let press1 = Clock.now(); synth.noteOn(60); await ms(600); synth.noteOff(60)
        await ms(300)
        let press2 = Clock.now(); synth.noteOn(67); await ms(600); synth.noteOff(67)
        await ms(500)
        let outputLatency = audio.outputLatency
        mark("calling stopRecording")
        await stopRecording()
        mark("stopRecording returned")

        r["layersBefore"] = before; r["layersAfter"] = layers.count
        if let l = layers.last, l.hasAudio {
            let sr = NT.sampleRate, x = l.samples
            func onset(from t: Double) -> Double? {
                let start = max(0, Int(t * sr))
                for i in start..<x.count where abs(x[i]) > 0.01 { return Double(i) / sr }
                return nil
            }
            let exp1 = press1 - t0, exp2 = press2 - t0                          // synth takes are not trimmed
            r["takeSeconds"] = l.duration
            r["peak"] = Double(x.map(abs).max() ?? 0)
            r["outputLatencyMs"] = outputLatency * 1000
            r["note1Delta_ms"] = ((onset(from: max(0, exp1 - 0.15)) ?? .nan) - exp1) * 1000
            r["note2Delta_ms"] = ((onset(from: max(0, exp2 - 0.15)) ?? .nan) - exp2) * 1000
            r["note1"] = ["expectedSec": exp1, "measuredSec": onset(from: max(0, exp1 - 0.15)) as Any]
            r["note2"] = ["expectedSec": exp2, "measuredSec": onset(from: max(0, exp2 - 0.15)) as Any]
            r["silentBeforeFirstNote"] = (x.prefix(max(0, Int((exp1 - 0.1) * sr))).map(abs).max() ?? 0) < 0.002
        } else { r["error"] = "no take was recorded" }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("synth-selftest.json")
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
        print("SYNTH-SELFTEST \(url.path)")
    }
    #endif


    func markDirty() {
        saveState = .saving
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    private func save() async {
        guard !isRecording else { return }
        let project = SavedProject(name: projectName, bpm: bpm, click: clickOn, beatsPerBar: beatsPerBar,
                                   layers: layers.map { SavedLayer(id: $0.id, name: $0.name, color: $0.colorIndex, muted: $0.muted, pan: $0.pan, roll: $0.roll, tuning: $0.tuning, volume: $0.volume) })
        let withAudio = layers
        let audioList = withAudio.map { (id: $0.id, samples: $0.samples) }
        let revs = Dictionary(uniqueKeysWithValues: withAudio.map { ($0.id, $0.revision) })
        let needWrite = Set(revs.filter { persistedRevision[$0.key] != $0.value }.keys)
        let ok = await Task.detached { (try? Persistence.save(project, audio: audioList, write: needWrite)) != nil }.value
        if ok { persistedRevision = revs; saveState = .saved } else { saveState = .failed }
    }

    func commitProjectName() {
        let cleaned = projectName.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "_").uppercased()
        projectName = cleaned.isEmpty ? "UNTITLED" : cleaned
    }

    // MARK: - Toasts

    func toast(_ text: String, seconds: Double = 3) {
        toastText = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.toastText = nil }
        }
    }
    func flash(_ key: String) {
        flashKey = key
        Task { [weak self] in try? await Task.sleep(for: .milliseconds(130)); if self?.flashKey == key { self?.flashKey = nil } }
    }

    // MARK: - Ticker

    private func tick() {
        tickCount += 1
        if isPlaying || isRecording {
            let p = currentPos()
            displayPos = p
            if isPlaying && !isRecording && maxDuration > 0 && p >= maxDuration {
                stopTransport(); pausedPos = 0; displayPos = 0
            }
        }
        if drums.isOpen { drums.playStep = (isPlaying || isRecording) ? drums.instrument.engine.currentStep : -1 }
        if let r = rec, isRecording { liveUpdate(r) }
        let vd = ScratchCore.viewDuration(forMax: max(maxDuration, displayPos))
        if vd != viewDuration { viewDuration = vd }
        if level > 0.0005 { level *= 0.86 } else if level != 0 { level = 0 }
    }

    // MARK: - Transport

    func togglePlay() {
        guard !isRecording, !isArming else { return }
        if isPlaying { stopTransport(); return }
        if !anyAudio && layers.contains(where: { $0.renderTask != nil }) { Task { await finishEdits(); if !isPlaying { togglePlay() } }; return }
        guard anyAudio || drums.isOpen else { toast("NOTHING TO PLAY YET. HIT REC."); return }
        var from = pausedPos
        if from >= maxDuration - 0.02 { from = 0 }
        pausedPos = from; displayPos = from
        startTransport(from: from, at: Clock.now() + 0.05)
    }

    func rewind() {
        guard !isRecording, !isArming else { return }
        pausedPos = 0; displayPos = 0
        if isPlaying { startTransport(from: 0, at: Clock.now() + 0.05) }
    }

    private func startTransport(from: Double, at t0: Double) {
        let items = layers.filter(\.hasAudio).map { AudioEngine.PlayItem(id: $0.id, samples: $0.playback, audible: audible($0), pan: Float($0.pan), volume: Float($0.volume)) }
        do {
            try audio.play(items: items, from: from, atHostTime: Clock.host(t0))
            t0Seconds = t0; p0 = from; isPlaying = true
            if drums.isOpen { drums.instrument.engine.start(atSeconds: t0, bpm: drumTempo, timelineOffset: from) }   // pattern bar 1 = song start
            resetClick()
        } catch {
            isPlaying = false
            toast("AUDIO ENGINE ERROR: \(error.localizedDescription.uppercased())", seconds: 5)
        }
    }

    private func stopTransport() {
        if isPlaying { pausedPos = min(currentPos(), maxDuration) }
        audio.stopPlayers(); audio.clearClicks()
        drums.instrument.engine.stop()
        isPlaying = false
        displayPos = pausedPos
    }

    private func engineChanged() {
        stopMonitor()
        if isPlaying && !isRecording { stopTransport(); toast("AUDIO DEVICE CHANGED. PRESS PLAY AGAIN.") }
    }

    // Scrubbing: dragging pauses playback and resumes from the release point.
    func scrub(fraction f: Double) {
        guard !isRecording, !isArming else { return }
        if !scrubbing { scrubbing = true; scrubWasPlaying = isPlaying; if isPlaying { stopTransport() } }
        pausedPos = min(max(0, f) * viewDuration, maxDuration)
        displayPos = pausedPos
    }
    func endScrub() {
        guard scrubbing else { return }
        scrubbing = false
        if scrubWasPlaying { startTransport(from: pausedPos, at: Clock.now() + 0.05) }
    }

    // MARK: - Metronome

    private func resetClick() {
        guard isPlaying, let bpm else { return }
        let beat = 60.0 / Double(bpm)
        clickIndex = max(firstBeatIndex(startPos: p0, beat: beat), firstBeatIndex(startPos: currentPos(), beat: beat))
        audio.clearClicks()
    }
    private func pumpClick() {
        guard isPlaying, clickOn, let bpm else { return }
        let beat = 60.0 / Double(bpm), horizon = Clock.now() + 0.12
        while true {
            let t = t0Seconds + beatOffset(index: clickIndex, beat: beat, startPos: p0)
            if t >= horizon { break }
            if t >= Clock.now() - 0.01 { audio.scheduleClick(accent: clickIndex % beatsPerBar == 0, hostTime: Clock.host(t)) }
            clickIndex += 1
        }
    }

    func setBPM(_ v: Int?) {
        bpm = v.map { clamp($0, 40, 240) }
        if drums.isOpen { drums.instrument.engine.setBPM(drumTempo) }
        resetClick(); markDirty()
    }
    func setMeter(_ beats: Int) { beatsPerBar = clamp(beats, 3, 4) }
    func nudgeBPM(_ delta: Int) { setBPM((bpm ?? (delta > 0 ? 99 : 101)) + delta) }
    func setClick(_ on: Bool) { clickOn = on; resetClick(); markDirty() }
    func tapTempo() {
        let now = Clock.now() * 1000
        if let last = tapTimes.last, now - last > 2000 { tapTimes = [] }
        tapTimes.append(now); tapCount = tapTimes.count
        if let b = bpmFromTaps(tapTimes) { setBPM(b) }
    }

    // MARK: - Layers

    private(set) var importing = false
    func acceptDrop(_ urls: [URL]) -> Bool {
        guard !isRecording, !isArming, !importing, !exportBusy else {
            toast("FINISH RECORDING OR IMPORTING BEFORE ADDING AUDIO.")
            return false
        }
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return false }
        guard !choosingTrack, !showExport else { return false }
        chooseTrack(files: files)
        return true
    }

    func confirmAudioImport() {
        guard choosingTrack, !pendingFiles.isEmpty, !isRecording, !isArming, !importing else { return }
        let files = pendingFiles
        cancelTrackChoice()
        importing = true
        Task {
            defer { importing = false }
            var added = 0, failed = [String]()
            for url in files {
                let name = url.lastPathComponent
                toast("IMPORTING " + name, seconds: 60)
                do {
                    let samples = try await Task.detached(priority: .userInitiated) {
                        try AudioImport.read(url)
                    }.value
                    if added == 0 {
                        stopTransport()
                        pausedPos = 0; displayPos = 0
                        armedID = nil
                    }
                    let layer = Layer(name: url.deletingPathExtension().lastPathComponent,
                                      colorIndex: colorCursor, samples: samples)
                    layers.append(layer); colorCursor += 1; added += 1
                    markDirty()
                } catch { failed.append(name) }
            }
            if !failed.isEmpty {
                toast("COULD NOT IMPORT " + failed.prefix(3).joined(separator: ", "), seconds: 6)
            } else {
                toast(added == 1 ? "AUDIO TRACK ADDED" : "\(added) AUDIO TRACKS ADDED")
            }
        }
    }

    private func applyGains() { refreshMonitor(); for l in layers { audio.setAudible(l.id, audible(l)) } }
    func toggleMute(_ l: Layer) { l.muted.toggle(); applyGains(); markDirty() }
    func toggleSolo(_ l: Layer) { l.solo.toggle(); applyGains() }
    func setVolume(_ l: Layer, _ value: Double) {
        l.volume = clamp(value,0,1)
        audio.setVolume(l.id,Float(l.volume))
        refreshMonitor()
        markDirty()
    }
    func setPan(_ l: Layer, _ v: Double) { l.pan = clamp(v, -1, 1); audio.setPan(l.id, Float(l.pan)); refreshMonitor(); markDirty() }
    /// An unarmed transport never creates a recording destination.
    func setArmed(_ id: UUID?) {
        guard !importing else { return }
        guard !isRecording, !isArming else { return }
        armedID = (armedID == id) ? nil : id
        guard let layer = layers.first(where: { $0.id == armedID }) else { return }
        if let roll = layer.roll {
            if let kit = roll.kit { drums.load(kit); openInstrument(.drums) }
            else {
                if let patch = roll.patch { synth.load(patch) }
                openInstrument(.synth)
            }
        } else {
            openInstrument(nil)
        }
    }

    func deleteLayer(_ l: Layer) {
        guard !isArming, !l.isRecording, let idx = layers.firstIndex(where: { $0.id == l.id }) else { return }
        if editorID == l.id { editorID = nil }
        l.renderTask?.cancel(); l.renderTask = nil; l.pendingRoll = nil
        disableMonitor(l)
        audio.setAudible(l.id, false)
        deletes.push(l, index: idx, at: Clock.now())
        if armedID == l.id { armedID = nil }
        withAnimation(.easeOut(duration: 0.16)) { layers.removeAll { $0.id == l.id } }
        applyGains(); markDirty()
        deleteExpiry[l.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            self.deletes.drop(l.id); self.audio.removePlayer(l.id); self.deleteExpiry[l.id] = nil
            self.refreshUndoPill(restart: false)
        }
        refreshUndoPill(restart: true)
    }

    private func undoDelete() {
        guard let e = deletes.undo() else { return }
        deleteExpiry[e.item.id]?.cancel(); deleteExpiry[e.item.id] = nil
        withAnimation(.easeOut(duration: 0.2)) { layers.insert(e.item, at: min(e.index, layers.count)) }
        applyGains()
        if isPlaying { startTransport(from: currentPos(), at: Clock.now() + 0.05) }
        refreshUndoPill(restart: false); markDirty()
    }

    private func offerTakeUndo(_ l: Layer, samples: [Float], peaks: [Float]) {
        takeUndo?.task?.cancel()
        var t = TakeUndo(layer: l, samples: samples, peaks: peaks, roll: l.roll, tuning: l.tuning, at: Clock.now())
        t.task = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.takeUndo = nil; self?.refreshUndoPill(restart: false)
        }
        takeUndo = t
        refreshUndoPill(restart: true)
    }
    private func undoTake() {
        guard let t = takeUndo else { return }
        t.task?.cancel(); takeUndo = nil
        if layers.contains(where: { $0.id == t.layer.id }) {
            t.layer.restore(samples: t.samples, peaks: t.peaks)
            t.layer.loadEdits(t.roll, t.tuning)
            if t.roll != nil { disableMonitor(t.layer) }
            if isPlaying { startTransport(from: currentPos(), at: Clock.now() + 0.05) }
            markDirty()
        }
        refreshUndoPill(restart: false)
    }

    var hasUndo: Bool { deletes.count > 0 || takeUndo != nil }
    /// The most recent action is undone first, whether it was a delete or a replaced take.
    func undoAction() {
        if let t = takeUndo, deletes.count == 0 || t.at > (deletes.items.last?.at ?? 0) { undoTake() } else { undoDelete() }
    }
    private func refreshUndoPill(restart: Bool) {
        let n = deletes.count
        guard n > 0 || takeUndo != nil else { undoPill = nil; return }
        let takeNewer = takeUndo.map { n == 0 || $0.at > (deletes.items.last?.at ?? 0) } ?? false
        let text = takeNewer ? "Take replaced —" : n > 1 ? "\(n) layers deleted —" : "Layer deleted —"
        if restart || undoPill == nil { undoPill = UndoPillState(text: text, token: UUID()) } else { undoPill?.text = text }
    }

    // MARK: - Recording

    func toggleRecord() { Task { if isRecording { await stopRecording() } else { await startRecording() } } }

    private func requestMic() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    func startRecording() async {
        await finishEdits()
        guard !importing else { toast("WAIT FOR AUDIO IMPORT TO FINISH."); return }
        guard !isRecording, !isArming else { return }
        guard let layer = RecordingTarget.resolve(layers, armedID: armedID, isDrum: { $0.roll?.kit != nil }) else {
            chooseTrack()
            return
        }
        if editorID != nil, let roll = layer.roll {
            if let kit = roll.kit { drums.load(kit); openInstrument(.drums) }
            else {
                if let patch = roll.patch { synth.load(patch) }
                openInstrument(.synth)
            }
        }
        if layers.count == 1, let kit = layer.roll?.kit {
            armedID = layer.id
            if !drums.isOpen {
                drums.load(kit)
                openInstrument(.drums)
            }
        }
        let playDrums = layer.roll?.kit != nil
        let playSynth = layer.roll != nil && !playDrums
        let useMic = layer.roll == nil
        guard (useMic && openInstrument == nil) || (playSynth && synth.isOpen) || (playDrums && drums.isOpen) else {
            toast(useMic ? "CLOSE THE INSTRUMENT TO RECORD AUDIO." : playDrums ? "OPEN DRUMS TO RECORD THIS TRACK." : "OPEN SYNTH TO RECORD THIS TRACK.")
            return
        }
        editorID = nil
        isArming = true
        defer { isArming = false }
        stopTransport()
        if useMic, await !requestMic() {
            toast("ALLOW MICROPHONE ACCESS IN SYSTEM SETTINGS.")
            return
        }
        let state = RecordingState(layer: layer)
        let t0 = Clock.now() + 0.30                      // shared start: capture, playback and synth all begin here

        if useMic {
            let cap = MicCapture(deviceID: settings.inputDeviceID, channel: settings.effectiveChoice, label: settings.inputSummary)
            cap.onUpdate = { [weak self, weak state] bins, peak, frames in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureUpdate(state, bins, peak, frames) } }
            }
            do { try cap.start(at: t0); state.capture = cap; inputLabel = "MIC · \(cap.deviceName)" }
            catch { toast("MIC ERROR: " + error.localizedDescription.uppercased()); return }
        }
        layer.beginLive()

        if playSynth {
            try? audio.ensureRunning()
            state.liveSynth = true
            inputLabel = "SYNTH · \(synth.patch.name)"
            synth.instrument.engine.log.begin(t0)
            for key in synth.pressed { synth.instrument.engine.logHeld(key, at: t0) }
            synth.instrument.beginCapture(at: t0) { [weak self, weak state] bins, peak, frames in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureUpdate(state, bins, peak, frames) } }
            }
        } else if playDrums {
            try? audio.ensureRunning()
            state.liveDrums = true
            inputLabel = "DRUMS · \(drums.kit.name)"
            drums.instrument.engine.log.begin(t0)
            drums.instrument.beginCapture(at: t0) { [weak self, weak state] bins, peak, frames in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.captureUpdate(state, bins, peak, frames) } }
            }
        }

        rec = state
        startTransport(from: 0, at: t0)
        isRecording = true

        // Say so out loud if nothing is arriving, instead of quietly recording silence.
        Task { [weak self, weak state] in
            try? await Task.sleep(for: .seconds(2.1))
            guard let self, let s = state, self.rec === s, self.isRecording, s.capture != nil else { return }
            if s.frames == 0 { self.toast("THE RECORDER IS GETTING NO AUDIO. CHECK THE INPUT DEVICE IN SYSTEM SETTINGS ▸ SOUND ▸ INPUT.", seconds: 7) }
            else if s.peakMax < 0.0005 { self.toast("MIC IS ON BUT SILENT. CHECK THE INPUT DEVICE IN SYSTEM SETTINGS ▸ SOUND ▸ INPUT.", seconds: 7) }
        }
    }

    private func captureUpdate(_ s: RecordingState?, _ bins: [Float], _ peak: Float, _ frames: Int) {
        guard let s, rec === s else { return }
        s.layer.appendLive(bins: bins, frames: frames)
        s.frames = frames; s.peakMax = max(s.peakMax, peak); s.recentPeak = max(s.recentPeak, peak)
        level = max(level, peak)
    }

    private func liveUpdate(_ s: RecordingState) {
        if tickCount % 9 == 0 {
            let db = s.recentPeak > 1e-5 ? max(-80, Int((20 * log10(s.recentPeak)).rounded())) : -80
            s.recentPeak *= 0.5
            let src = s.capture.map { "MIC · \($0.deviceName)" } ?? (s.liveSynth ? "SYNTH · \(synth.patch.name)" : s.liveDrums ? "DRUMS · \(drums.kit.name)" : "SYNTH")
            inputLabel = "\(src) · \(db <= -80 ? "-∞" : "\(db)") dB"
        }
    }

    func stopRecording() async {
        guard isRecording, let s = rec else { return }
        isRecording = false
        let outLatency = audio.outputLatency
        stopTransport(); audio.stopSynth()
        rec = nil

        var data: [Float]
        var latency = 0.0
        if let cap = s.capture {
            latency = clamp(outLatency + cap.inputLatency, 0, 0.3)       // what you hear is late, so what you play lands late
            data = cap.stop()
        } else if s.liveSynth {
            // No latency trim for the synth: the player hears it through the same output as the backing, so both arrive equally
            // late and playing in time with what you hear is already in time. (A microphone is different: you hear your
            // instrument instantly but the backing late, so those takes are trimmed.)
            data = synth.instrument.endCapture()
        } else if s.liveDrums {
            // Sequenced hits sit exactly where the pattern puts them on the transport's clock, and pad hits are heard through the
            // same output as the backing, so (like the synth) there is nothing to trim.
            data = drums.instrument.endCapture()
        } else { data = [] }
        data = Array(data.dropFirst(min(Int(latency * NT.sampleRate), max(0, data.count - 1))))

        let layer = s.layer
        let duration = Double(data.count)/NT.sampleRate
        var sequence: Roll?
        if s.liveSynth {
            sequence = Roll(notes: synth.instrument.engine.log.finish(duration), bpm: bpm ?? 100, patch: synth.patch)
        } else if s.liveDrums {
            sequence = Roll(notes: drums.instrument.engine.log.finish(duration), bpm: bpm ?? 100, kit: drums.kit)
        }
        if s.liveDrums && sequence?.notes.isEmpty == true && !s.prev.samples.isEmpty {
            layer.restore(samples: s.prev.samples, peaks: s.prev.peaks)
            toast("NO DRUM HITS · PREVIOUS TAKE KEPT")
            markDirty()
        } else if data.count < Int(NT.sampleRate * 0.15) {
            layer.restore(samples: s.prev.samples, peaks: s.prev.peaks)
            markDirty()
            toast("TOO SHORT. TAKE DISCARDED.")
        } else {
            layer.isRecording = false
            layer.setAudio(data)
            if !s.prev.samples.isEmpty { offerTakeUndo(layer, samples: s.prev.samples, peaks: s.prev.peaks) }
            else if !s.liveDrums || layers.count != 1 { armedID = nil }
            layer.loadEdits(sequence, layer.tuning)
            applyGains(); markDirty()
        }
        pausedPos = 0; displayPos = 0
        inputLabel = "MIC"
    }

    // MARK: - Audio devices

    @ObservationIgnored private var appliedOutput: AudioDeviceID?
    @ObservationIgnored private var applyingOutput = false

    /// Routes playback to the output chosen in Settings (or the system default). Playback stops, since the engine restarts.
    private func applyOutputDevice() {
        guard !applyingOutput else { return }
        stopMonitor()
        guard !isRecording, !isArming else { toast("STOP RECORDING BEFORE CHANGING THE OUTPUT."); return }
        applyingOutput = true; defer { applyingOutput = false }
        if isPlaying { stopTransport() }
        do {
            try audio.setOutputDevice(settings.outputDeviceID)
            appliedOutput = settings.outputDeviceID
        } catch {
            toast("COULD NOT USE THAT OUTPUT (\(error.localizedDescription.uppercased())). USING THE SYSTEM DEFAULT.", seconds: 6)
            settings.outputUID = nil
        }
    }

    /// A device was plugged in or out, or the system default changed.
    private func devicesChanged() {
        if let uid = settings.outputUID, settings.device(uid: uid) == nil, appliedOutput != nil {
            toast("YOUR OUTPUT WAS UNPLUGGED. USING THE SYSTEM DEFAULT.", seconds: 5)
            appliedOutput = nil
            applyOutputDevice()
        } else if settings.outputUID != nil, let id = settings.outputDeviceID, appliedOutput != id {
            applyOutputDevice()                                    // it came back
        }
        if let uid = settings.inputUID, settings.device(uid: uid) == nil { stopMonitor(); toast("YOUR INPUT IS NOT CONNECTED. USING THE SYSTEM DEFAULT.", seconds: 5) }
    }

    // MARK: - Synth panel

    enum Instrument { case synth, drums }
    var openInstrument: Instrument? { synth.isOpen ? .synth : drums.isOpen ? .drums : nil }

    /// Opens one instrument (or none). Only one panel is open at a time, and the window only resizes when a panel appears or goes.
    func openInstrument(_ target: Instrument?) {
        guard !isRecording, !isArming else { return }
        if target != nil { editorID = nil }
        let before = openInstrument
        guard target != before else { return }
        withAnimation(.easeOut(duration: 0.18)) { synth.isOpen = target == .synth; drums.isOpen = target == .drums }
        if target != .synth { synth.allOff() }
        if target != nil { try? audio.ensureRunning() }
        if target == .drums, isPlaying { startDrumsNow() }                  // opened mid-play: fall in on the next step
        if target != .drums { drums.instrument.engine.stop() }
        if before == nil || target == nil { resizeWindow(forPanel: target != nil) }
    }
    func toggleSynth() { openInstrument(synth.isOpen ? nil : .synth) }
    func toggleDrums() { openInstrument(drums.isOpen ? nil : .drums) }

    /// A preset also sets the project tempo, but only if you have not chosen one.
    func loadDrumPreset(_ kit: DrumKit) {
        if kit.beatsPerBar != beatsPerBar { setMeter(kit.beatsPerBar) }
        drums.load(kit)
        if bpm == nil { setBPM(kit.suggestedBPM) }
    }
    private var drumTempo: Double { Double(bpm ?? 100) }
    private func startDrumsNow() {
        let lead = 0.03
        drums.instrument.engine.start(atSeconds: Clock.now() + lead, bpm: drumTempo, timelineOffset: currentPos() + lead)
    }

    /// Makes room for the panel instead of squeezing the layers, keeping the window's top edge where it is.
    private func resizeWindow(forPanel open: Bool) {
        guard let w = NSApp.keyWindow?.sheetParent ?? NSApp.mainWindow ?? NSApp.keyWindow else { return }
        var f = w.frame
        let newHeight = max(w.minSize.height, f.height + (open ? InstrumentPanel.height : -InstrumentPanel.height))
        f.origin.y -= newHeight - f.height
        f.size.height = newHeight
        if let vis = (w.screen ?? NSScreen.main)?.visibleFrame, f.minY < vis.minY {
            f.origin.y = vis.minY
            f.size.height = min(f.height, vis.height)
        }
        w.setFrame(f, display: true, animate: true)
    }


    // MARK: - Save / Open project file

    private static var projectType: UTType? { UTType(filenameExtension: ProjectArchive.fileExtension) }

    /// Writes the whole project (audio included) to a single .scratch file. The first save asks where.
    func saveProject(saveAs: Bool = false) async {
        await finishEdits()
        guard !layers.isEmpty, !isRecording, !isArming else { return }
        var target = saveAs ? nil : projectURL
        if target == nil {
            let panel = NSSavePanel()
            panel.title = "Save Project"; panel.message = "Choose where to save this project."; panel.prompt = "Save"
            panel.nameFieldStringValue = safeName(projectName) + "." + ProjectArchive.fileExtension
            panel.canCreateDirectories = true
            if let t = Self.projectType { panel.allowedContentTypes = [t] }
            guard panel.runModal() == .OK, let u = panel.url else { return }
            target = u
        }
        guard let url = target else { return }
        let saved = layers
        let header = ProjectArchive.Header(name: projectName, bpm: bpm, click: clickOn,
            layers: saved.map { .init(id: $0.id, name: $0.name, color: $0.colorIndex, muted: $0.muted, pan: $0.pan, frames: 0, roll: $0.roll, tuning: $0.tuning, volume: $0.volume) },
            beatsPerBar: beatsPerBar)
        let audioData = saved.map(\.samples)
        let result = await Task.detached { () -> Result<Void, Error> in
            let data = ProjectArchive.encode(header, audio: audioData)
            do { try data.write(to: url, options: .atomic); return .success(()) }
            catch { do { try data.write(to: url); return .success(()) } catch { return .failure(error) } }   // sandboxed save panels can refuse the temp file
        }.value
        switch result {
        case .success: projectURL = url; toast("SAVED “\(url.lastPathComponent)”", seconds: 3.5)
        case .failure(let e): toast("COULD NOT SAVE: \(e.localizedDescription.uppercased())", seconds: 6)
        }
    }

    /// Replaces the current project with one from a .scratch file.
    func openProject() async {
        guard !importing else { toast("WAIT FOR AUDIO IMPORT TO FINISH."); return }
        guard !isRecording, !isArming else { return }
        let panel = NSOpenPanel()
        panel.title = "Open Project"; panel.message = "Choose a Scratch project."; panel.prompt = "Open"
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.data]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !layers.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Replace the current project?"
            alert.informativeText = "Opening “\(url.lastPathComponent)” replaces what is on screen. Save the current project first if you want to keep it."
            alert.addButton(withTitle: "Replace"); alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }
        let loaded = await Task.detached { Result { try ProjectArchive.decode(Data(contentsOf: url)) } }.value
        switch loaded {
        case .failure(let e):
            let why = (e as? ProjectArchive.ArchiveError) == .notAProject ? "THAT IS NOT A SCRATCH PROJECT." : "THAT PROJECT FILE IS DAMAGED OR INCOMPLETE."
            toast(why, seconds: 5)
        case .success(let (header, audioData)):
            stopTransport()
            stopMonitor()
            editorID = nil
            for l in layers { l.renderTask?.cancel(); audio.removePlayer(l.id) }
            deleteExpiry.values.forEach { $0.cancel() }; deleteExpiry = [:]
            deletes = DeleteStack<Layer>(); takeUndo?.task?.cancel(); takeUndo = nil; undoPill = nil
            layers = zip(header.layers, audioData).map { h, samples in
                let l = Layer(id: h.id, name: h.name, colorIndex: h.color, samples: samples)
                l.loadEdits(h.roll, h.tuning); l.muted = h.muted; l.pan = clamp(h.pan, -1, 1); l.volume = clamp(h.volume ?? 1,0,1)
                return l
            }
            armedID = nil; pausedPos = 0; displayPos = 0; colorCursor = layers.count
            projectName = header.name; bpm = header.bpm.map { clamp($0, 40, 240) }; clickOn = header.click; beatsPerBar = clamp(header.beatsPerBar ?? 4, 3, 4)
            persistedRevision = [:]                       // everything is new to the working copy
            projectURL = url.pathExtension == ProjectArchive.fileExtension ? url : nil
            markDirty()
            toast("OPENED “\(url.lastPathComponent)”", seconds: 3.5)
        }
    }

    // MARK: - Export

    var exportFormat: ExportFormat = .wav
    func currentExportPlan() -> ExportPlan {
        exportPlan(layers: layers.filter(\.hasAudio).map { ExportLayerInfo(id: $0.id, name: $0.name, muted: $0.muted, duration: $0.duration, pan: $0.pan) },
                   project: projectName, bpm: bpm, format: exportFormat)
    }
    func openExport() {
        if layers.contains(where: { $0.renderTask != nil }) { Task { await finishEdits(); openExport() }; return }
        guard !isRecording, !isArming, anyAudio else { return }; exportProgress = nil; showExport = true }
    func closeExport() { if !exportBusy { showExport = false } }

    private func renderExport(_ plan: ExportPlan, progress: @escaping @Sendable (Double) -> Void) async throws -> [(name: String, data: Data)] {
        let stems: [(String, [Float], Double, Double)] = plan.items.filter(\.included).compactMap { item in
            layers.first { $0.id == item.id }.map { (item.file, $0.playback, $0.pan, $0.volume) }
        }
        let frames = plan.frames, mixName = plan.mixFile, stereo = plan.mixIsStereo
        let tempo = bpm, meter = beatsPerBar, format = plan.format
        return try await Task.detached(priority: .userInitiated) {
            var out: [(name: String, data: Data)] = [], padded: [[Float]] = []
            for (i, s) in stems.enumerated() {
                let p = padTo(s.1, frames: frames, volume: s.3)
                padded.append(p); out.append((s.0, try format.encode(p, bpm: tempo, meter: meter)))
                progress(Double(i + 1) / Double(stems.count + 1) * 0.7)
            }
            if stereo {                                   // panned: the mix needs two channels
                let m = mixDownStereo(zip(padded, stems).map { (samples: $0.0, pan: $0.1.2) }, frames: frames)
                out.append((mixName, try format.encode(m.left, right: m.right, bpm: tempo, meter: meter)))
            } else {
                out.append((mixName, try format.encode(mixDown(padded, frames: frames), bpm: tempo, meter: meter)))
            }
            progress(0.75)
            return out
        }.value
    }

    func saveExportToFolder() async {
        guard !exportBusy else { return }
        let plan = currentExportPlan()
        guard plan.mixIncluded else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.prompt = "Export"; panel.message = "Choose where to export the stems and \(plan.mixFile)"
        guard panel.runModal() == .OK, let dir = panel.url else { exportProgress = ExportProgress(fraction: 0, message: "CANCELLED."); return }
        exportBusy = true; defer { exportBusy = false }
        exportProgress = ExportProgress(fraction: 0.02, message: "RENDERING STEMS…")
        do {
            let files = try await renderExport(plan) { f in DispatchQueue.main.async { MainActor.assumeIsolated { self.exportProgress = ExportProgress(fraction: f, message: "RENDERING STEMS…") } } }
            var urls: [URL] = []
            for (i, f) in files.enumerated() {
                let url = dir.appendingPathComponent(f.name)
                try f.data.write(to: url, options: .atomic); urls.append(url)
                exportProgress = ExportProgress(fraction: 0.75 + 0.25 * Double(i + 1) / Double(files.count), message: "WRITING \(i + 1)/\(files.count)")
            }
            exportProgress = ExportProgress(fraction: 1, message: "✓ SAVED \(files.count) FILES TO “\(dir.lastPathComponent)”")
            NSWorkspace.shared.activateFileViewerSelecting(urls)
        } catch {
            exportProgress = ExportProgress(fraction: 0, message: "COULD NOT WRITE: \(error.localizedDescription.uppercased())")
        }
    }

    // MARK: - Keyboard

    @ObservationIgnored private var capsTracker = CapsLockTracker(initial: NSEvent.modifierFlags.contains(.capsLock))

    /// Caps Lock opens and closes the drum machine. It arrives as a modifier change, not a key press, and is never consumed,
    /// so the system's own Caps Lock behaviour (the light, capital letters) is untouched.
    private func handleModifierChange(_ e: NSEvent) -> NSEvent? {
        let flipped = capsTracker.changed(to: e.modifierFlags.contains(.capsLock))
        guard flipped, let w = e.window, !(w is NSPanel), NSApp.modalWindow == nil, !showExport,
              !(w.firstResponder is NSText) else { return e }                              // while typing, Caps Lock just means capitals
        toggleDrums()
        return e
    }

    /// Space stops whatever is running: a recording, playback, or the drum pattern. When nothing is running it starts playback.
    private func spaceBar() {
        if isRecording { Task { await stopRecording() } } else { togglePlay() }
    }

    /// Space play/pause, R record, Return rewind, 1-9 arm a track (0 = disarm), Tab synth, ⌘Z undo, Esc closes panels.
    /// Every plain key press in the main window is either used or swallowed: a key the app ignores would reach macOS,
    /// which answers with its "unhandled key" beep.
    private func handleKey(_ e: NSEvent) -> NSEvent? {
        let result = route(e)
        #if DEBUG
        KeyLog.write("\(e.type == .keyDown ? "down" : "up  ") code=\(e.keyCode) repeat=\(e.isARepeat) window=\(e.window.map { String(describing: type(of: $0)) } ?? "nil") "
                     + "responder=\(e.window?.firstResponder.map { String(describing: type(of: $0)) } ?? "nil") -> \(result == nil ? "CONSUMED" : "PASSED ON")")
        #endif
        return result
    }

    private func route(_ e: NSEvent) -> NSEvent? {
        if choosingTrack || e.window?.sheetParent != nil { return e }
        if e.type == .flagsChanged { return handleModifierChange(e) }
        if e.type == .keyUp { return synth.release(keyCode: e.keyCode) ? nil : e }
        // Save/open panels and alerts keep their normal keyboard behaviour (typing to select a file must not start a recording).
        guard let w = e.window, !(w is NSPanel), NSApp.modalWindow == nil else { return e }
        if e.keyCode == 53 {
            if w.firstResponder is NSText { releaseTextFocus(w); return nil }               // Esc leaves a text field
            if showExport { closeExport(); return nil }
            if showBPM { showBPM = false; return nil }
            editorID = nil
            return nil
        }
        if w.firstResponder is NSText { return e }                                       // typing in a text field
        let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if mods.contains(.command), !mods.contains(.shift), !mods.contains(.option), !mods.contains(.control), e.keyCode == 6 {
            if editorID != nil && !showExport { editorUndo += 1 }
            else if hasUndo { undoAction() }                                                  // ⌘Z
            return nil
        }
        if showExport { return mods.contains(.command) ? e : nil }                       // the export panel is modal: swallow stray keys

        if editorID != nil, e.keyCode == 51 || e.keyCode == 117 { editorDelete += 1; return nil }
        let action = KeyRouter.route(keyCode: e.keyCode, character: e.charactersIgnoringModifiers,
                                     hasMenuModifier: !mods.intersection([.command, .control, .option]).isEmpty,
                                     isRepeat: e.isARepeat, synthOpen: synth.isOpen, drumsOpen: drums.isOpen)
        switch action {
        case .passThrough: return e
        case .consume: break
        case .note(let semitone): synth.press(keyCode: e.keyCode, semitone: semitone)
        case .octaveDown: synth.octaveDown()
        case .octaveUp: synth.octaveUp()
        case .toggleSynth: toggleSynth()
        case .pad(let i): drums.hit(DrumVoice.allCases[i])
        case .playPause: flash("play"); spaceBar()
        case .record: flash("rec"); toggleRecord()
        case .rewind: flash("rew"); rewind()
        case .arm(let n):
            if n == 0 { if armedID != nil { setArmed(armedID) } }
            else if n <= layers.count, armedID != layers[n - 1].id { setArmed(layers[n - 1].id) }
        }
        return nil
    }
}
