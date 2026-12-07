import AppKit
import AVFoundation
import CoreMedia
import SoundAnalysis
import UniformTypeIdentifiers

// MARK: - Sensitivity & Volume

enum Sensitivity: Double, CaseIterable {
    case high = 0.35
    case medium = 0.55
    case low = 0.75

    var title: String {
        switch self {
        case .high: return "Высокая (35%)"
        case .medium: return "Средняя (55%)"
        case .low: return "Низкая (75%)"
        }
    }
}

enum VolumeLevel: Float, CaseIterable {
    case max = 1.0
    case high = 0.75
    case medium = 0.50
    case low = 0.25

    var title: String {
        "\(Int(rawValue * 100))%"
    }
}

// MARK: - Sound Analysis Observer

final class SneezeObserver: NSObject, SNResultsObserving, @unchecked Sendable {
    private let onSneeze: @Sendable (Double) -> Void
    private let thresholdLock = NSLock()
    private var _threshold: Double

    var threshold: Double {
        get {
            thresholdLock.lock()
            defer { thresholdLock.unlock() }
            return _threshold
        }
        set {
            thresholdLock.lock()
            defer { thresholdLock.unlock() }
            _threshold = newValue
        }
    }

    init(threshold: Double, onSneeze: @escaping @Sendable (Double) -> Void) {
        self._threshold = threshold
        self.onSneeze = onSneeze
    }

    func request(_ request: SNRequest, didProduce result: SNResult) {
        guard let classificationResult = result as? SNClassificationResult,
              let sneeze = classificationResult.classification(forIdentifier: "sneeze") else {
            return
        }

        if sneeze.confidence >= threshold {
            onSneeze(sneeze.confidence)
        }
    }

    func request(_ request: SNRequest, didFailWithError error: Error) {
        NSLog("BudZdorov: SoundAnalysis error: \(error.localizedDescription)")
    }
}

// MARK: - LaunchAgent Helper

enum LaunchAtLoginManager {
    static let label = "com.daniil.budzdorov"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func setEnabled(_ enabled: Bool) {
        let fm = FileManager.default
        if enabled {
            guard let executablePath = Bundle.main.executablePath else { return }
            let dir = plistURL.deletingLastPathComponent()
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

            let plist: [String: Any] = [
                "Label": label,
                "ProgramArguments": [executablePath],
                "RunAtLoad": true,
                "KeepAlive": false
            ]

            if let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) {
                try? data.write(to: plistURL, options: .atomic)
            }
        } else {
            try? fm.removeItem(at: plistURL)
        }
    }
}

