import Combine
import Foundation
import AVFoundation

enum PlaybackTag {
    case arrival
    case departure
    case preview
}

/// 播报播放器：音频文件用 AVAudioPlayer，文字用 AVSpeechSynthesizer 中文朗读。
/// 同一时间只播一段，不会重叠；再点同一按钮由界面层调用 stop()。
final class AudioEngine: NSObject, ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var playingTag: PlaybackTag?
    @Published private(set) var playingTitle = ""
    @Published private(set) var progress: Double = 0   // 文件播放进度 0–1，朗读时为 0
    @Published private(set) var routeName = "iPhone 扬声器"
    @Published private(set) var routeIsBluetooth = false
    @Published var lastError: String?

    private var player: AVAudioPlayer?
    private let synthesizer = AVSpeechSynthesizer()
    private var progressTimer: Timer?

    override init() {
        super.init()
        synthesizer.delegate = self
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

    /// 播放一段播报。文件播不出来时自动改用 spokenText 朗读兜底，保证有声音。
    func play(title: String, tag: PlaybackTag, audio: AnnouncementAudio,
              spokenText: String, fileURL: URL?, speechRate: Double) {
        stop()
        configureSession()
        playingTitle = title
        playingTag = tag
        progress = 0

        if audio.kind == .file, let fileURL,
           FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                let newPlayer = try AVAudioPlayer(contentsOf: fileURL)
                newPlayer.delegate = self
                newPlayer.volume = 1.0
                newPlayer.prepareToPlay()
                player = newPlayer
                isPlaying = true
                newPlayer.play()
                startProgressTimer()
                return
            } catch {
                // 落到下面的朗读兜底
            }
        }
        speak(text: spokenText, speechRate: speechRate)
    }

    private func speak(text: String, speechRate: Double) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            finishPlayback()
            return
        }
        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        utterance.rate = Float(min(max(speechRate, 0.3), 0.7))
        utterance.pitchMultiplier = 1.0
        utterance.volume = 1.0
        isPlaying = true
        synthesizer.speak(utterance)
    }

    func stop() {
        progressTimer?.invalidate()
        progressTimer = nil
        player?.stop()
        player = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        finishPlayback()
    }

    private func finishPlayback() {
        isPlaying = false
        playingTag = nil
        playingTitle = ""
        progress = 0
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
            self.finishPlayback()
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.player === player else { return }
            self.lastError = "这段音频文件播放失败，请换一个文件或改用文字朗读。"
            self.stop()
        }
    }
}

extension AudioEngine: AVSpeechSynthesizerDelegate {
    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.synthesizer.isSpeaking else { return }
            self.finishPlayback()
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.synthesizer.isSpeaking, self.player == nil else { return }
            self.finishPlayback()
        }
    }
}
