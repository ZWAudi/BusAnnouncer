import SwiftUI
import AVFoundation
import AVKit
import CoreLocation
import UIKit

struct ContentView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @State private var selectedTab = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            NavigationStack {
                DriveView(selectedTab: $selectedTab)
            }
            .tabItem { Label("驾驶", systemImage: "steeringwheel") }
            .tag(0)

            NavigationStack {
                StationListView()
            }
            .tabItem { Label("站点", systemImage: "mappin.and.ellipse") }
            .tag(1)

            NavigationStack {
                SettingsView()
            }
            .tabItem { Label("设置", systemImage: "gearshape") }
            .tag(2)
        }
        // 只有数据保存失败才弹窗（需要司机知道）；音频会话/播放问题只在
        // 驾驶页状态区小字提示，绝不反复弹窗打扰驾驶。
        .alert("提示", isPresented: Binding(
            get: { store.saveError != nil },
            set: { if !$0 { store.saveError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(store.saveError ?? "")
        }
    }
}

// MARK: - 驾驶主页（大字大按钮，行车中好点）
//
// 行车流程：停靠在当前站 → 点「发车」播当前站出发音频（报下一站）→ 前往下一站
// → 进入下一站范围播「即将到达」→ 停稳播「到站」（终点停车也播「到达」）
// → 当前站推进为该站 → 重复。手动点「到站」是备份。
// 到终点点「返程」：当前站不变成为返程始发站，下一站变成反方向相邻站。

struct DriveView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var locationManager: LocationManager
    @Binding var selectedTab: Int
    @State private var driveAlert: String?
    @State private var showingDirectionConfirm = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                stationCard
                directionButton
                if store.stations.isEmpty {
                    emptyStationsCard
                }
                announceButtons
                stationSwitchRow
                autoAnnounceCard
                permissionCard
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("公交播报")
        .navigationBarTitleDisplayMode(.inline)
        .alert("提示", isPresented: Binding(
            get: { driveAlert != nil },
            set: { if !$0 { driveAlert = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(driveAlert ?? "")
        }
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.configureSession()
            if locationManager.authorizationStatus == .notDetermined {
                locationManager.requestWhenInUse()
            }
            locationManager.start()
            refreshRegionMonitoring()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: nextStationMonitorKey) { _, _ in
            // 下一站换了、或它的位置/半径被改过，区域监控都要重新挂
            refreshRegionMonitoring()
        }
        .onChange(of: store.settings.autoAnnounceEnabled) { _, _ in
            refreshRegionMonitoring()
        }
        .onChange(of: store.direction) { _, _ in
            refreshRegionMonitoring()
        }
    }

    /// 下一站监控键：站 id + 位置 + 半径任一变化都重新挂区域监控。
    private var nextStationMonitorKey: String {
        guard let station = store.nextStation else { return "none" }
        // 返程用返程位置（未设回退去程），方向和位置任一变化都重新挂监控
        let coordinate = station.coordinate(direction: store.direction)
        let lat = coordinate?.latitude ?? 0
        let lon = coordinate?.longitude ?? 0
        return "\(station.id.uuidString)-\(store.direction.rawValue)-\(lat)-\(lon)-\(station.radius)"
    }

    /// 区域监控目标始终对准当前下一站。
    private func refreshRegionMonitoring() {
        locationManager.updateMonitoredRegion(
            station: store.nextStation,
            direction: store.direction,
            enabled: store.settings.autoAnnounceEnabled)
    }

    // MARK: 顶部状态：输出设备

    private var statusCard: some View {
        HStack(spacing: 12) {
            Image(systemName: engine.routeIsBluetooth ? "antenna.radiowaves.left.and.right" : "speaker.wave.2.fill")
                .font(.title3)
                .foregroundStyle(.blue)
            VStack(alignment: .leading, spacing: 2) {
                Text(engine.routeIsBluetooth ? "蓝牙输出" : "音频输出")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(engine.routeName)
                    .font(.headline)
                    .lineLimit(1)
                if let notice = engine.sessionNotice ?? engine.lastError ?? engine.volumeWarning {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            Spacer()
            RoutePickerView()
                .frame(width: 44, height: 44)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: 当前站 / 下一站 / 行车状态

    private var stationCard: some View {
        VStack(spacing: 8) {
            Text("当前站（\(store.direction.title)）")
                .font(.subheadline.bold())
                .foregroundStyle(store.direction == .outbound ? Color.indigo : Color.orange)
            Text(store.currentStation?.name ?? "未设置站点")
                .font(.system(size: 44, weight: .bold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.5)

            Text(routeStateText)
                .font(.title3.bold())
                .foregroundStyle(routeStateColor)
                .lineLimit(1)
                .minimumScaleFactor(0.7)

            HStack(spacing: 16) {
                Label("下一站：\(store.nextStation?.name ?? "无（终点）")",
                      systemImage: "arrow.right.circle")
                Label(distanceToNextText, systemImage: "location.fill")
            }
            .font(.headline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            if let switchNotice = store.directionSwitchNotice {
                Text(switchNotice)
                    .font(.title3.bold())
                    .foregroundStyle(.green)
                    .multilineTextAlignment(.center)
            }
            if let notice = store.autoNotice {
                Text(notice)
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var routeStateText: String {
        guard let current = store.currentStation else { return "先去添加站点" }
        if store.stations.count < 2 {
            return "只有一个站点，再添加一个站点才能发车"
        }
        if store.isAtTerminus {
            // 只有真的挂上了待切换才承诺自动切；没挂上（比如方向被手动
            // 切到终点、或刚加完站）就明确告诉司机点发车，别干等。
            if store.isWaitingTerminusSwitch {
                return "已到终点，停稳后自动切换\(store.direction.opposite.title)"
            }
            return "已到终点，点发车自动切\(store.direction.opposite.title)出发"
        }
        if store.enRoute, let next = store.nextStation {
            return "前往：\(next.name)"
        }
        return "停靠：\(current.name)，点发车出发"
    }

    private var routeStateColor: Color {
        if store.isAtTerminus { return Color.orange }
        if store.enRoute { return Color.blue }
        return Color.green
    }

    private var distanceToNextText: String {
        guard let next = store.nextStation,
              let coordinate = next.coordinate(direction: store.direction),
              let location = locationManager.location else {
            return "距离 —"
        }
        let target = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let meters = location.distance(from: target)
        if meters >= 1000 {
            return String(format: "距离 %.1f 公里", meters / 1000)
        }
        return "距离 \(Int(meters.rounded())) 米"
    }

    // MARK: 去程 / 返程切换（大按钮，行车中好点）

    private var directionButton: some View {
        let direction = store.direction
        let color: Color = direction == .outbound ? .indigo
            : Color(red: 0.82, green: 0.34, blue: 0.0)
        return Button {
            // 正在前往下一站时点按多半是误触（终点停靠时切换才是正常操作），
            // 先弹确认；停靠/终点时直接切换，不多一步。
            if store.enRoute {
                showingDirectionConfirm = true
            } else {
                performDirectionToggle()
            }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: direction.systemImage)
                    .font(.system(size: 36, weight: .bold))
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(direction.title) · 点按切\(direction.opposite.title)")
                        .font(.system(size: 28, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text(directionSubtitle)
                        .font(.subheadline)
                        .opacity(0.9)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                Spacer()
                Image(systemName: "arrow.left.arrow.right")
                    .font(.title3.bold())
                    .opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .frame(height: 84)
            .background(color, in: RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("当前\(direction.title)，点按切换到\(direction.opposite.title)")
        .confirmationDialog(
            directionConfirmTitle,
            isPresented: $showingDirectionConfirm,
            titleVisibility: .visible
        ) {
            Button("切换到\(store.direction.opposite.title)", role: .destructive) {
                performDirectionToggle()
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var directionConfirmTitle: String {
        let nextName = store.nextStation?.name ?? "下一站"
        return "正在前往\(nextName)，确定切换到\(store.direction.opposite.title)吗？"
    }

    private func performDirectionToggle() {
        // 正在播报先停下再切换，切换本身不自动播放，避免打断/误播
        if engine.isPlaying {
            engine.stop()
        }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
            store.toggleDirection()
        }
        refreshRegionMonitoring()
    }

    private var directionSubtitle: String {
        guard let current = store.currentStation else {
            return store.direction == .outbound ? "正在用去程音频" : "正在用返程音频，站序自动反转"
        }
        if let next = store.nextStation {
            return "本站 \(current.name) → 下一站 \(next.name)"
        }
        if store.stations.count < 2 {
            return "本站 \(current.name) 是唯一站点，再添加一个站点"
        }
        return "本站 \(current.name) 是终点，点按切\(store.direction.opposite.title)"
    }

    private var emptyStationsCard: some View {
        VStack(spacing: 10) {
            Text("还没有站点。先按行车顺序添加站点，给每站设好地图位置并上传出发、即将到达、到达音频。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                selectedTab = 1
            } label: {
                Label("去添加站点", systemImage: "plus.circle.fill")
                    .font(.headline)
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: 两个超大播报按钮（发车在上、到站在下，按行车先后）

    private var announceButtons: some View {
        VStack(spacing: 14) {
            departureButton
            arrivalButton
            if engine.isPlaying {
                Button(role: .destructive) {
                    engine.stop()
                } label: {
                    Label("停止播报", systemImage: "stop.circle.fill")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var departureButton: some View {
        let isPlaying = engine.isPlaying && engine.playingTag == .departure
        return bigButton(title: isPlaying ? "播放中，点击停止" : "发车",
                         subtitle: departureSubtitle,
                         icon: isPlaying ? "waveform" : "arrow.right.circle.fill",
                         color: .blue,
                         isPlaying: isPlaying) {
            if isPlaying {
                engine.stop()
            } else {
                playDeparture()
            }
        }
    }

    private var arrivalButton: some View {
        let isPlaying = engine.isPlaying
            && engine.playingTag == .arrival
        return bigButton(title: isPlaying ? "播放中，点击停止" : "到站",
                         subtitle: arrivalSubtitle,
                         icon: isPlaying ? "waveform" : "bus.fill",
                         color: .green,
                         isPlaying: isPlaying) {
            if isPlaying {
                engine.stop()
            } else {
                playArrival()
            }
        }
    }

    private var departureSubtitle: String {
        guard let current = store.currentStation else { return "还没有站点" }
        guard let next = store.nextStation else {
            if store.stations.count < 2 { return "只有一个站点，没法发车" }
            let backNext = store.stationAfter(current, direction: store.direction.opposite)
            return "已到终点，点发车自动切\(store.direction.opposite.title)，报下一站 \(backNext?.name ?? "")"
        }
        if store.enRoute {
            return "前往 \(next.name) · 点按重播出发音频"
        }
        return "播 \(current.name) 出发音频（报下一站 \(next.name)）"
    }

    private var arrivalSubtitle: String {
        guard store.currentStation != nil else { return "还没有站点" }
        guard let next = store.nextStation else {
            return store.stations.count < 2
                ? "只有一个站点，再添加一个站点才能发车"
                : "已到终点，点发车自动切\(store.direction.opposite.title)"
        }
        let isTerminus = store.stationAfter(next) == nil
        return isTerminus
            ? "播 \(next.name) 到达音频（自动播报的备份）"
            : "播 \(next.name) 到达音频（自动播报的备份）"
    }

    private func bigButton(title: String, subtitle: String, icon: String,
                           color: Color, isPlaying: Bool,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: icon)
                        .font(.system(size: 34, weight: .bold))
                    Text(title)
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                Text(subtitle)
                    .font(.subheadline)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if isPlaying {
                    if engine.progress > 0 {
                        ProgressView(value: engine.progress)
                            .tint(.white)
                    }
                    Text(engine.playingTitle)
                        .font(.subheadline)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .frame(height: 128)
            .background(color.opacity(isPlaying ? 0.75 : 1),
                        in: RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title)。\(subtitle)")
    }

    /// 点「发车」：播当前站出发音频（内容就是报下一站），然后进入前往下一站状态。
    /// 已在前往途中再点是重播，不重复推进。没上传音频只提示，不推进状态。
    /// 站在终点点发车就是要返程发车：自动切换方向后按新方向播出发音频，
    /// 不再弹「点返程」让司机多点一次。只有一个站点才提示没法发车。
    private func playDeparture() {
        guard let current = store.currentStation else {
            driveAlert = "还没有站点，先去「站点」里添加。"
            return
        }
        var switchedAtTerminus = false
        if store.nextStation == nil {
            guard store.stations.count >= 2 else {
                driveAlert = "只有一个站点，没法发车。先去「站点」里至少添加两个站点。"
                return
            }
            switchedAtTerminus = store.switchDirectionForManualDeparture()
            refreshRegionMonitoring()
        }
        guard let next = store.nextStation else {
            driveAlert = "还没有下一站，先去「站点」里检查站点设置。"
            return
        }
        guard let audio = store.uploadedAudio(station: current, kind: .departure) else {
            driveAlert = switchedAtTerminus
                ? "已自动切换\(store.direction.title)，但\(current.name)站还没上传\(store.direction.title)出发音频，去「站点」里给它上传。"
                : "\(current.name)站还没上传出发音频，去「站点」里给它上传。"
            return
        }
        guard store.audioFileExists(audio) else {
            driveAlert = switchedAtTerminus
                ? "已自动切换\(store.direction.title)，但\(current.name)站的出发音频文件不在手机里了，去「站点」里重新上传。"
                : "\(current.name)站的出发音频文件不在手机里了，去「站点」里重新上传。"
            return
        }
        store.autoNotice = nil
        if !switchedAtTerminus {
            store.directionSwitchNotice = nil
        }
        let played = engine.play(
            title: "\(store.direction.title) · \(current.name)发车 · 下一站\(next.name)",
            tag: .departure,
            fileURL: store.fileURL(for: audio))
        if played {
            store.markDeparted(preserveSwitchNotice: switchedAtTerminus)
        }
    }

    /// 点「到站」：手动备份，播下一站到达音频（下一站是终点时也播
    /// 该站到达音频），按回退链取音频，然后当前站推进为该站。
    /// 一段都没上传只提示，不推进状态。
    private func playArrival() {
        guard store.currentStation != nil else {
            driveAlert = "还没有站点，先去「站点」里添加。"
            return
        }
        guard let next = store.nextStation else {
            driveAlert = "已到终点，点「发车」就会自动切换\(store.direction.opposite.title)出发。"
            return
        }
        let isTerminus = store.stationAfter(next) == nil
        guard let resolved = store.resolvedAudio(station: next, kind: .arrival) else {
            driveAlert = "\(next.name)站还没上传到达/即将到达音频，去「站点」里给它上传。"
            return
        }
        store.autoNotice = nil
        store.directionSwitchNotice = nil
        let played = engine.play(
            title: isTerminus
                ? "\(store.direction.title) · 终点站 \(next.name) 到了"
                : "\(store.direction.title) · \(next.name) 到了",
            tag: .arrival,
            fileURL: store.fileURL(for: resolved.audio))
        if played {
            store.advanceToNextStation()
            store.beginPendingTerminusSwitchIfNeeded(engine: engine)
            refreshRegionMonitoring()
        }
    }

    // MARK: 上一站 / 下一站手动纠正（小按钮）

    private var stationSwitchRow: some View {
        HStack(spacing: 14) {
            Button {
                store.moveCurrent(by: -1)
                refreshRegionMonitoring()
            } label: {
                Label("纠正：上一站", systemImage: "chevron.left")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .disabled(store.stations.isEmpty)

            Button {
                store.moveCurrent(by: 1)
                refreshRegionMonitoring()
            } label: {
                HStack {
                    Text("纠正：下一站")
                    Image(systemName: "chevron.right")
                }
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
            }
            .buttonStyle(.bordered)
            .disabled(store.stations.isEmpty)
        }
    }

    // MARK: 自动播报开关 + 状态区

    private var autoAnnounceCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            autoAnnounceToggle
            autoDepartureToggle
            autoDirectionSwitchToggle
            if store.settings.autoAnnounceEnabled || store.settings.autoDepartureBroadcastEnabled
                || store.settings.autoDirectionSwitchEnabled {
                Divider()
                autoStatusRows
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    private var autoAnnounceToggle: some View {
    Toggle(isOn: Binding(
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
            // 三个开关相互独立：关定位播报不清终点待切换，
            // 终点自动切换开着时仍要能切方向。
            refreshRegionMonitoring()
        }
    )) {
        VStack(alignment: .leading, spacing: 2) {
            Text("定位自动播报")
                .font(.title3.bold())
            Text(store.settings.autoAnnounceEnabled
                 ? "已开启：进入下一站范围播即将到达，停稳播到站"
                 : "已关闭：只手动点按钮播报")
                .font(.subheadline)
                .foregroundStyle(store.settings.autoAnnounceEnabled ? Color.green : Color.secondary)
        }
    }
    .tint(.green)
    .scaleEffect(1.05, anchor: .leading)
    }

    private var autoDepartureToggle: some View {
    Toggle(isOn: Binding(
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
    )) {
        VStack(alignment: .leading, spacing: 2) {
            Text("自动发车播报")
                .font(.title3.bold())
            Text(store.settings.autoDepartureBroadcastEnabled
                 ? "已开启：车辆起步后自动播报下一站"
                 : "已关闭：发车要手动点按钮")
                .font(.subheadline)
                .foregroundStyle(store.settings.autoDepartureBroadcastEnabled ? Color.green : Color.secondary)
        }
    }
    .tint(.green)
    .scaleEffect(1.05, anchor: .leading)
    }

    private var autoDirectionSwitchToggle: some View {
    Toggle(isOn: Binding(
        get: { store.settings.autoDirectionSwitchEnabled },
        set: { newValue in
            store.settings.autoDirectionSwitchEnabled = newValue
            if newValue {
                // 正停在终点时打开：立刻挂上待切换，不用等下次到站。
                store.beginPendingTerminusSwitchIfNeeded(engine: engine)
            } else {
                store.clearPendingTerminusSwitch()
            }
        }
    )) {
        VStack(alignment: .leading, spacing: 2) {
            Text("到终点自动切换返程")
                .font(.title3.bold())
            Text(store.settings.autoDirectionSwitchEnabled
                 ? "已开启：终点播完停稳后自动切方向"
                 : "已关闭：到终点点发车自动切返程")
                .font(.subheadline)
                .foregroundStyle(store.settings.autoDirectionSwitchEnabled ? Color.green : Color.secondary)
        }
    }
    .tint(.green)
    .scaleEffect(1.05, anchor: .leading)
    }

    private var autoStatusRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(autoTriggerText)
                .font(.headline)
                .foregroundStyle(autoTriggerColor)
            Text(autoDepartureText)
                .font(.headline)
                .foregroundStyle(autoDepartureColor)
            Text(terminusSwitchText)
                .font(.headline)
                .foregroundStyle(terminusSwitchColor)
            HStack(spacing: 16) {
                Label("定位权限：\(locationManager.permissionText)", systemImage: "location")
                if let speed = locationManager.speedKmh {
                    Label(String(format: "%.0f km/h", speed), systemImage: "speedometer")
                }
            }
            .font(.subheadline)
            .foregroundStyle(locationManager.isDenied ? Color.red : Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            Label("距下一站：\(distanceToNextText)", systemImage: "mappin.and.ellipse")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            accuracyRow
            if let error = locationManager.locationError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Text("行车时保持 App 打开或在后台，不要手动划掉 App，划掉后无法自动播报。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var accuracyRow: some View {
        if let accuracy = locationManager.location?.horizontalAccuracy, accuracy >= 0 {
            let rounded = Int(accuracy.rounded())
            let suffix: String = accuracy > 50 ? "（偏差大，触发可能不准）" : ""
            let color: Color = accuracy > 50 ? Color.orange : Color.secondary
            Label("定位精度：±\(rounded) 米\(suffix)", systemImage: "scope")
                .font(.subheadline)
                .foregroundStyle(color)
        }
    }

    private var autoTriggerText: String {
        if !store.settings.autoAnnounceEnabled {
            return "定位自动播报已关：到站手动点「到站」"
        }
        if locationManager.isDenied {
            return "定位权限已关闭，自动播报用不了"
        }
        guard let next = store.nextStation else {
            if store.currentStation == nil { return "还没有站点，无法自动播报" }
            return store.stations.count < 2
                ? "只有一个站点，添加第二个站点后才能自动播报"
                : "已到终点，点发车自动切\(store.direction.opposite.title)后自动盯下一站"
        }
        guard next.hasLocation(direction: store.direction) else {
            return "下一站 \(next.name) 未设位置，无法自动播报"
        }
        if locationManager.location == nil {
            return "等待定位…"
        }
        if store.autoArmed {
            return "已武装：进入 \(next.name) \(Int(next.radius)) 米内播即将到达，停稳播到站"
        }
        return "未武装：发车后（或离开本站范围后）进入 \(next.name) \(Int(next.radius)) 米内播即将到达"
    }

    private var autoTriggerColor: Color {
        if !store.settings.autoAnnounceEnabled { return Color.secondary }
        if locationManager.isDenied { return Color.red }
        if let next = store.nextStation, !next.hasLocation(direction: store.direction) { return Color.red }
        if store.autoArmed { return Color.green }
        return Color.secondary
    }

    private var autoDepartureText: String {
        guard store.settings.autoDepartureBroadcastEnabled else {
            return "自动发车已关：起步后手动点「发车」"
        }
        if locationManager.isDenied {
            return "自动发车：定位权限已关闭，检测不了起步"
        }
        guard let current = store.currentStation, let next = store.nextStation else {
            if store.currentStation == nil { return "自动发车：还没有站点" }
            return store.stations.count < 2
                ? "自动发车：只有一个站点，添加第二个站点后起步自动播报"
                : "自动发车：已到终点，点发车自动切\(store.direction.opposite.title)后起步自动播报"
        }
        if store.enRoute {
            return "已发车，前往\(next.name)"
        }
        if !current.hasLocation(direction: store.direction) {
            return "自动发车已开：\(current.name)未设位置，只靠车速判定，给它设位置后更准"
        }
        return "自动发车已开：车辆起步后自动播报下一站\(next.name)"
    }

    private var terminusSwitchText: String {
        guard store.settings.autoDirectionSwitchEnabled else {
            return "终点自动切换已关：到终点点发车自动切\(store.direction.opposite.title)"
        }
        if store.isWaitingTerminusSwitch {
            return "已到终点：播完停稳后自动切换\(store.direction.opposite.title)"
        }
        return "终点自动切换已开：到终点播完停稳后自动切\(store.direction.opposite.title)"
    }

    private var terminusSwitchColor: Color {
        if !store.settings.autoDirectionSwitchEnabled { return Color.secondary }
        if store.isWaitingTerminusSwitch { return Color.green }
        return Color.secondary
    }

    private var autoDepartureColor: Color {
        if !store.settings.autoDepartureBroadcastEnabled { return Color.secondary }
        if locationManager.isDenied { return Color.red }
        if store.enRoute { return Color.green }
        if let current = store.currentStation, !current.hasLocation(direction: store.direction), store.nextStation != nil {
            return Color.orange
        }
        return Color.secondary
    }

    // MARK: 定位权限提示

    @ViewBuilder
    private var permissionCard: some View {
        if locationManager.isDenied {
            VStack(alignment: .leading, spacing: 10) {
                Label("定位权限已关闭，自动播报和距离显示用不了。", systemImage: "location.slash.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                Text("请到 iPhone「设置 → 公交播报 → 位置」里改成「始终」。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("去系统设置") {
                    openAppSettings()
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        } else if locationManager.authorizationStatus == .authorizedWhenInUse {
            VStack(alignment: .leading, spacing: 10) {
                Label("现在是「使用 App 期间」定位，锁屏或切后台后自动播报会停。", systemImage: "location.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
                Text("改成「始终允许」后，锁屏、后台也能即将到达/到站自动播报。App 被手动划掉后仍然无法自动播报，行车时不要划掉。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("请求「始终允许」") {
                    locationManager.requestAlways()
                }
                .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
        } else if locationManager.authorizationStatus == .notDetermined {
            Button {
                locationManager.requestWhenInUse()
            } label: {
                Label("开启定位（自动播报需要）", systemImage: "location.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    private func openAppSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

// MARK: - 系统音频输出选择器（选蓝牙音箱 / AirPlay）

struct RoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .systemBlue
        picker.activeTintColor = .systemBlue
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
