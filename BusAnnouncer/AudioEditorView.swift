import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

/// 编辑一处播报音频：支持上传音频文件，也可导入视频自动提取声音，
/// 可试听、替换、删除。audio 为 nil 表示还没上传，播报时驾驶页会明确提示。
struct AudioEditorView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @Environment(\.dismiss) private var dismiss

    let title: String
    @Binding var audio: AnnouncementAudio?

    @State private var draftAudio: AnnouncementAudio?
    @State private var showingImporter = false
    @State private var alertMessage: String?
    /// 正在导入（视频提取声音要等一会儿），期间锁住按钮防重复操作
    @State private var isImporting = false
    @State private var importingIsVideo = false
    @State private var importProgress: Double = 0

    /// 导入选择器允许的类型：音频 + 视频（含 mkv 等系统不一定认的扩展名）
    private static var importableTypes: [UTType] {
        var types: [UTType] = [.audio, .movie, .video]
        for ext in Store.videoExtensions.sorted() {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        return types
    }

    init(title: String, audio: Binding<AnnouncementAudio?>) {
        self.title = title
        _audio = audio
        _draftAudio = State(initialValue: audio.wrappedValue)
    }

    var body: some View {
        Form {
            importSection
            previewSection
            if audio?.isSet == true || draftAudio?.isSet == true {
                deleteSection
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // 提取声音中途返回会让结果无处安放，提取完自动解锁
        .navigationBarBackButtonHidden(isImporting)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .bold()
                    .disabled(isImporting)
            }
        }
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: Self.importableTypes,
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
        .onDisappear {
            if engine.playingTag == .preview {
                engine.stop()
            }
        }
    }

    private var importSection: some View {
        Section {
            if let draftAudio, draftAudio.isSet {
                LabeledContent("已上传", value: draftAudio.displayName)
                if !store.audioFileExists(draftAudio) {
                    Text("这个音频文件不在手机里了（可能是导入配置后还没重新上传），请重新上传。")
                        .font(.subheadline)
                        .foregroundStyle(.orange)
                }
            } else {
                Text("还没上传音频。没上传的话，播报到这里时会提示，不会出声。")
                    .foregroundStyle(.orange)
            }
            Button {
                showingImporter = true
            } label: {
                Label(draftAudio?.isSet == true ? "重新上传音频或视频文件" : "上传音频或视频文件",
                      systemImage: "folder")
                    .font(.headline)
            }
            .disabled(isImporting)
            if isImporting {
                importingProgressRow
            }
        } header: {
            Text("播报音频")
        } footer: {
            Text("可导入音频或视频，视频将自动提取声音。音频支持 mp3、m4a、wav、aac 等常见格式，视频支持 mp4、mov 等，选好后会存一份到 App 里。上传后记得点右上角「保存」。")
        }
    }

    @ViewBuilder
    private var importingProgressRow: some View {
        if importingIsVideo {
            ProgressView(value: importProgress) {
                Text("正在提取视频声音，请稍等… \(Int(importProgress * 100))%")
                    .font(.subheadline)
            }
        } else {
            HStack(spacing: 10) {
                ProgressView()
                Text("正在导入，请稍等…")
                    .font(.subheadline)
            }
        }
    }

    private var previewSection: some View {
        Section {
            Button {
                preview()
            } label: {
                Label(isPreviewPlaying ? "停止试听" : "试听",
                      systemImage: isPreviewPlaying ? "stop.circle.fill" : "play.circle.fill")
                    .font(.headline)
            }
            .disabled(draftAudio?.isSet != true || isImporting)
        }
    }

    private var deleteSection: some View {
        Section {
            Button(role: .destructive) {
                if isPreviewPlaying {
                    engine.stop()
                }
                // 和上传一样先改草稿，点「保存」才生效，
                // 避免在站点页没保存就以为删掉了
                draftAudio = nil
            } label: {
                Label("删除这段音频（保存后生效）", systemImage: "trash")
            }
            .disabled(isImporting)
        }
    }

    private var isPreviewPlaying: Bool {
        engine.isPlaying && engine.playingTag == .preview
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        let url: URL
        do {
            guard let first = try result.get().first else { return }
            url = first
        } catch {
            alertMessage = "上传失败：\(error.localizedDescription)"
            return
        }
        // 视频提取声音是异步的，先锁住界面显示进度，好了再解锁
        isImporting = true
        importingIsVideo = store.isVideoFile(url)
        importProgress = 0
        let progressBinding = $importProgress
        Task { @MainActor in
            defer { isImporting = false }
            do {
                let imported = try await store.importAudioOrVideoFile(
                    from: url,
                    progress: { value in
                        DispatchQueue.main.async {
                            progressBinding.wrappedValue = value
                        }
                    })
                // 上传时就验证能播，格式不支持当场告诉司机，
                // 不要等行车播报时才发现没声音
                let fileURL = store.fileURL(for: imported)
                guard let player = try? AVAudioPlayer(contentsOf: fileURL),
                      player.duration > 0 else {
                    try? FileManager.default.removeItem(at: fileURL)
                    alertMessage = importingIsVideo
                        ? "这个视频提取出的声音播不出来，请换一个视频再试。"
                        : "这个音频文件播不出来，可能是格式不支持（比如 ogg）。请换成 mp3、m4a、wav 或 aac 再上传。"
                    return
                }
                draftAudio = imported
            } catch {
                alertMessage = "上传失败：\(error.localizedDescription)"
            }
        }
    }

    private func preview() {
        if isPreviewPlaying {
            engine.stop()
            return
        }
        guard let draftAudio, draftAudio.isSet else { return }
        let played = engine.play(title: "\(title)试听", tag: .preview,
                                 fileURL: store.fileURL(for: draftAudio))
        if !played {
            alertMessage = engine.lastError ?? "这段音频试听失败，请重新上传。"
        }
    }

    private func save() {
        // 草稿为空 = 删除这段音频，保存后生效
        guard let draftAudio, draftAudio.isSet else {
            audio = nil
            dismiss()
            return
        }
        guard store.audioFileExists(draftAudio) else {
            alertMessage = "音频文件不在手机里，请重新上传后再保存。"
            return
        }
        audio = draftAudio
        dismiss()
    }
}