// MARK: - App Delegate

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, AVAudioPlayerDelegate {
    private let defaults = UserDefaults.standard
    private let sensitivityKey = "sensitivityThreshold"
    private let volumeKey = "playbackVolume"
    private let customAudioKey = "customAudioPath"

    private var statusItem: NSStatusItem!
    private var statusMenuItem: NSMenuItem!
    private var countMenuItem: NSMenuItem!
    private var toggleMenuItem: NSMenuItem!
    private var resetAudioMenuItem: NSMenuItem!
    private var micSettingsMenuItem: NSMenuItem!
    private var launchAtLoginMenuItem: NSMenuItem!
    private var sensitivityMenuItems: [Sensitivity: NSMenuItem] = [:]
    private var volumeMenuItems: [VolumeLevel: NSMenuItem] = [:]

    private var menuBarIconActive: NSImage?
    private var menuBarIconDimmed: NSImage?

    private let analysisQueue = DispatchQueue(label: "com.daniil.budzdorov.analysis", qos: .userInitiated)
    private var audioEngine: AVAudioEngine?
    private var streamAnalyzer: SNAudioStreamAnalyzer?
    private var observer: SneezeObserver?
    private var audioPlayer: AVAudioPlayer?

    private var sensitivity: Sensitivity = .medium
    private var volume: VolumeLevel = .max
    private var isPaused = false
    private var isPlaying = false
    private var micPermissionDenied = false
    private var sneezeCount = 0
    private var lastConfidence: Double?
    private var cooldownUntil: Date = .distantPast
    private var restartWorkItem: DispatchWorkItem?

    private let postPlaybackCooldown: TimeInterval = 4.0

    func applicationDidFinishLaunching(_ notification: Notification) {
        loadPreferences()
        prepareMenuBarIcons()
        setupStatusItem()
        observeSystemNotifications()
        requestMicrophoneAndStart()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stopListening()
    }

    // MARK: - Preferences

    private func loadPreferences() {
        let savedSensitivity = defaults.double(forKey: sensitivityKey)
        if let matched = Sensitivity(rawValue: savedSensitivity) {
            sensitivity = matched
        }

        if defaults.object(forKey: volumeKey) != nil {
            let savedVolume = defaults.float(forKey: volumeKey)
            if let matched = VolumeLevel(rawValue: savedVolume) {
                volume = matched
            }
        }
    }

    private var currentAudioURL: URL? {
        if let customPath = defaults.string(forKey: customAudioKey),
           FileManager.default.fileExists(atPath: customPath) {
            return URL(fileURLWithPath: customPath)
        }
        return Bundle.main.url(forResource: "bud_zdorov", withExtension: "mp3")
    }

    // MARK: - Menu Bar Icons

    private func prepareMenuBarIcons() {
        guard let iconURL = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
              let source = NSImage(contentsOf: iconURL) else {
            return
        }

        menuBarIconActive = renderMenuBarIcon(from: source, alpha: 1.0)
        menuBarIconDimmed = renderMenuBarIcon(from: source, alpha: 0.42)
    }

    private func renderMenuBarIcon(from source: NSImage, alpha: CGFloat) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { rect in
            let path = NSBezierPath(roundedRect: rect, xRadius: 4.5, yRadius: 4.5)
            path.addClip()
            source.draw(
                in: rect,
                from: NSRect(origin: .zero, size: source.size),
                operation: .sourceOver,
                fraction: alpha
            )
            return true
        }
        image.isTemplate = false
        return image
    }

    // MARK: - Menu Bar UI

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()

        statusMenuItem = NSMenuItem(title: "Будь здоров: запуск...", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)

        countMenuItem = NSMenuItem(title: "Чихов поймано: 0", action: nil, keyEquivalent: "")
        countMenuItem.isEnabled = false
        menu.addItem(countMenuItem)

        menu.addItem(.separator())

        toggleMenuItem = NSMenuItem(title: "Пауза", action: #selector(toggleListening), keyEquivalent: "p")
        toggleMenuItem.target = self
        menu.addItem(toggleMenuItem)

        let testItem = NSMenuItem(title: "Проверить звук", action: #selector(testSound), keyEquivalent: "t")
        testItem.target = self
        menu.addItem(testItem)

        let volumeRoot = NSMenuItem(title: "Громкость", action: nil, keyEquivalent: "")
        let volumeMenu = NSMenu()
        for level in VolumeLevel.allCases {
            let item = NSMenuItem(title: level.title, action: #selector(selectVolume(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level.rawValue
            item.state = (level == volume) ? .on : .off
            volumeMenu.addItem(item)
            volumeMenuItems[level] = item
        }
        volumeRoot.submenu = volumeMenu
        menu.addItem(volumeRoot)

        let sensitivityRoot = NSMenuItem(title: "Чувствительность", action: nil, keyEquivalent: "")
        let sensitivityMenu = NSMenu()
        for level in Sensitivity.allCases {
            let item = NSMenuItem(title: level.title, action: #selector(selectSensitivity(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = level.rawValue
            item.state = (level == sensitivity) ? .on : .off
            sensitivityMenu.addItem(item)
            sensitivityMenuItems[level] = item
        }
        sensitivityRoot.submenu = sensitivityMenu
        menu.addItem(sensitivityRoot)

        menu.addItem(.separator())

        let chooseAudioItem = NSMenuItem(title: "Выбрать другой аудиофайл...", action: #selector(chooseAudioFile), keyEquivalent: "")
        chooseAudioItem.target = self
        menu.addItem(chooseAudioItem)

        resetAudioMenuItem = NSMenuItem(title: "Вернуть стандартный звук", action: #selector(resetAudioFile), keyEquivalent: "")
        resetAudioMenuItem.target = self
        menu.addItem(resetAudioMenuItem)

        menu.addItem(.separator())

        launchAtLoginMenuItem = NSMenuItem(title: "Запускать при входе в систему", action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
        launchAtLoginMenuItem.target = self
        menu.addItem(launchAtLoginMenuItem)

        micSettingsMenuItem = NSMenuItem(title: "Открыть настройки микрофона", action: #selector(openMicrophoneSettings), keyEquivalent: "")
        micSettingsMenuItem.target = self
        micSettingsMenuItem.isHidden = true
        menu.addItem(micSettingsMenuItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(title: "Выход", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        updateUI()
    }

    private func updateUI() {
        let fallbackSymbol: String
        let statusText: String
        let isDimmed: Bool

        if micPermissionDenied {
            fallbackSymbol = "mic.slash.fill"
            statusText = "Статус: нет доступа к микрофону"
            isDimmed = true
        } else if isPlaying {
            fallbackSymbol = "speaker.wave.3.fill"
            statusText = "Статус: Будь здоров!"
            isDimmed = false
        } else if isPaused {
            fallbackSymbol = "mic.slash"
            statusText = "Статус: на паузе"
            isDimmed = true
        } else if audioEngine?.isRunning == true {
            fallbackSymbol = "mic.fill"
            statusText = "Статус: слушаю микрофон"
            isDimmed = false
        } else {
            fallbackSymbol = "mic"
            statusText = "Статус: подключение к микрофону..."
            isDimmed = true
        }

        if let button = statusItem.button {
            if isPlaying {
                let image = NSImage(systemSymbolName: "speaker.wave.3.fill", accessibilityDescription: "Будь здоров")
                image?.isTemplate = true
                button.image = image
            } else if let customIcon = isDimmed ? menuBarIconDimmed : menuBarIconActive {
                button.image = customIcon
            } else {
                let image = NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: "Будь здоров")
                image?.isTemplate = true
                button.image = image
            }
            button.toolTip = "Будь здоров (\(statusText))"
        }

        statusMenuItem.title = statusText

        if let conf = lastConfidence {
            countMenuItem.title = "Чихов поймано: \(sneezeCount) (последний \(Int(conf * 100))%)"
        } else {
            countMenuItem.title = "Чихов поймано: \(sneezeCount)"
        }

        toggleMenuItem.title = isPaused ? "Продолжить" : "Пауза"
        toggleMenuItem.isEnabled = !micPermissionDenied

        for (level, item) in sensitivityMenuItems {
            item.state = (level == sensitivity) ? .on : .off
        }

        for (level, item) in volumeMenuItems {
            item.state = (level == volume) ? .on : .off
        }

        let hasCustomAudio = defaults.string(forKey: customAudioKey) != nil
        resetAudioMenuItem.isHidden = !hasCustomAudio
        launchAtLoginMenuItem.state = LaunchAtLoginManager.isEnabled ? .on : .off
        micSettingsMenuItem.isHidden = !micPermissionDenied
    }

    // MARK: - System Notifications

    private func observeSystemNotifications() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioConfigChange),
            name: .AVAudioEngineConfigurationChange,
            object: nil
        )

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWake),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleAudioConfigChange() {
        scheduleEngineRestart()
    }

    @objc private func handleWake() {
        scheduleEngineRestart()
    }

    private func scheduleEngineRestart() {
        guard !isPaused && !micPermissionDenied else { return }
        restartWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, !self.isPaused, !self.micPermissionDenied else { return }
                self.stopListening()
                self.startListening()
            }
        }
        restartWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    // MARK: - Microphone & SoundAnalysis

    private func requestMicrophoneAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            micPermissionDenied = false
            startListening()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .audio) { [weak self] granted in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.micPermissionDenied = !granted
                    if granted {
                        self.startListening()
                    } else {
                        self.updateUI()
                    }
                }
            }
        case .denied, .restricted:
            micPermissionDenied = true
            updateUI()
        @unknown default:
            micPermissionDenied = true
            updateUI()
        }
    }

    private func startListening() {
        guard !isPaused else { return }
        stopListening()

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)

        guard format.sampleRate > 0, format.channelCount > 0 else {
            NSLog("BudZdorov: Invalid microphone input format.")
            updateUI()
            return
        }

        let analyzer = SNAudioStreamAnalyzer(format: format)
        let sneezeObserver = SneezeObserver(threshold: sensitivity.rawValue) { [weak self] confidence in
            Task { @MainActor [weak self] in
                self?.handleSneezeDetected(confidence: confidence)
            }
        }

        do {
            let request = try SNClassifySoundRequest(classifierIdentifier: .version1)
            request.windowDuration = CMTimeMakeWithSeconds(1.5, preferredTimescale: 48000)
            request.overlapFactor = 0.75
            try analyzer.add(request, withObserver: sneezeObserver)
        } catch {
            NSLog("BudZdorov: Failed to create SoundAnalysis request: \(error.localizedDescription)")
            updateUI()
            return
        }

        let queue = analysisQueue
        inputNode.installTap(onBus: 0, bufferSize: 8192, format: format) { buffer, time in
            queue.async {
                analyzer.analyze(buffer, atAudioFramePosition: time.sampleTime)
            }
        }

        do {
            try engine.start()
            self.audioEngine = engine
            self.streamAnalyzer = analyzer
            self.observer = sneezeObserver
        } catch {
            NSLog("BudZdorov: Failed to start AVAudioEngine: \(error.localizedDescription)")
            inputNode.removeTap(onBus: 0)
        }

        updateUI()
    }

    private func stopListening() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        streamAnalyzer = nil
        observer = nil
    }

    // MARK: - Sneeze Handling & Playback

    private func handleSneezeDetected(confidence: Double) {
        guard !isPaused, !isPlaying, Date() >= cooldownUntil else { return }

        sneezeCount += 1
        lastConfidence = confidence
        playBlessYouAudio()
    }

    private func playBlessYouAudio() {
        guard let url = currentAudioURL else {
            NSLog("BudZdorov: Audio file not found.")
            return
        }

        do {
            let player = try AVAudioPlayer(contentsOf: url)
            player.delegate = self
            player.volume = volume.rawValue
            player.prepareToPlay()
            if player.play() {
                audioPlayer = player
                isPlaying = true
                updateUI()
            }
        } catch {
            NSLog("BudZdorov: Failed to play audio: \(error.localizedDescription)")
        }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isPlaying = false
            self.cooldownUntil = Date().addingTimeInterval(self.postPlaybackCooldown)
            self.updateUI()
        }
    }

    // MARK: - Actions

    @objc private func toggleListening() {
        isPaused.toggle()
        if isPaused {
            stopListening()
        } else {
            startListening()
        }
        updateUI()
    }

    @objc private func testSound() {
        audioPlayer?.stop()
        isPlaying = false
        playBlessYouAudio()
    }

    @objc private func selectVolume(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Float,
              let level = VolumeLevel(rawValue: raw) else { return }
        volume = level
        defaults.set(level.rawValue, forKey: volumeKey)
        audioPlayer?.volume = level.rawValue
        updateUI()
    }

    @objc private func selectSensitivity(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? Double,
              let level = Sensitivity(rawValue: raw) else { return }
        sensitivity = level
        defaults.set(level.rawValue, forKey: sensitivityKey)
        observer?.threshold = level.rawValue
        updateUI()
    }

    @objc private func chooseAudioFile() {
        let panel = NSOpenPanel()
        panel.title = "Выберите аудиофайл"
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            defaults.set(url.path, forKey: customAudioKey)
            updateUI()
        }
    }

    @objc private func resetAudioFile() {
        defaults.removeObject(forKey: customAudioKey)
        updateUI()
    }

    @objc private func toggleLaunchAtLogin() {
        LaunchAtLoginManager.setEnabled(!LaunchAtLoginManager.isEnabled)
        updateUI()
    }

    @objc private func openMicrophoneSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func quitApp() {
        stopListening()
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

MainActor.assumeIsolated {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
