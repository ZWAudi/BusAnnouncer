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
        .alert("提示", isPresented: Binding(
            get: { store.saveError != nil || engine.lastError != nil },
            set: { if !$0 { store.saveError = nil; engine.lastError = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(store.saveError ?? engine.lastError ?? "")
        }
    }
}

// MARK: - 驾驶主页（大字大按钮，行车中好点）

struct DriveView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var engine: AudioEngine
    @EnvironmentObject private var locationManager: LocationManager
    @Binding var selectedTab: Int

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
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.configureSession()
            if locationManager.authorizationStatus == .notDetermined {
                locationManager.requestWhenInUse()
            }
            locationManager.start()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }

    // MARK: 顶部状态：输出设备 / 定位 / 速度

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
            }
            Spacer()
            RoutePickerView()
                .frame(width: 44, height: 44)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: 当前站 / 下一站 / 距离 / 速度

    private var stationCard: some View {
        VStack(spacing: 8) {
            Text("当前站（\(store.direction.title)）")
                .font(.subheadline.bold())
                .foregroundStyle(store.direction == .outbound ? Color.indigo : Color.orange)
            Text(store.currentStation?.name ?? "未设置站点")
                .font(.system(size: 44, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)

            HStack(spacing: 16) {
                Label("下一站：\(store.nextStation?.name ?? "—")", systemImage: "arrow.right.circle")
                Label(distanceToNextText, systemImage: "location.fill")
            }
            .font(.headline)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            HStack(spacing: 16) {
                Label(locationManager.statusText, systemImage: "location")
                if let speed = locationManager.speedKmh {
                    Label(String(format: "%.0f km/h", speed), systemImage: "speedometer")
                }
            }
            .font(.subheadline)
            .foregroundStyle(locationManager.isDenied ? Color.red : Color.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)

            if let error = locationManager.locationError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 18)
        .padding(.horizontal, 14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: 去程 / 返程切换（大按钮，行车中好点）

    private var directionButton: some View {
        let direction = store.direction
        let color: Color = direction == .outbound ? .indigo : .orange
        return Button {
            // 正在播报先停下再切换，切换本身不自动播放，避免打断/误播
            if engine.isPlaying {
                engine.stop()
            }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                store.toggleDirection()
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
                    Text(direction == .outbound
                         ? "正在用去程音频，站序按列表顺序"
                         : "正在用返程音频，站序自动反转")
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
    }

    private var distanceToNextText: String {
        guard let next = store.nextStation, let coordinate = next.coordinate,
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

    private var emptyStationsCard: some View {
        VStack(spacing: 10) {
            Text("还没有站点，现在点下面两个按钮会播放全局默认播报。")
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

    // MARK: 两个超大播报按钮

    private var announceButtons: some View {
        VStack(spacing: 14) {
            bigButton(kind: .arrival, color: .green, icon: "bus.fill")
            bigButton(kind: .departure, color: .blue, icon: "arrow.right.circle.fill")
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

    private func bigButton(kind: AnnouncementKind, color: Color, icon: String) -> some View {
        let tag: PlaybackTag = kind == .arrival ? .arrival : .departure
        let isThisPlaying = engine.isPlaying && engine.playingTag == tag
        return Button {
            if isThisPlaying {
                engine.stop()
            } else {
                play(kind: kind)
            }
        } label: {
            VStack(spacing: 8) {
                HStack(spacing: 12) {
                    Image(systemName: isThisPlaying ? "waveform" : icon)
                        .font(.system(size: 34, weight: .bold))
                    Text(isThisPlaying ? "播放中，点击停止" : kind.title)
                        .font(.system(size: 34, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                }
                if isThisPlaying {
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
            .background(color.opacity(isThisPlaying ? 0.75 : 1),
                        in: RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(.plain)
    }

    private func play(kind: AnnouncementKind) {
        let station = store.currentStation
        let payload = store.playbackPayload(station: station, kind: kind)
        let title = station.map { "\(store.direction.title) · \($0.name) · \(kind.title)" }
            ?? "\(store.direction.title) · \(kind.title)"
        engine.play(title: title,
                    tag: kind == .arrival ? .arrival : .departure,
                    audio: payload.audio,
                    spokenText: payload.spokenText,
                    fileURL: payload.fileURL,
                    speechRate: store.settings.speechRate)
    }

    // MARK: 上一站 / 下一站

    private var stationSwitchRow: some View {
        HStack(spacing: 14) {
            Button {
                store.moveCurrent(by: -1)
            } label: {
                Label("上一站", systemImage: "chevron.left")
                    .font(.title3.bold())
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
            }
            .buttonStyle(.bordered)
            .disabled(store.stations.isEmpty)

            Button {
                store.moveCurrent(by: 1)
            } label: {
                HStack {
                    Text("下一站")
                    Image(systemName: "chevron.right")
                }
                .font(.title3.bold())
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            }
            .buttonStyle(.bordered)
            .disabled(store.stations.isEmpty)
        }
    }

    // MARK: 自动播报开关

    private var autoAnnounceCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: Binding(
                get: { store.settings.autoAnnounceEnabled },
                set: { newValue in
                    store.settings.autoAnnounceEnabled = newValue
                    if newValue {
                        if locationManager.authorizationStatus == .notDetermined {
                            locationManager.requestWhenInUse()
                        }
                        locationManager.start()
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("定位自动播报")
                        .font(.title3.bold())
                    Text(store.settings.autoAnnounceEnabled
                         ? "已开启：进入站点范围自动播到站"
                         : "已关闭：只手动点按钮播报")
                        .font(.subheadline)
                        .foregroundStyle(store.settings.autoAnnounceEnabled ? Color.green : Color.secondary)
                }
            }
            .tint(.green)
            .scaleEffect(1.05, anchor: .leading)
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }

    // MARK: 定位权限提示

    @ViewBuilder
    private var permissionCard: some View {
        if locationManager.isDenied {
            VStack(alignment: .leading, spacing: 10) {
                Label("定位权限已关闭，自动播报和距离显示用不了。", systemImage: "location.slash.fill")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
                Text("请到 iPhone「设置 → 公交播报 → 位置」里改成「始终」或「使用 App 期间」。")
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
                Label("现在是「使用 App 期间」定位，切到后台或锁屏后自动播报可能停。", systemImage: "location.fill")
                    .font(.subheadline)
                Text("建议改成「始终允许」，放在车上锁屏也能自动播报。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Button("请求「始终允许」") {
                    locationManager.requestAlways()
                }
                .buttonStyle(.bordered)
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
