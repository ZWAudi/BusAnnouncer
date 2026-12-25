import Combine
import Foundation
import AVFoundation

enum PlaybackTag {
    case departure   // 出发
    case approaching // 即将到达
    case arrival     // 到达（终点停车也用它）
    case preview
}

/// 播报播放器：只播用户上传的音频文件。
/// 同一时间只播一段，不会重叠；自动到站播报撞上正在播放的手动播报时，
/// 排队等当前播完再播，不打断、也不丢弃。
final class AudioEngine: NSObject, ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var playingTag: PlaybackTag?
    @Published private(set) var playingTitle = ""
    @Published private(set) var progress: Double = 0   // 播放进度 0–1
    @Published private(set) var routeName = "iPhone 扬声器"
    @Published private(set) var routeIsBluetooth = false
    /// 播放失败提示，驾驶页状态区小字显示，不弹窗打扰司机。
    @Published private(set) var lastError: String?
    /// 音频会话降级/失败提示，同样只在状态区小字显示，绝不弹窗。
    @Published private(set) var sessionNotice: String?
    /// 手机音量太低时的提醒，驾驶页状态区显示。
    @Published private(set) var volumeWarning: String?
    /// 一段音频自然播完且没有排队待播时回调（终点自动切换判定用）。
    var onPlaybackFinished: (() -> Void)?

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?
    /// 排队等播的自动播报（最多 3 段，先到先播）。以前只留一段，
    /// 即将到达排队时到达又触发会把即将到达顶掉、漏播。
    private var pendingQueue: [(title: String, tag: PlaybackTag, fileURL: URL)] = []
    /// 会话是否已成功配置并激活；成功后重复调用 configureSession 直接返回，
    /// 避免每次进驾驶页/每次播放都重复 setCategory/setActive。
    private var sessionConfigured = false
    /// 来电等中断开始时是否正在播放，中断结束据此恢复。
    private var wasPlayingBeforeInterruption = false
    private var interruptedPlayer: AVAudioPlayer?

    override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        center.addObserver(
            self,
            selector: #selector(handleMediaServicesReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
        configureSession()
        updateRoute()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 音频会话 / 输出设备

    /// 配置并激活播放会话，带兜底链，任一档成功就不报错。
    ///
    /// 注意选项合法性：`.allowBluetoothA2DP` / `.allowAirPlay` 只能显式用在
    /// `.playAndRecord` 类别上；`.playback` 类别本来就自动路由到蓝牙 A2DP
    /// 和 AirPlay 设备。1.1 把这两个选项加在 `.playback` 上，真机（iOS 26）
    /// 直接以 OSStatus -50（paramErr）拒绝整个 setCategory，会话从未激活，
    /// 还在每次进驾驶页时重复失败弹窗。1.2 不再传这两个选项。
    ///
    /// 兜底链（从好到基础）：
    /// 1. `.playback` + `.spokenAudio` + `.duckOthers`（播报压低其他声音；
    ///    duckOthers 对 playback 合法）
    /// 2. `.playback` + `.default` + `.duckOthers`
    /// 3. `.playback` + `.default`，无选项（最基础的媒体播放，蓝牙自动路由）
    /// 4. `.ambient` + `.default`，无选项（最后兜底，至少能出声）
    /// 全部失败也只在状态区小字提示，不弹窗；播放时仍会尝试用默认会话出声。
    ///
    /// 幂等：配置成功后重复调用直接返回；中断结束、媒体服务重置时才强制重配。
    func configureSession(force: Bool = false) {
        if sessionConfigured, !force {
            updateRoute()
            return
        }
        let session = AVAudioSession.sharedInstance()
        let attempts: [(category: AVAudioSession.Category,
                        mode: AVAudioSession.Mode,
                        options: AVAudioSession.CategoryOptions)] = [
            (.playback, .spokenAudio, [.duckOthers]),
            (.playback, .default, [.duckOthers]),
            (.playback, .default, []),
            (.ambient, .default, []),
        ]
        for (index, attempt) in attempts.enumerated() {
            do {
                try session.setCategory(attempt.category, mode: attempt.mode,
                                        options: attempt.options)
                try session.setActive(true)
                sessionConfigured = true
                // 用了降级档才小字提示，首选档成功不打扰
                setSessionNotice(index == 0
                    ? nil
                    : "音频输出已用基础模式，蓝牙音箱照常可用。")
                updateRoute()
                return
            } catch {
                continue
            }
        }
        sessionConfigured = false
        setSessionNotice("音频输出初始化失败，播报可能没声音。请检查蓝牙连接，必要时重开 App。")
        updateRoute()
    }

    private func setSessionNotice(_ notice: String?) {
        if sessionNotice != notice {
            sessionNotice = notice
        }
    }

    /// 播放错误去重：同一条提示不重复刷状态区。
    private func reportError(_ message: String) {
        if lastError != message {
            lastError = message
        }
    }

    func updateRoute() {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs
        let wasBluetooth = routeIsBluetooth
        guard let output = outputs.first else {
            routeName = "iPhone 扬声器"
            routeIsBluetooth = false
            updateVolumeWarning(session.outputVolume)
            return
        }
        routeName = output.portName
        routeIsBluetooth = output.portType == .bluetoothA2DP
            || output.portType == .bluetoothLE
            || output.portType == .bluetoothHFP
        if wasBluetooth, !routeIsBluetooth, isPlaying {
            reportError("蓝牙输出已断开，播报改从\(routeName)出声，请检查车载音箱连接。")
        }
        updateVolumeWarning(session.outputVolume)
    }

    private func updateVolumeWarning(_ volume: Float) {
        let warning = volume < 0.15
            ? "手机音量很低，播报可能听不清，请调高音量。" : nil
        if volumeWarning != warning {
            volumeWarning = warning
        }
    }

    @objc private func handleRouteChange() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateRoute()
            // 之前配置失败时，路由变化（比如蓝牙音箱刚连上）再试一次
            if !self.sessionConfigured {
                self.configureSession()
            }
        }
    }

    /// 来电、闹钟等中断：开始时记下是否在播，结束且系统建议恢复时
    /// 重新激活会话并续播被打断的播报。
    @objc private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType) else {
            return
        }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            switch type {
            case .began:
                self.wasPlayingBeforeInterruption = self.isPlaying
                self.interruptedPlayer = self.player
                self.sessionConfigured = false
            case .ended:
                let rawOptions = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
                let options = AVAudioSession.InterruptionOptions(rawValue: rawOptions)
                self.configureSession(force: true)
                if options.contains(.shouldResume),
                   self.wasPlayingBeforeInterruption,
                   let player = self.player, player === self.interruptedPlayer, !player.isPlaying {
                    player.play()
                    self.startProgressTimer()
                } else if self.wasPlayingBeforeInterruption,
                          let player = self.player, player === self.interruptedPlayer, !player.isPlaying {
                    // 中断后系统不建议恢复（比如司机接了电话又挂断改听别的）：
                    // 被打断的播报按播完处理，排队的接着播，状态不卡死，
                    // 终点自动切换的判定也不会一直等一段不会再播的音频。
                    self.player = nil
                    self.playPendingIfAny()
                    if !self.isPlaying {
                        self.onPlaybackFinished?()
                    }
                }
                self.wasPlayingBeforeInterruption = false
                self.interruptedPlayer = nil
            @unknown default:
                break
            }
        }
    }

    /// 媒体服务被系统重置：旧 player 已失效，清掉并重新配置会话，
    /// 下一段播报照常能播，不弹窗。
    @objc private func handleMediaServicesReset() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingQueue.removeAll()
            self.stopCurrentPlayer()
            self.finishPlayback()
            self.onPlaybackFinished?()
            self.sessionConfigured = false
            self.configureSession(force: true)
        }
    }

    // MARK: 播放 / 停止

    /// 立即播放一段上传的音频（手动点按钮、试听用），会停掉正在播的和排队的。
    /// 文件不存在或播不出来时返回 false，提示只进状态区小字，不弹窗。
    @discardableResult
    func play(title: String, tag: PlaybackTag, fileURL: URL) -> Bool {
        pendingQueue.removeAll()
        return startPlayback(title: title, tag: tag, fileURL: fileURL)
    }

    /// 自动到站播报用：正在播别的就排队，等当前播完自动接着播。
    func playOrQueue(title: String, tag: PlaybackTag, fileURL: URL) {
        if isPlaying {
            // 同一段不重复排队；队列满了丢最旧的，保最新播报
            guard !pendingQueue.contains(where: { $0.title == title && $0.tag == tag }) else {
                return
            }
            pendingQueue.append((title: title, tag: tag, fileURL: fileURL))
            if pendingQueue.count > 3 {
                pendingQueue.removeFirst(pendingQueue.count - 3)
            }
            return
        }
        startPlayback(title: title, tag: tag, fileURL: fileURL)
    }

    @discardableResult
    private func startPlayback(title: String, tag: PlaybackTag, fileURL: URL,
                               notifyFinishedOnFailure: Bool = false) -> Bool {
        stopCurrentPlayer()
        configureSession()
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            reportError("「\(title)」的音频文件不在手机里了，请到「站点」里重新上传。")
            finishPlayback()
            if notifyFinishedOnFailure { onPlaybackFinished?() }
            return false
        }
        do {
            let newPlayer = try AVAudioPlayer(contentsOf: fileURL)
            newPlayer.delegate = self
            newPlayer.volume = 1.0
            newPlayer.prepareToPlay()
            player = newPlayer
            playingTitle = title
            playingTag = tag
            progress = 0
            guard newPlayer.play() else {
                // play() 返回 false 说明没能真正开始播（会话/路由异常），
                // 不能假装播放中，否则状态机以为播过了
                player = nil
                reportError("「\(title)」没能开始播放，请检查蓝牙连接后再试。")
                finishPlayback()
                if notifyFinishedOnFailure { onPlaybackFinished?() }
                return false
            }
            isPlaying = true
            lastError = nil
            startProgressTimer()
            return true
        } catch {
            player = nil
            reportError("「\(title)」播放失败，文件可能损坏或格式不支持，请换一个文件重新上传。")
            finishPlayback()
            if notifyFinishedOnFailure { onPlaybackFinished?() }
            return false
        }
    }

    /// 全部停止，包括排队待播的自动播报（司机手动干预优先）。
    func stop() {
        pendingQueue.removeAll()
        stopCurrentPlayer()
        finishPlayback()
    }

    private func stopCurrentPlayer() {
        progressTimer?.invalidate()
        progressTimer = nil
        player?.stop()
        player = nil
    }

    private func finishPlayback() {
        isPlaying = false
        playingTag = nil
        playingTitle = ""
        progress = 0
    }

    /// 当前一段自然播完后，若有排队的自动播报，接着播它。
    private func playPendingIfAny() {
        guard !pendingQueue.isEmpty else {
            finishPlayback()
            return
        }
        let next = pendingQueue.removeFirst()
        startPlayback(title: next.title, tag: next.tag, fileURL: next.fileURL,
                      notifyFinishedOnFailure: true)
    }

    private func startProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            guard let self, let player = self.player, player.duration > 0 else { return }
            self.progress = min(max(player.currentTime / player.duration, 0), 1)
        }
    }
}

// MARK: - 播放结束回调

extension AudioEngine: AVAudioPlayerDelegate {
    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player === player else { return }
            self.progressTimer?.invalidate()
            self.progressTimer = nil
            self.player = nil
            self.playPendingIfAny()
            if !self.isPlaying {
                self.onPlaybackFinished?()
            }
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player === player else { return }
            self.reportError("「\(self.playingTitle)」播放失败，文件可能损坏或格式不支持，请换一个文件重新上传。")
            self.progressTimer?.invalidate()
            self.progressTimer = nil
            self.player = nil
            let hadPending = !self.pendingQueue.isEmpty
            self.playPendingIfAny()
            if !hadPending, !self.isPlaying {
                self.onPlaybackFinished?()
            }
        }
    }
}
