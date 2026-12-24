import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var locationManager: LocationManager

    @State private var shareURL: URL?
    @State private var showingShare = false
    @State private var showingImporter = false
    @State private var alertMessage: String?

    var body: some View {
        Form {
            Section {
                NavigationLink {
                    AudioEditorView(
                        title: "去程默认到站音频",
                        audio: globalAudioBinding(direction: .outbound, kind: .arrival),
                        defaultTemplate: AnnouncementKind.arrival.defaultTemplate,
                        previewStationName: store.currentStation?.name ?? "火车站",
                        previewNextName: previewNextName(direction: .outbound),
                        clearTitle: "恢复内置默认文案"
                    )
                } label: {
                    audioRow(title: "去程默认到站音频", audio: store.settings.globalArrivalAudio)
                }
                NavigationLink {
                    AudioEditorView(
                        title: "去程默认发车音频",
                        audio: globalAudioBinding(direction: .outbound, kind: .departure),
                        defaultTemplate: AnnouncementKind.departure.defaultTemplate,
                        previewStationName: store.currentStation?.name ?? "火车站",
                        previewNextName: previewNextName(direction: .outbound),
                        clearTitle: "恢复内置默认文案"
                    )
                } label: {
                    audioRow(title: "去程默认发车音频", audio: store.settings.globalDepartureAudio)
                }
            } header: {
                Text("全局默认音频（去程）")
            } footer: {
                Text("去程时没有设置专属音频的站点，都用这里的默认播报。开箱就是内置中文朗读，不设置也能播。")
            }

            Section {
                NavigationLink {
                    AudioEditorView(
                        title: "返程默认到站音频",
                        audio: globalAudioBinding(direction: .inbound, kind: .arrival),
                        defaultTemplate: AnnouncementKind.arrival.defaultTemplate,
                        previewStationName: store.currentStation?.name ?? "火车站",
                        previewNextName: previewNextName(direction: .inbound),
                        clearTitle: "恢复内置默认文案"
                    )
                } label: {
                    audioRow(title: "返程默认到站音频", audio: store.settings.globalReturnArrivalAudio)
                }
                NavigationLink {
                    AudioEditorView(
                        title: "返程默认发车音频",
                        audio: globalAudioBinding(direction: .inbound, kind: .departure),
                        defaultTemplate: AnnouncementKind.departure.defaultTemplate,
                        previewStationName: store.currentStation?.name ?? "火车站",
                        previewNextName: previewNextName(direction: .inbound),
                        clearTitle: "恢复内置默认文案"
                    )
                } label: {
                    audioRow(title: "返程默认发车音频", audio: store.settings.globalReturnDepartureAudio)
                }
            } header: {
                Text("全局默认音频（返程）")
            } footer: {
                Text("驾驶页点「返程」按钮后，整套音频切到这一组，站序也自动反转。返程没设置专属音频的站点用这里的默认播报。")
            }

            Section {
                HStack {
                    Text("朗读语速")
                    Spacer()
                    Text(speechRateLabel)
                        .foregroundStyle(.secondary)
                }
                Slider(value: Binding(
                    get: { store.settings.speechRate },
                    set: { store.settings.speechRate = $0 }
                ), in: 0.35...0.65, step: 0.01)
                Button {
                    previewSpeechRate()
                } label: {
                    Label("试听语速", systemImage: "play.circle")
                }
            } header: {
                Text("文字朗读")
            }

            Section {
                Toggle("定位自动播报（到站）", isOn: Binding(
                    get: { store.settings.autoAnnounceEnabled },
                    set: { newValue in
                        store.settings.autoAnnounceEnabled = newValue
                        if newValue { locationManager.start() }
                    }
                ))
                .tint(.green)
                Toggle("离开站点自动播发车", isOn: Binding(
                    get: { store.settings.autoDepartureEnabled },
                    set: { store.settings.autoDepartureEnabled = $0 }
                ))
                .tint(.green)
            } header: {
                Text("自动播报")
            } footer: {
                Text("自动发车默认关闭：开启后，车离开当前站范围会自动播发车音频（需要先开启定位自动播报）。")
            }

            Section {
                LabeledContent("定位权限", value: locationManager.statusText)
                if locationManager.authorizationStatus == .notDetermined {
                    Button("开启定位") { locationManager.requestWhenInUse() }
                } else if locationManager.authorizationStatus == .authorizedWhenInUse {
                    Button("请求「始终允许」（锁屏也能自动播报）") {
                        locationManager.requestAlways()
                    }
                }
                if locationManager.isDenied {
                    Button("去系统设置打开定位") { openAppSettings() }
                }
            } header: {
                Text("定位")
            } footer: {
                Text("放在车上用，建议把定位设为「始终允许」，这样锁屏或切到后台也能自动播报。")
            }

            Section {
                Button {
                    exportConfig()
                } label: {
                    Label("导出站点配置", systemImage: "square.and.arrow.up")
                }
                Button {
                    showingImporter = true
                } label: {
                    Label("导入站点配置", systemImage: "square.and.arrow.down")
                }
            } header: {
                Text("备份")
            } footer: {
                Text("导出的是站点和设置（JSON 文件），含去程/返程两套音频的配置和当前方向。导入的音频文件和录音不在里面，换手机或重装后需要重新导入音频；没重新导入前会自动用文字朗读播报，不会没声音。")
            }

            Section {
                NavigationLink {
                    AboutView()
                } label: {
                    Label("关于公交播报", systemImage: "info.circle")
                }
            }
        }
        .navigationTitle("设置")
        .sheet(isPresented: $showingShare) {
            if let shareURL {
                ShareSheet(items: [shareURL])
            }
        }
        .fileImporter(isPresented: $showingImporter,
                      allowedContentTypes: [.json],
                      allowsMultipleSelection: false) { result in
            handleImportConfig(result)
        }
        .alert("提示", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var speechRateLabel: String {
        let rate = store.settings.speechRate
        if rate < 0.45 { return "慢" }
        if rate > 0.56 { return "快" }
        return "正常"
    }

    private func audioRow(title: String, audio: AnnouncementAudio) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(audio.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// 试听文案里 {下一站} 的预览名，按对应方向的下一站。
    private func previewNextName(direction: RouteDirection) -> String {
        store.stationAfter(store.currentStation, direction: direction)?.name ?? "汽车站"
    }

    /// 全局音频不允许为空：编辑页点“恢复内置默认文案”时传 nil，这里换回内置文案。
    private func globalAudioBinding(direction: RouteDirection,
                                    kind: AnnouncementKind) -> Binding<AnnouncementAudio?> {
        Binding(
            get: {
                store.settings.globalAudio(direction: direction, kind: kind)
            },
            set: { newValue in
                let resolved = newValue ?? .tts(kind.defaultTemplate)
                switch (direction, kind) {
                case (.outbound, .arrival):
                    store.settings.globalArrivalAudio = resolved
                case (.outbound, .departure):
                    store.settings.globalDepartureAudio = resolved
                case (.inbound, .arrival):
                    store.settings.globalReturnArrivalAudio = resolved
                case (.inbound, .departure):
                    store.settings.globalReturnDepartureAudio = resolved
                }
            }
        )
    }

    private func previewSpeechRate() {
        if engine.isPlaying && engine.playingTag == .preview {
            engine.stop()
            return
        }
        let text = store.renderedText(template: AnnouncementKind.arrival.defaultTemplate,
                                      station: store.currentStation,
                                      next: store.nextStation)
        engine.play(title: "语速试听", tag: .preview,
                    audio: .tts(text), spokenText: text, fileURL: nil,
                    speechRate: store.settings.speechRate)
    }

    private func exportConfig() {
        do {
            let data = try store.exportConfigData()
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("公交播报配置.json")
            try data.write(to: url, options: [.atomic])
            shareURL = url
            showingShare = true
        } catch {
            alertMessage = "导出失败：\(error.localizedDescription)"
        }
    }

    private func handleImportConfig(_ result: Result<[URL], Error>) {
        do {
            guard let url = try result.get().first else { return }
            let needsScope = url.startAccessingSecurityScopedResource()
            defer { if needsScope { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            try store.importConfig(data: data)
            alertMessage = "导入成功，共 \(store.stations.count) 个站点。音频文件需要重新导入，没导入前会用文字朗读播报。"
        } catch {
            alertMessage = "导入失败，请确认选的是「公交播报」导出的配置文件。\n\(error.localizedDescription)"
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - 系统分享

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - 关于

struct AboutView: View {
    private var versionText: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "版本 \(version)（build \(build)）"
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("公交播报")
                        .font(.title2.bold())
                    Text(versionText)
                        .foregroundStyle(.secondary)
                    Text("公交车播报系统模拟器：大按钮手动播报到站/发车，也可以靠定位进站自动播报；去程/返程两套音频一键切换。数据只存在本机，不联网。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("怎么用") {
                Text("1. 在「站点」里按去程行车顺序添加站点，设置位置和触发半径。返程不用再排一遍，站序会自动反转。")
                Text("2. 每站可以单独设置去程、返程两套到站/发车音频：导入音频文件、App 内录音，或者输入文字让手机朗读（{站名}、{下一站} 会自动替换，{下一站} 按当前方向算）。没设置的站用对应方向的全局默认音频。")
                Text("3. 驾驶页点大按钮「到站播报」「发车播报」立即播放；播放中再点一次或点停止即可停下。")
                Text("4. 到终点调头时，点驾驶页的「去程 · 点按切返程」大按钮，整套音频和站序一起切到返程，当前站不变；再点一次切回。切换本身不会播报。")
                Text("5. 打开「定位自动播报」后，车进入站点范围会按当前方向自动播到站并切到该站；离开范围后下次进站才会再播，不会在站边反复响。")
            }

            Section("连接蓝牙音箱") {
                Text("1. 先在 iPhone「设置 → 蓝牙」里连接车载蓝牙音箱。")
                Text("2. 回到本 App 驾驶页，顶部会显示当前输出设备；点右边的输出选择图标可以切换到蓝牙音箱。")
                Text("3. 播报声音就会从车载音箱出来。")
            }

            Section("定位权限") {
                Text("自动播报需要定位。建议在 iPhone「设置 → 公交播报 → 位置」里选「始终」，这样锁屏、切后台也能自动播报；只选「使用 App 期间」时，请保持 App 在前台。")
                Text("驾驶页会保持屏幕常亮，方便随时点按钮。")
            }

            Section("备份说明") {
                Text("「设置 → 导出站点配置」可以把站点和设置存成一个文件，含去程/返程两套音频配置和当前方向。音频文件和录音不在导出文件里，换手机或重装后需要重新导入音频；没重新导入前会自动用文字朗读，不会没声音。")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
