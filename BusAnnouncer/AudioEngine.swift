import Combine
import Foundation
import AVFoundation

enum PlaybackTag {
    case arrival
    case departure
    case preview
}

/// 播报播放器：只播用户上传的音频文件（没有文字朗读）。
/// 同一时间只播一段，不会重叠；自动到站播报撞上正在播放的手动播报时，
/// 排队等当前播完再播，不打断、也不丢弃。
final class AudioEngine: NSObject, ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var playingTag: PlaybackTag?
    @Published private(set) var playingTitle = ""
    @Published private(set) var progress: Double = 0   // 播放进度 0–1
    @Published private(set) var routeName = "iPhone 扬声器"
    @Published private(set) var routeIsBluetooth = false
    @Published var lastError: String?
    /// 一段音频自然播完且没有排队待播时回调（终点自动切换判定用）。
    var onPlaybackFinished: (() -> Void)?

    private var player: AVAudioPlayer?
    private var progressTimer: Timer?
    /// 排队等播的一段（自动到站播报专用，只留最新一段）。
    private var pending: (title: String, tag: PlaybackTag, fileURL: URL)?

    override init() {
        super.init()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        configureSession()
        updateRoute()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: 音频会话 / 输出设备

    /// 播放类别：走蓝牙音箱（A2DP）和 AirPlay，锁屏/后台也能继续播（Info.plist 已声明 audio 后台模式）。
    func configureSession() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio,
                                    options: [.allowBluetoothA2DP, .allowAirPlay])
            try session.setActive(true)
        } catch {
            lastError = "音频输出初始化失败：\(error.localizedDescription)"
        }
        updateRoute()
    }

    func updateRoute() {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let output = outputs.first else {
            routeName = "iPhone 扬声器"
            routeIsBluetooth = false
            return
        }
        routeName = output.portName
        routeIsBluetooth = output.portType == .bluetoothA2DP
            || output.portType == .bluetoothLE
            || output.portType == .bluetoothHFP
    }

    @objc private func handleRouteChange() {
        DispatchQueue.main.async { [weak self] in
            self?.updateRoute()
        }
    }

    // MARK: 播放 / 停止

    /// 立即播放一段上传的音频（手动点按钮、试听用），会停掉正在播的和排队的。
    /// 文件不存在或播不出来时返回 false 并给出提示，绝不合成语音兜底。
    @discardableResult
    func play(title: String, tag: PlaybackTag, fileURL: URL) -> Bool {
        pending = nil
        return startPlayback(title: title, tag: tag, fileURL: fileURL)
    }

    /// 自动到站播报用：正在播别的就排队，等当前播完自动接着播。
    func playOrQueue(title: String, tag: PlaybackTag, fileURL: URL) {
        if isPlaying {
            pending = (title: title, tag: tag, fileURL: fileURL)
            return
        }
        startPlayback(title: title, tag: tag, fileURL: fileURL)
    }

    @discardableResult
    private func startPlayback(title: String, tag: PlaybackTag, fileURL: URL) -> Bool {
        stopCurrentPlayer()
        configureSession()
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            lastError = "这段音频文件不在手机里了，请到「站点」里重新上传。"
            finishPlayback()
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
            isPlaying = true
            newPlayer.play()
            startProgressTimer()
            return true
        } catch {
            lastError = "这段音频文件播放失败，请换一个文件重新上传。"
            finishPlayback()
            return false
        }
    }

    /// 全部停止，包括排队待播的自动播报（司机手动干预优先）。
    func stop() {
        pending = nil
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
        guard let next = pending else {
            finishPlayback()
            return
        }
        pending = nil
        startPlayback(title: next.title, tag: next.tag, fileURL: next.fileURL)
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
            self.lastError = "这段音频文件播放失败，请换一个文件重新上传。"
            self.stopCurrentPlayer()
            self.playPendingIfAny()
        }
    }
}
