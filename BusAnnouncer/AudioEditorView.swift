import SwiftUI
import UniformTypeIdentifiers

/// 编辑一处播报音频：只支持上传音频文件，可试听、替换、删除。
/// audio 为 nil 表示还没上传，播报时驾驶页会明确提示，不会合成语音兜底。
struct AudioEditorView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @Environment(\.dismiss) private var dismiss

    let title: String
    @Binding var audio: AnnouncementAudio?

    @State private var draftAudio: AnnouncementAudio?
    @State private var showingImporter = false
    @State private var alertMessage: String?

    init(title: String, audio: Binding<AnnouncementAudio?>) {
        self.title = title
        _audio = audio
        _draftAudio = State(initialValue: audio.wrappedValue)
    }

    var body: some View {
        Form {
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
                    Label(draftAudio?.isSet == true ? "重新上传音频文件" : "上传音频文件",
                          systemImage: "folder")
                        .font(.headline)
                }
            } header: {
                Text("音频文件")
            } footer: {
                Text("支持 mp3、m4a、wav、aac 等常见格式，选好后会复制一份存到 App 里。上传后记得点右上角「保存」。")
            }

            Section {
                Button {
                    preview()
                } label: {
                    Label(isPreviewPlaying ? "停止试听" : "试听",
                          systemImage: isPreviewPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.headline)
                }
                .disabled(draftAudio?.isSet != true)
            }

            if audio?.isSet == true || draftAudio?.isSet == true {
                Section {
                    Button(role: .destructive) {
                        if isPreviewPlaying {
                            engine.stop()
                        }
                        audio = nil
                        draftAudio = nil
                        dismiss()
                    } label: {
                        Label("删除这段音频", systemImage: "trash")
                    }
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
        .onDisappear {
            if engine.playingTag == .preview {
                engine.stop()
            }
        }
    }

    private var isPreviewPlaying: Bool {
        engine.isPlaying && engine.playingTag == .preview
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            draftAudio = try store.importAudioFile(from: url)
        } catch {
            alertMessage = "上传音频失败：\(error.localizedDescription)"
        }
    }

    private func preview() {
        if isPreviewPlaying {
            engine.stop()
            return
        }
        guard let draftAudio, draftAudio.isSet else { return }
        engine.play(title: "\(title)试听", tag: .preview,
                    fileURL: store.fileURL(for: draftAudio))
    }

    private func save() {
        guard let draftAudio, draftAudio.isSet else {
            alertMessage = "还没上传音频文件，请先上传再保存。"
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
