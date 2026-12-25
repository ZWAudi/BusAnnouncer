import SwiftUI
import PhotosUI
import AVFoundation
import UniformTypeIdentifiers

/// 编辑一处播报音频：支持上传音频文件或视频（自动提取声音），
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
    /// 正在导入，期间锁住按钮防重复操作
    @State private var isImporting = false
    /// 本次导入的是不是视频（决定进度文案和失败提示）
    @State private var importingIsVideo = false
    /// 相册选中的视频
    @State private var photoItem: PhotosPickerItem?

    /// 导入选择器允许的类型：具体音视频类型 + .item 兜底。
    /// 只写 .audio/.movie/.video 时，有些视频（尤其从微信等 App 存进「文件」的）
    /// 类型标识对不上，会在文件列表里被置灰、点了没反应。
    /// 加 .item 让所有文件都能选，选错类型由代码校验并明确提示。
    private static var importableTypes: [UTType] {
        var types: [UTType] = [.audio, .movie, .video,
                               .mpeg4Movie, .quickTimeMovie, .avi, .mpeg4Audio]
        let exts = Store.videoExtensions.union(Store.audioExtensions).sorted()
        for ext in exts {
            if let type = UTType(filenameExtension: ext), !types.contains(type) {
                types.append(type)
            }
        }
        types.append(.item)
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
        // 导入中途返回会让结果无处安放，导入完自动解锁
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
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            handlePhotoImport(item)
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
                Label(draftAudio?.isSet == true ? "重新从文件选择音频/视频" : "从文件选择音频/视频",
                      systemImage: "folder")
                    .font(.headline)
            }
            .disabled(isImporting)
            PhotosPicker(selection: $photoItem, matching: .videos) {
                Label(draftAudio?.isSet == true ? "重新从相册选择视频" : "从相册选择视频",
                      systemImage: "photo.on.rectangle")
                    .font(.headline)
            }
            .disabled(isImporting)
            if isImporting {
                importingProgressRow
            }
        } header: {
            Text("播报音频")
        } footer: {
            Text("可导入音频或视频，视频将自动提取声音。相册里的视频点「从相册选择视频」；存在「文件」里的点「从文件选择音频/视频」。音频支持 mp3、m4a、wav、aac，视频支持 mp4、mov 等常见格式。导入后记得点右上角「保存」。")
        }
    }

    private var importingProgressRow: some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(importingIsVideo ? "正在提取视频声音，请稍等…" : "正在导入，请稍等…")
                .font(.subheadline)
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
            guard let first = try result.get().first else {
                alertMessage = "没有选到文件，请重新选择。"
                return
            }
            url = first
        } catch {
            // 用户自己取消选择不弹提示；其他失败必须明确告诉司机
            if (error as? CancellationError) == nil {
                alertMessage = "打开文件失败：\(error.localizedDescription)"
            }
            return
        }
        guard store.isSupportedImportFile(url) else {
            alertMessage = "这个文件不是音频也不是视频，没法导入。请选 mp3、m4a、wav 等音频，或 mp4、mov 等视频。"
            return
        }
        // 点选瞬间就锁界面显示进度，绝不让司机觉得点了没反应
        isImporting = true
        importingIsVideo = store.isVideoFile(url)
        Task { @MainActor in
            defer { isImporting = false }
            await finishImport(from: url, displayNameOverride: nil)
        }
    }

    /// 从相册选的视频：先把视频文件取到临时目录，再走同一套提取流程。
    /// 用文件方式传输（不把整个视频读进内存），大视频也不会爆内存。
    private func handlePhotoImport(_ item: PhotosPickerItem) {
        isImporting = true
        importingIsVideo = true
        Task { @MainActor in
            defer {
                isImporting = false
                photoItem = nil
            }
            do {
                guard let picked = try await item.loadTransferable(type: PickedVideo.self) else {
                    alertMessage = "这个视频读不出来，请换一个视频再试。"
                    return
                }
                defer { try? FileManager.default.removeItem(at: picked.url) }
                await finishImport(from: picked.url,
                                   displayNameOverride: "相册视频（已提取声音）")
            } catch {
                alertMessage = "读取相册视频失败：\(error.localizedDescription)"
            }
        }
    }

    /// 导入收尾：提取/复制 → 验证能播 → 更新草稿并明确提示结果。
    private func finishImport(from url: URL, displayNameOverride: String?) async {
        do {
            var imported = try await store.importAudioOrVideoFile(from: url)
            if let displayNameOverride {
                imported.displayName = displayNameOverride
            }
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
            alertMessage = "导入成功：\(imported.displayName)。点右上角「保存」后生效。"
        } catch {
            alertMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    private func preview() {
        if isPreviewPlaying {
            engine.stop()
            return
        }
        guard let draftAudio, draftAudio.isSet else { return }
        // 正在播报时试听会把播报打断，先提醒司机等播完
        if engine.isPlaying {
            alertMessage = "正在播报，等播完再试听。"
            return
        }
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

/// 相册视频的文件传输包装：把选中视频复制到临时文件，
/// 避免把整个视频读进内存。临时文件由调用方用完删除。
private struct PickedVideo: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { video in
            SentTransferredFile(video.url)
        } importing: { received in
            let ext = received.file.pathExtension.isEmpty
                ? "mov" : received.file.pathExtension.lowercased()
            let destination = FileManager.default.temporaryDirectory
                .appendingPathComponent("album-video-\(UUID().uuidString).\(ext)")
            try FileManager.default.copyItem(at: received.file, to: destination)
            return PickedVideo(url: destination)
        }
    }
}
