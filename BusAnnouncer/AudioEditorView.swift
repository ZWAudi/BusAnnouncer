import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// 编辑一处播报音频：文字朗读 / 导入音频文件 / App 内录音，三选一，可试听。
/// audio 为 nil 表示“没设置”（站点用全局默认，全局则由设置页恢复内置文案）。
struct AudioEditorView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @Environment(\.dismiss) private var dismiss

    let title: String
    @Binding var audio: AnnouncementAudio?
    let defaultTemplate: String
    let previewStationName: String
    let previewNextName: String
    let clearTitle: String

    private enum Mode: String, CaseIterable {
        case tts = "文字朗读"
        case file = "导入文件"
        case record = "录音"
    }

    @State private var mode: Mode
    @State private var draftText: String
    @State private var draftFileAudio: AnnouncementAudio?
    @State private var showingImporter = false
    @State private var alertMessage: String?

    // 录音状态
    @State private var recorder: AVAudioRecorder?
    @State private var isRecording = false
    @State private var recordingSeconds: Double = 0

    init(title: String,
         audio: Binding<AnnouncementAudio?>,
         defaultTemplate: String,
         previewStationName: String,
         previewNextName: String,
         clearTitle: String) {
        self.title = title
        _audio = audio
        self.defaultTemplate = defaultTemplate
        self.previewStationName = previewStationName
        self.previewNextName = previewNextName
        self.clearTitle = clearTitle

        let current = audio.wrappedValue
        if let current, current.kind == .file {
            _mode = State(initialValue: .file)
            _draftText = State(initialValue: defaultTemplate)
            _draftFileAudio = State(initialValue: current)
        } else {
            _mode = State(initialValue: .tts)
            _draftText = State(initialValue: current?.text.isEmpty == false ? current!.text : defaultTemplate)
            _draftFileAudio = State(initialValue: nil)
        }
    }

    var body: some View {
        Form {
            Section {
                Picker("播报方式", selection: $mode) {
                    ForEach(Mode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
            }

            switch mode {
            case .tts: ttsSection
            case .file: fileSection
            case .record: recordSection
            }

            Section {
                Button {
                    preview()
                } label: {
                    Label(engine.isPlaying && engine.playingTag == .preview ? "停止试听" : "试听",
                          systemImage: engine.isPlaying && engine.playingTag == .preview
                              ? "stop.circle.fill" : "play.circle.fill")
                        .font(.headline)
                }
                .disabled(mode != .tts && draftFileAudio == nil)
            }

            Section {
                Button(role: .destructive) {
                    stopRecordingIfNeeded()
                    audio = nil
                    dismiss()
                } label: {
                    Label(clearTitle, systemImage: "arrow.uturn.backward")
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .bold()
            }
        }
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [.audio],
                      allowsMultipleSelection: false) { result in
            handleImport(result)
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
        .onReceive(Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if isRecording, let recorder {
                recordingSeconds = recorder.currentTime
            }
        }
        .onDisappear {
            stopRecordingIfNeeded()
            if engine.playingTag == .preview {
                engine.stop()
            }
        }
    }

    // MARK: 文字朗读

    private var ttsSection: some View {
        Section {
            TextEditor(text: $draftText)
                .frame(minHeight: 90)
                .font(.body)
            HStack(spacing: 10) {
                Button("插入{站名}") { draftText += "{站名}" }
                    .buttonStyle(.bordered)
                Button("插入{下一站}") { draftText += "{下一站}" }
                    .buttonStyle(.bordered)
                Button("恢复默认文案") { draftText = defaultTemplate }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline)
        } header: {
            Text("朗读文案")
        } footer: {
            Text("{站名} 会自动换成当前站名，{下一站} 换成下一站名。语速在「设置」里调。")
        }
    }

    // MARK: 导入文件

    private var fileSection: some View {
        Section {
            if let draftFileAudio {
                LabeledContent("当前音频", value: draftFileAudio.summary)
                if !store.audioFileExists(draftFileAudio) {
                    Text("这个音频文件不在手机里了（可能是导入配置后还没重新导入），请重新选择文件。")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("还没有选择音频文件。")
                    .foregroundStyle(.secondary)
            }
            Button {
                showingImporter = true
            } label: {
                Label(draftFileAudio == nil ? "选择音频文件" : "重新选择音频文件",
                      systemImage: "folder")
            }
        } header: {
            Text("音频文件")
        } footer: {
            Text("支持 mp3、m4a、wav、aac 等常见格式，选好后会复制一份存到 App 里。")
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            draftFileAudio = try store.importAudioFile(from: url)
        } catch {
            alertMessage = "导入音频失败：\(error.localizedDescription)"
        }
    }

    // MARK: 录音

    private var recordSection: some View {
        Section {
            if isRecording {
                HStack {
                    Image(systemName: "record.circle.fill")
                        .foregroundStyle(.red)
                    Text(String(format: "录音中 %.0f 秒", recordingSeconds))
                        .font(.headline)
                }
                Button(role: .destructive) {
                    stopRecordingIfNeeded()
                } label: {
                    Label("停止录音", systemImage: "stop.circle.fill")
                        .font(.headline)
                }
            } else {
                if let draftFileAudio, draftFileAudio.displayName == "我的录音" {
                    LabeledContent("当前录音", value: "已录好，可点下面试听")
                }
                Button {
                    startRecording()
                } label: {
                    Label(draftFileAudio == nil ? "开始录音" : "重新录音",
                          systemImage: "mic.circle.fill")
                        .font(.headline)
                }
            }
        } header: {
            Text("App 内录音")
        } footer: {
            Text("第一次录音会请求麦克风权限。录完点试听，不满意可以重录，最后记得点右上角保存。")
        }
    }

    private func startRecording() {
        engine.stop()
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                guard granted else {
                    alertMessage = "麦克风权限没开，请到 iPhone「设置 → 公交播报 → 麦克风」里打开。"
                    return
                }
                beginRecording()
            }
        }
    }

    private func beginRecording() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default,
                                    options: [.defaultToSpeaker, .allowBluetoothA2DP])
            try session.setActive(true)
            let (url, audioSetting) = store.newRecordingURL()
            let settings: [String: Any] = [
                AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
                AVSampleRateKey: 44100,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue
            ]
            let newRecorder = try AVAudioRecorder(url: url, settings: settings)
            newRecorder.prepareToRecord()
            guard newRecorder.record() else {
                alertMessage = "录音没能开始，请重试。"
                engine.configureSession()
                return
            }
            recorder = newRecorder
            draftFileAudio = audioSetting
            recordingSeconds = 0
            isRecording = true
        } catch {
            alertMessage = "录音失败：\(error.localizedDescription)"
            engine.configureSession()
        }
    }

    private func stopRecordingIfNeeded() {
        guard isRecording else { return }
        recorder?.stop()
        recorder = nil
        isRecording = false
        engine.configureSession()
    }

    // MARK: 试听 / 保存

    private func currentDraftAudio() -> AnnouncementAudio? {
        switch mode {
        case .tts:
            let text = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
            return .tts(text.isEmpty ? defaultTemplate : text)
        case .file, .record:
            return draftFileAudio
        }
    }

    private func preview() {
        if engine.isPlaying && engine.playingTag == .preview {
            engine.stop()
            return
        }
        stopRecordingIfNeeded()
        guard let draft = currentDraftAudio() else { return }
        let template = draft.kind == .tts && !draft.text.isEmpty ? draft.text : defaultTemplate
        let spoken = template
            .replacingOccurrences(of: "{站名}", with: previewStationName)
            .replacingOccurrences(of: "{当前站}", with: previewStationName)
            .replacingOccurrences(of: "{下一站}", with: previewNextName)
        let fileURL = draft.kind == .file ? draft.fileName.map { store.audioFileURL(fileName: $0) } : nil
        engine.play(title: "\(title)试听", tag: .preview, audio: draft,
                    spokenText: spoken, fileURL: fileURL,
                    speechRate: store.settings.speechRate)
    }

    private func save() {
        stopRecordingIfNeeded()
        guard let draft = currentDraftAudio() else {
            alertMessage = mode == .record ? "还没录音，请先录一段再保存。" : "还没选择音频文件，请先选择再保存。"
            return
        }
        if draft.kind == .file && !store.audioFileExists(draft) {
            alertMessage = "音频文件不在手机里，请重新选择或重新录音后再保存。"
            return
        }
        audio = draft
        dismiss()
    }
}
