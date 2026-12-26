import SwiftUI
import MapKit
import CoreLocation
import UIKit

// MARK: - 站点列表

struct StationListView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var locationManager: LocationManager
    @State private var showingAdd = false
    @State private var pendingDeleteOffsets: IndexSet?

    var body: some View {
        Group {
            if store.stations.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 52))
                        .foregroundStyle(.secondary)
                    Text("还没有站点")
                        .font(.title3.bold())
                    Text("按去程行车顺序添加站点：设好地图位置，\n上传每站的出发、即将到达、到达音频。返程站序自动反转。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button {
                        showingAdd = true
                    } label: {
                        Label("添加第一个站点", systemImage: "plus.circle.fill")
                            .font(.headline)
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
            } else {
                List {
                    Section {
                        ForEach(store.stations) { station in
                            NavigationLink {
                                StationEditView(station: station, isNew: false)
                            } label: {
                                stationRow(station)
                            }
                        }
                        .onDelete { offsets in
                            // 左滑误删一个站（含六段音频配置）代价太大，先确认
                            pendingDeleteOffsets = offsets
                        }
                        .onMove { source, destination in
                            store.stations.move(fromOffsets: source, toOffset: destination)
                            store.settings.enRoute = false
                            store.cancelPendingTerminusSwitchIfInvalid()
                            store.resetAutoTracking()
                            refreshRegionMonitoring()
                        }
                    } footer: {
                        Text("这里按去程顺序排序编辑，返程站序自动反转，不用再排一遍。点「编辑」后可拖动或删除；左滑也能删除。")
                    }
                }
            }
        }
        .navigationTitle("站点")
        .confirmationDialog(
            "删除这个站点？它的位置和六段音频配置都会删掉。",
            isPresented: Binding(
                get: { pendingDeleteOffsets != nil },
                set: { if !$0 { pendingDeleteOffsets = nil } }),
            titleVisibility: .visible
        ) {
            Button("删除站点", role: .destructive) {
                if let offsets = pendingDeleteOffsets {
                    deleteStations(at: offsets)
                }
                pendingDeleteOffsets = nil
            }
            Button("取消", role: .cancel) { pendingDeleteOffsets = nil }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if !store.stations.isEmpty {
                    EditButton()
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showingAdd) {
            NavigationStack {
                StationEditView(station: Station(), isNew: true)
            }
        }
    }

    private func deleteStations(at offsets: IndexSet) {
        let removedIDs = offsets.map { store.stations[$0].id }
        store.stations.remove(atOffsets: offsets)
        if let currentID = store.settings.currentStationID,
           removedIDs.contains(currentID) {
            // 回到当前方向的始发站，而不是列表第一站
            store.settings.currentStationID = store.orderedStations.first?.id
        }
        // 删站后行车状态重新对齐：停靠中、清终点待切换、区域监控换目标
        store.settings.enRoute = false
        store.settings.lastArrivalAt = nil
        store.cancelPendingTerminusSwitchIfInvalid()
        store.resetAutoTracking()
        store.cleanupOrphanAudioFiles()
        refreshRegionMonitoring()
    }

    private func refreshRegionMonitoring() {
        locationManager.updateMonitoredRegion(
            station: store.nextStation,
            direction: store.direction,
            enabled: store.settings.autoAnnounceEnabled)
    }

    private func stationRow(_ station: Station) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(station.name.isEmpty ? "未命名站点" : station.name)
                    .font(.headline)
                if store.currentStation?.id == station.id {
                    badge(text: "当前站", color: .green)
                }
                if store.nextStation?.id == station.id {
                    badge(text: "下一站", color: .blue)
                }
            }
            if station.hasLocation || station.returnCoordinate != nil {
                Text((station.hasLocation && station.returnCoordinate != nil
                      ? "去程/返程位置已设"
                      : station.hasLocation
                          ? "位置已设（返程共用）"
                          : "只设了返程位置，去程还没设")
                     + " · 即将到达触发半径 \(Int(station.radius)) 米")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("未设位置，即将到达自动播报用不了")
                    .font(.subheadline.bold())
                    .foregroundStyle(.red)
            }
            Text("音频已上传 \(station.uploadedAudioCount)/6"
                 + (station.uploadedAudioCount < 6
                    ? "（去程/返程各：出发、即将到达、到达）" : "，齐了"))
                .font(.subheadline)
                .foregroundStyle(station.uploadedAudioCount == 6 ? Color.green : Color.orange)
        }
        .padding(.vertical, 4)
    }

    private func badge(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption.bold())
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
    }
}

