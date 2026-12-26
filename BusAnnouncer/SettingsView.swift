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
    @State private var pendingImportData: Data?

    var body: some View {
        Form {
            Section {
                Toggle("定位自动播报（即将到达/到站）", isOn: Binding(
                    get: { store.settings.autoAnnounceEnabled },
                    set: { newValue in
                        store.settings.autoAnnounceEnabled = newValue
                        if newValue {
                            if locationManager.authorizationStatus == .notDetermined {
                                locationManager.requestWhenInUse()
                            }
                            locationManager.start()
                            store.resetAutoTracking()
                        }
                        // 三个开关相互独立：关定位播报不清终点待切换。
                        locationManager.updateMonitoredRegion(
                            station: store.nextStation, direction: store.direction, enabled: newValue)
                    }
                ))
                .tint(.green)
                Toggle("自动发车播报（起步报下一站）", isOn: Binding(
                    get: { store.settings.autoDepartureBroadcastEnabled },
                    set: { newValue in
                        store.settings.autoDepartureBroadcastEnabled = newValue
                        store.resetDepartureTracking()
                        if newValue {
                            if locationManager.authorizationStatus == .notDetermined {
                                locationManager.requestWhenInUse()
                            }
                            locationManager.start()
                        }
                    }
                ))
                .tint(.green)
                Toggle("到终点自动切换返程", isOn: Binding(
                    get: { store.settings.autoDirectionSwitchEnabled },
                    set: { newValue in
                        store.settings.autoDirectionSwitchEnabled = newValue
                        if newValue {
                            // 正停在终点时打开：立刻挂上待切换。
                            store.beginPendingTerminusSwitchIfNeeded(engine: engine)
                        } else {
                            store.clearPendingTerminusSwitch()
                        }
                    }
                ))
                .tint(.green)
            } header: {
                Text("自动播报")
            } footer: {
                Text("三个开关相互独立，可只开其中几个。自动发车：检测到车辆真正起步（车速持续达标且离开站心）就自动播出发音频报下一站，停站挪动、堵车蠕行不会误触发，刚到站后 20 秒内不自动发车。定位自动播报：只盯下一站，进入它的触发半径先播「即将到达」，真正到站停稳后再播「到站」并推进到该站；没停稳就开过去也会推进，不会卡住。到终点自动切换：进入终点范围播「即将到达」，停车停稳后播「到达」，播完自动切到返程，路过终点不停不会误切。三个都开时全程不用点按钮：起步报下一站、即将到达播报、停稳播到站、终点播完切返程、再起步报下一站。")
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
                Text("放在车上用，建议把定位设为「始终允许」，这样锁屏或切到后台也能即将到达/到站自动播报。App 被手动划掉后无法自动播报，行车时保持 App 打开或在后台，不要划掉。")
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
                Text("导出的是站点和设置（JSON 文件），含位置、半径、去程/返程音频配置和行车状态。上传的音频文件不在里面，换手机或重装后需要重新上传音频；没重新上传前，播报时会明确提示哪站缺音频。")
            }

            eventLogSection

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
        .confirmationDialog(
            "导入会覆盖现在的 \(store.stations.count) 个站点和设置，确定导入吗？",
            isPresented: Binding(
                get: { pendingImportData != nil },
                set: { if !$0 { pendingImportData = nil } }),
            titleVisibility: .visible
        ) {
            Button("覆盖导入", role: .destructive) {
                if let data = pendingImportData {
                    performImportConfig(data: data)
                }
                pendingImportData = nil
            }
            Button("取消", role: .cancel) { pendingImportData = nil }
        }
    }

    private var eventLogSection: some View {
    Section {
        if store.eventLog.isEmpty {
            Text("还没有记录。自动发车、自动到站、切换方向会在这里留一条，方便对触发时机。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            ForEach(store.eventLog.indices, id: \.self) { index in
                Text(store.eventLog[index])
                    .font(.subheadline)
            }
            Button(role: .destructive) {
                store.clearEventLog()
            } label: {
                Label("清空记录", systemImage: "trash")
            }
        }
    } header: {
        Text("播报记录")
    } footer: {
        Text("最近 50 条自动播报和方向切换记录。上车实测时如果哪次触发早了/晚了/误报了，对照这里的时间和站点就能调触发半径。")
    }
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
            // 先读进内存等司机确认覆盖，再真正导入，避免误选文件就把
            // 现有站点配置冲掉。
            pendingImportData = try Data(contentsOf: url)
        } catch {
            alertMessage = "读取配置文件失败，请确认选的是「公交播报」导出的配置文件。\n\(error.localizedDescription)"
        }
    }

    private func performImportConfig(data: Data) {
        do {
            try store.importConfig(data: data)
            locationManager.updateMonitoredRegion(
                station: store.nextStation,
                direction: store.direction,
                enabled: store.settings.autoAnnounceEnabled)
            alertMessage = "导入成功，共 \(store.stations.count) 个站点。音频文件需要重新上传，没上传的站播报时会提示。"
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
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.2"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "10"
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
                    Text("公交车播报系统模拟器：每站上传自己的出发、即将到达、到达音频，点大按钮手动播，或靠定位自动播；去程/返程两套音频一键切换。数据只存在本机，不联网。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("行车流程") {
                Text("1. 在「站点」里按去程顺序添加站点：设好地图位置（到站停车时点「用当前位置」最准，或地图选点），触发半径默认 300 米。")
                Text("2. 每站上传六段音频：去程/返程各三种——出发（在本站出发时播，报下一站）、即将到达（进入触发范围自动播）、到达（停稳或手动点到站播，终点停车也播它）。即将到达和到达哪种没上传会自动用另一种代替；两方向常一样，可以一键把去程复制到返程。")
                Text("3. 在始发站打开「定位自动播报」和「自动发车播报」（驾驶页两个开关）。车辆起步后会自动播出发音频报下一站，状态变成「前往下一站」；也可以手动点大按钮「发车」。")
                Text("4. 进入下一站触发半径先自动播「即将到达」，真正到站停稳后再播「到站」并推进到该站；没停稳开过去也会推进。也可以手动点「到站」备份。停靠后点「发车」去下一站，如此循环。")
                Text("5. 进入终点站范围先播「即将到达」，停车停稳后播「到达」，播完自动切换返程：当前站不变，成为返程始发站，下一站自动变成反方向相邻站。路过终点不停不会误切。也可以随时手动点「返程」大按钮纠正方向。")
                Text("6. 三个自动开关都开时全程不用点按钮：起步自动报下一站 → 进入范围播即将到达 → 停稳播到站 → 终点停车播到达并切返程 → 起步再自动报下一站。忘了点发车也没关系，车离开当前站范围后会自动进入前往下一站状态。")
            }

            Section("连接蓝牙音箱") {
                Text("1. 先在 iPhone「设置 → 蓝牙」里连接车载蓝牙音箱。")
                Text("2. 回到本 App 驾驶页，顶部会显示当前输出设备；点右边的输出选择图标可以切换到蓝牙音箱。")
                Text("3. 播报声音就会从车载音箱出来。")
            }

            Section("定位权限") {
                Text("自动播报需要定位。建议在 iPhone「设置 → 公交播报 → 位置」里选「始终」，这样锁屏、切后台也能即将到达/到站自动播报；只选「使用 App 期间」时，请保持 App 在前台。")
                Text("行车时保持 App 打开或在后台，不要手动划掉 App，划掉后无法自动播报。驾驶页会保持屏幕常亮，方便随时点按钮。")
                Text("驾驶页自动播报区会显示是否「已武装」、距下一站距离和车速；下一站没设位置时会红色提示。")
            }

            Section("备份说明") {
                Text("「设置 → 导出站点配置」可以把站点和设置存成一个文件，含位置、半径和去程/返程音频配置。上传的音频文件不在导出文件里，换手机或重装后需要重新上传音频。")
            }
        }
        .navigationTitle("关于")
        .navigationBarTitleDisplayMode(.inline)
    }
}