// MARK: - 添加 / 编辑站点

struct StationEditView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Station
    private let isNew: Bool
    @State private var notice: String?

    init(station: Station, isNew: Bool) {
        _draft = State(initialValue: station)
        self.isNew = isNew
    }

    var body: some View {
        Form {
            Section("站名") {
                TextField("比如：嘉和路站", text: $draft.name)
                    .font(.title3)
            }

            locationSection(direction: .outbound)
            radiusSection
            outboundAudioSection
            locationSection(direction: .inbound)
            inboundAudioSection

            if !isNew {
                Section {
                    Button {
                        store.setCurrent(draft)
                        notice = "已设为当前站。这一页没保存的修改请再点右上角「保存」。"
                    } label: {
                        Label("设为当前站", systemImage: "checkmark.circle")
                    }
                }
            }
        }
        .navigationTitle(isNew ? "添加站点" : "编辑站点")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if isNew {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") { save() }
                    .bold()
            }
        }
        .alert("提示", isPresented: Binding(
            get: { notice != nil },
            set: { if !$0 { notice = nil } }
        )) {
            Button("知道了", role: .cancel) {}
        } message: {
            Text(notice ?? "")
        }
    }

    // MARK: 位置

    /// 去程/返程站点位置（返程站台常在马路对面，可单独选；半径两方向共用）。
    private func locationSection(direction: RouteDirection) -> some View {
        let isReturn = direction == .inbound
        let coordinate = isReturn ? draft.returnCoordinate : draft.coordinate
        return Section {
            if let coordinate {
                LabeledContent("位置", value: String(
                    format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
            } else if isReturn {
                Text("未单独设置时用去程位置；返程站台在马路对面时在这里单独选。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Text("未设位置，即将到达自动播报用不了。")
                    .font(.headline)
                    .foregroundStyle(.red)
            }
            Button {
                useCurrentLocation(direction: direction)
            } label: {
                Label("用当前位置", systemImage: "location.fill")
            }
            NavigationLink {
                MapPickerView(coordinate: coordinateBinding(direction: direction),
                              radius: draft.radius,
                              initialCenter: coordinate
                                  ?? draft.coordinate
                                  ?? locationManager.location?.coordinate)
                    .overlay(alignment: .top) {
                        Text("点一下地图放图钉，蓝圈是触发范围")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(.regularMaterial, in: Capsule())
                            .padding(.top, 12)
                    }
                    .navigationTitle(isReturn ? "返程地图选点" : "去程地图选点")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("在地图上选点", systemImage: "map")
            }
            if coordinate != nil {
                Button(role: .destructive) {
                    if isReturn {
                        draft.returnLatitude = nil
                        draft.returnLongitude = nil
                    } else {
                        draft.latitude = nil
                        draft.longitude = nil
                    }
                } label: {
                    Label(isReturn ? "清除返程位置（改用去程位置）" : "清除位置",
                          systemImage: "location.slash")
                }
            }
        } header: {
            Text(isReturn ? "返程站点位置" : "去程站点位置（即将到达/到站自动播报靠它）")
        } footer: {
            Text(isReturn
                 ? "返程站台和去程不在同一处（比如马路对面）时，在这里单独选，返程的即将到达/到站判定就按这个位置。触发半径和去程共用上面那个。"
                 : "车到站停车时点「用当前位置」最准。地图选点在国内可能有几十到几百米偏差，用地图选点时建议把触发半径设大一点，或到站后再用当前位置校准一次。")
        }
    }

    private var radiusSection: some View {
        Section {
            HStack {
                Text("触发半径")
                Spacer()
                Text("\(Int(draft.radius)) 米")
                    .foregroundStyle(.secondary)
            }
            Slider(value: $draft.radius, in: 50...1000, step: 10)
            radiusOverlapWarning
        } header: {
            Text("即将到达自动播报范围")
        } footer: {
            Text("车进入这个范围就自动播「即将到达」音频，真正到达停稳后再播「到达」音频（终点停车也播「到达」）。默认 300 米是提前量；站距近就调小，车速快、站距远可以调大。")
        }
    }

    @ViewBuilder
    private var radiusOverlapWarning: some View {
        if let neighbor = nearestNeighborDistance, draft.radius * 2 > neighbor {
            let neighborMeters = Int(neighbor.rounded())
            let suggested = max(50, Int(neighbor / 2))
            Text("注意：触发半径偏大，和相邻站距离只有约 \(neighborMeters) 米，范围重叠可能刚发车就误报到站。建议半径小于 \(suggested) 米。")
                .font(.subheadline.bold())
                .foregroundStyle(.orange)
        }
    }

    // MARK: 音频（六处上传：去程/返程各三种，分组标注清楚）

    private var outboundAudioSection: some View {
        Section {
            stationAudioLink(
                title: "去程·出发（从本站出发时播，报下一站）",
                audio: Binding(get: { draft.departureAudio },
                               set: { draft.departureAudio = $0 }))
            stationAudioLink(
                title: "去程·即将到达（进入触发范围自动播）",
                audio: Binding(get: { draft.approachingAudio },
                               set: { draft.approachingAudio = $0 }))
            stationAudioLink(
                title: "去程·到达（停稳或手动点到站播）",
                audio: Binding(get: { draft.arrivalAudio },
                               set: { draft.arrivalAudio = $0 }))
            if isOutboundTerminus {
                Text("本站是去程终点站：进入范围先播「即将到达」，停车停稳后播「到达」，播完自动切换返程。")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("去程音频（上传文件）")
        } footer: {
            Text("每站三种音频：出发、即将到达、到达，各播各的时机。即将到达和到达哪种没上传会自动用另一种代替；一段都没上传的播报时会提示，不会出声。")
        }
    }

    private var inboundAudioSection: some View {
        Section {
            stationAudioLink(
                title: "返程·出发（从本站出发时播，报下一站）",
                audio: Binding(get: { draft.returnDepartureAudio },
                               set: { draft.returnDepartureAudio = $0 }))
            stationAudioLink(
                title: "返程·即将到达（进入触发范围自动播）",
                audio: Binding(get: { draft.returnApproachingAudio },
                               set: { draft.returnApproachingAudio = $0 }))
            stationAudioLink(
                title: "返程·到达（停稳或手动点到站播）",
                audio: Binding(get: { draft.returnArrivalAudio },
                               set: { draft.returnArrivalAudio = $0 }))
            if isInboundTerminus {
                Text("本站是返程终点站：进入范围先播「即将到达」，停车停稳后播「到达」，播完自动切换去程。")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
            }
            Button {
                copyOutboundToInbound()
            } label: {
                Label("把去程音频复制到返程", systemImage: "doc.on.doc")
            }
            .disabled(!hasAnyOutboundAudio)
        } header: {
            Text("返程音频（上传文件）")
        } footer: {
            Text("返程站序自动反转，这一组是返程时播的。三种音频两方向常一样，可以先一键复制过来，再单独替换不一样的；复制只复制音频，不会动返程位置。复制后记得点右上角「保存」。")
        }
    }

    private var hasAnyOutboundAudio: Bool {
        let all: [AnnouncementAudio?] = [draft.departureAudio, draft.approachingAudio,
                                          draft.arrivalAudio]
        return all.contains { $0?.isSet == true }
    }

    /// 一处音频的编辑入口（拆出来减轻 Form 的类型检查负担）。
    private func stationAudioLink(title: String,
                                  audio: Binding<AnnouncementAudio?>) -> some View {
        NavigationLink {
            AudioEditorView(title: title, audio: audio)
        } label: {
            audioRow(title: title, audio: audio.wrappedValue)
        }
    }

    private func audioRow(title: String, audio: AnnouncementAudio?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            if let audio, audio.isSet {
                Text("已上传：\(audio.displayName)")
                    .font(.subheadline)
                    .foregroundStyle(.green)
                    .lineLimit(1)
            } else {
                Text("未上传")
                    .font(.subheadline.bold())
                    .foregroundStyle(.orange)
            }
        }
    }

    /// 本站是不是去程最后一站（终点）。新站点保存后会排在最后，也算。
    private var isOutboundTerminus: Bool {
        if isNew { return true }
        return store.stations.last?.id == draft.id
    }

    /// 本站是不是返程最后一站（列表第一站，返程走回来时的终点）。
    private var isInboundTerminus: Bool {
        if isNew { return store.stations.isEmpty }
        return store.stations.first?.id == draft.id
    }

    /// 与相邻站（列表前后站）的距离，半径重叠警告用；没位置返回 nil。
    /// 去程、返程位置都算（返程未单独设时回退去程），取最近的一个。
    private var nearestNeighborDistance: Double? {
        var neighbors: [Station] = []
        if isNew {
            if let last = store.stations.last { neighbors.append(last) }
        } else if let idx = store.stations.firstIndex(where: { $0.id == draft.id }) {
            if idx > 0 { neighbors.append(store.stations[idx - 1]) }
            if idx + 1 < store.stations.count { neighbors.append(store.stations[idx + 1]) }
        }
        var distances: [Double] = []
        for direction in [RouteDirection.outbound, RouteDirection.inbound] {
            guard let coordinate = draft.coordinate(direction: direction) else { continue }
            let here = CLLocation(latitude: coordinate.latitude,
                                  longitude: coordinate.longitude)
            for station in neighbors {
                if let other = station.coordinate(direction: direction) {
                    distances.append(here.distance(
                        from: CLLocation(latitude: other.latitude,
                                         longitude: other.longitude)))
                }
            }
        }
        return distances.min()
    }

    private func copyOutboundToInbound() {
        var copied: [String] = []
        if let departure = draft.departureAudio, departure.isSet {
            draft.returnDepartureAudio = departure
            copied.append("出发")
        }
        if let approaching = draft.approachingAudio, approaching.isSet {
            draft.returnApproachingAudio = approaching
            copied.append("即将到达")
        }
        if let arrival = draft.arrivalAudio, arrival.isSet {
            draft.returnArrivalAudio = arrival
            copied.append("到达")
        }
        notice = copied.isEmpty
            ? "去程还没有上传音频，先上传再复制。"
            : "已把去程\(copied.joined(separator: "、"))音频复制到返程，点右上角「保存」生效。"
    }

    private func coordinateBinding(direction: RouteDirection) -> Binding<CLLocationCoordinate2D?> {
        Binding(
            get: {
                direction == .inbound ? draft.returnCoordinate : draft.coordinate
            },
            set: { newValue in
                if direction == .inbound {
                    draft.returnLatitude = newValue?.latitude
                    draft.returnLongitude = newValue?.longitude
                } else {
                    draft.latitude = newValue?.latitude
                    draft.longitude = newValue?.longitude
                }
            }
        )
    }

    private func useCurrentLocation(direction: RouteDirection) {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUse()
        }
        locationManager.start()
        guard let location = locationManager.location else {
            notice = locationManager.isDenied
                ? "定位权限已关闭，用不了当前位置。请到系统设置里打开定位，或在地图上选点。"
                : "还没拿到定位，等几秒再点一次，或在地图上选点。"
            return
        }
        if abs(location.timestamp.timeIntervalSinceNow) > 30
            || location.horizontalAccuracy < 0 || location.horizontalAccuracy > 100 {
            notice = "当前定位不够准（可能刚打开 App 或在室内），等定位稳定后再点，或在地图上选点。"
            return
        }
        if direction == .inbound {
            draft.returnLatitude = location.coordinate.latitude
            draft.returnLongitude = location.coordinate.longitude
            notice = "已把当前位置设为返程站点位置，点右上角「保存」生效。"
        } else {
            draft.latitude = location.coordinate.latitude
            draft.longitude = location.coordinate.longitude
            notice = "已把当前位置设为去程站点位置，点右上角「保存」生效。"
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.name.isEmpty else {
            notice = "请先填站名。"
            return
        }
        if isNew {
            store.stations.append(draft)
            if store.settings.currentStationID == nil {
                store.settings.currentStationID = draft.id
            }
        } else if let idx = store.stations.firstIndex(where: { $0.id == draft.id }) {
            store.stations[idx] = draft
        } else {
            // 编辑期间这站被删了，不能静默丢掉这次编辑
            notice = "这个站点已经被删除，这次修改没有保存。"
            return
        }
        store.cancelPendingTerminusSwitchIfInvalid()
        store.resetAutoTracking()
        // 替换/删除后留下的旧音频文件及时清掉，不等下次启动
        store.cleanupOrphanAudioFiles()
        locationManager.updateMonitoredRegion(
            station: store.nextStation,
            direction: store.direction,
            enabled: store.settings.autoAnnounceEnabled)
        dismiss()
    }
}

// MARK: - 地图选点（点按放图钉 + 半径圈）

struct MapPickerView: UIViewRepresentable {
    @Binding var coordinate: CLLocationCoordinate2D?
    var radius: Double
    var initialCenter: CLLocationCoordinate2D?

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> MKMapView {
        let mapView = MKMapView()
        mapView.delegate = context.coordinator
        mapView.showsUserLocation = true
        let tap = UITapGestureRecognizer(target: context.coordinator,
                                         action: #selector(Coordinator.handleTap(_:)))
        mapView.addGestureRecognizer(tap)

        let center = coordinate ?? initialCenter
            ?? CLLocationCoordinate2D(latitude: 39.9042, longitude: 116.4074)
        let spanMeters = max(radius * 6, 800)
        mapView.setRegion(
            MKCoordinateRegion(center: center,
                               latitudinalMeters: spanMeters,
                               longitudinalMeters: spanMeters),
            animated: false
        )
        context.coordinator.mapView = mapView
        context.coordinator.syncAnnotation()
        return mapView
    }

    func updateUIView(_ uiView: MKMapView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncAnnotation()
    }

    final class Coordinator: NSObject, MKMapViewDelegate {
        var parent: MapPickerView
        weak var mapView: MKMapView?
        private var annotation: MKPointAnnotation?
        private var circle: MKCircle?

        init(parent: MapPickerView) {
            self.parent = parent
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard let mapView else { return }
            let point = gesture.location(in: mapView)
            parent.coordinate = mapView.convert(point, toCoordinateFrom: mapView)
            syncAnnotation()
        }

        private var syncedCoordinate: CLLocationCoordinate2D?
        private var syncedRadius: Double = 0

        func syncAnnotation() {
            guard let mapView else { return }
            // 坐标和半径没变就不要反复拆标注/半径圈（updateUIView 会频繁调用）
            if let coordinate = parent.coordinate, let synced = syncedCoordinate,
               abs(coordinate.latitude - synced.latitude) < 0.0000001,
               abs(coordinate.longitude - synced.longitude) < 0.0000001,
               abs(parent.radius - syncedRadius) < 0.5,
               annotation != nil {
                return
            }
            if let annotation { mapView.removeAnnotation(annotation) }
            if let circle { mapView.removeOverlay(circle) }
            annotation = nil
            circle = nil
            syncedCoordinate = parent.coordinate
            syncedRadius = parent.radius
            guard let coordinate = parent.coordinate else { return }
            let newAnnotation = MKPointAnnotation()
            newAnnotation.coordinate = coordinate
            newAnnotation.title = "站点位置"
            mapView.addAnnotation(newAnnotation)
            annotation = newAnnotation
            let newCircle = MKCircle(center: coordinate, radius: parent.radius)
            mapView.addOverlay(newCircle)
            circle = newCircle
        }

        func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
            guard let circle = overlay as? MKCircle else {
                return MKOverlayRenderer(overlay: overlay)
            }
            let renderer = MKCircleRenderer(circle: circle)
            renderer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15)
            renderer.strokeColor = UIColor.systemBlue.withAlphaComponent(0.6)
            renderer.lineWidth = 2
            return renderer
        }
    }
}
