import SwiftUI
import MapKit
import CoreLocation

// MARK: - 站点列表

struct StationListView: View {
    @EnvironmentObject private var store: Store
    @State private var showingAdd = false

    var body: some View {
        Group {
            if store.stations.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 52))
                        .foregroundStyle(.secondary)
                    Text("还没有站点")
                        .font(.title3.bold())
                    Text("添加站点后，可以给每站设置去程/返程专属播报音频，\n开启定位自动播报后，进站会自动播。")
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
                            let removedIDs = offsets.map { store.stations[$0].id }
                            store.stations.remove(atOffsets: offsets)
                            if let currentID = store.settings.currentStationID,
                               removedIDs.contains(currentID) {
                                store.settings.currentStationID = store.stations.first?.id
                            }
                        }
                        .onMove { source, destination in
                            store.stations.move(fromOffsets: source, toOffset: destination)
                        }
                    } footer: {
                        Text("这里按去程顺序排序编辑，返程站序自动反转，不用再排一遍。点「编辑」后可拖动或删除；左滑也能删除。")
                    }
                }
            }
        }
        .navigationTitle("站点")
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

    private func stationRow(_ station: Station) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(station.name.isEmpty ? "未命名站点" : station.name)
                        .font(.headline)
                    if store.currentStation?.id == station.id {
                        Text("当前站")
                            .font(.caption.bold())
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.18), in: Capsule())
                            .foregroundStyle(.green)
                    }
                }
                Text(station.hasLocation
                     ? "触发半径 \(Int(station.radius)) 米"
                     : "未设置位置（只能手动播报）")
                    .font(.subheadline)
                    .foregroundStyle(station.hasLocation ? .secondary : .orange)
                HStack(spacing: 6) {
                    audioBadge(title: "去程到站", audio: station.arrivalAudio)
                    audioBadge(title: "去程发车", audio: station.departureAudio)
                }
                HStack(spacing: 6) {
                    audioBadge(title: "返程到站", audio: station.returnArrivalAudio)
                    audioBadge(title: "返程发车", audio: station.returnDepartureAudio)
                }
            }
            Spacer()
            Toggle("", isOn: Binding(
                get: { station.isEnabled },
                set: { newValue in
                    if let idx = store.stations.firstIndex(where: { $0.id == station.id }) {
                        store.stations[idx].isEnabled = newValue
                    }
                }
            ))
            .labelsHidden()
            .tint(.green)
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }

    private func audioBadge(title: String, audio: AnnouncementAudio?) -> some View {
        Text(audio == nil ? "\(title)：默认" : "\(title)：专属")
            .font(.caption)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background((audio == nil ? Color.gray : Color.blue).opacity(0.15), in: Capsule())
            .foregroundStyle(audio == nil ? .secondary : .blue)
    }
}

// MARK: - 添加 / 编辑站点

struct StationEditView: View {
    @EnvironmentObject private var store: Store
    @EnvironmentObject private var locationManager: LocationManager
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Station
    private let isNew: Bool
    @State private var showNameAlert = false

    init(station: Station, isNew: Bool) {
        _draft = State(initialValue: station)
        self.isNew = isNew
    }

    var body: some View {
        Form {
            Section("站名") {
                TextField("比如：火车站", text: $draft.name)
                    .font(.title3)
                Toggle("启用这个站点（自动播报）", isOn: $draft.isEnabled)
                    .tint(.green)
            }

            Section {
                if let coordinate = draft.coordinate {
                    LabeledContent("位置", value: String(
                        format: "%.5f, %.5f", coordinate.latitude, coordinate.longitude))
                } else {
                    Text("还没有设置位置，自动播报不会触发这个站。")
                        .foregroundStyle(.orange)
                }
                Button {
                    useCurrentLocation()
                } label: {
                    Label("用当前位置", systemImage: "location.fill")
                }
                NavigationLink {
                    MapPickerView(coordinate: coordinateBinding,
                                  radius: draft.radius,
                                  initialCenter: locationManager.location?.coordinate)
                        .overlay(alignment: .top) {
                            Text("点一下地图放图钉，蓝圈是触发范围")
                                .font(.subheadline.bold())
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(.regularMaterial, in: Capsule())
                                .padding(.top, 12)
                        }
                        .navigationTitle("地图选点")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    Label("在地图上选点", systemImage: "map")
                }
                if draft.hasLocation {
                    Button(role: .destructive) {
                        draft.latitude = nil
                        draft.longitude = nil
                    } label: {
                        Label("清除位置", systemImage: "location.slash")
                    }
                }
            } header: {
                Text("站点位置")
            } footer: {
                Text("到站停车的位置最准。也可以在地图上点一下放图钉，蓝圈就是触发范围。")
            }

            Section {
                HStack {
                    Text("触发半径")
                    Spacer()
                    Text("\(Int(draft.radius)) 米")
                        .foregroundStyle(.secondary)
                }
                Slider(value: $draft.radius, in: 50...1000, step: 10)
            } header: {
                Text("自动播报范围")
            } footer: {
                Text("车进入这个范围就自动播到站。站距近就调小一点，站距远可以调大。")
            }

            Section {
                NavigationLink {
                    AudioEditorView(
                        title: "去程到站音频",
                        audio: Binding(get: { draft.arrivalAudio },
                                       set: { draft.arrivalAudio = $0 }),
                        defaultTemplate: AnnouncementKind.arrival.defaultTemplate,
                        previewStationName: draft.name.isEmpty ? "本站" : draft.name,
                        previewNextName: nextStationName(direction: .outbound),
                        clearTitle: "清除专属音频（改用去程全局默认）"
                    )
                } label: {
                    audioRow(title: "去程到站音频", audio: draft.arrivalAudio)
                }
                NavigationLink {
                    AudioEditorView(
                        title: "去程发车音频",
                        audio: Binding(get: { draft.departureAudio },
                                       set: { draft.departureAudio = $0 }),
                        defaultTemplate: AnnouncementKind.departure.defaultTemplate,
                        previewStationName: draft.name.isEmpty ? "本站" : draft.name,
                        previewNextName: nextStationName(direction: .outbound),
                        clearTitle: "清除专属音频（改用去程全局默认）"
                    )
                } label: {
                    audioRow(title: "去程发车音频", audio: draft.departureAudio)
                }
            } header: {
                Text("去程音频")
            } footer: {
                Text("不设置就用「设置」里的去程全局默认音频。每处都可以导入文件、录音或输入文字朗读。")
            }

            Section {
                NavigationLink {
                    AudioEditorView(
                        title: "返程到站音频",
                        audio: Binding(get: { draft.returnArrivalAudio },
                                       set: { draft.returnArrivalAudio = $0 }),
                        defaultTemplate: AnnouncementKind.arrival.defaultTemplate,
                        previewStationName: draft.name.isEmpty ? "本站" : draft.name,
                        previewNextName: nextStationName(direction: .inbound),
                        clearTitle: "清除专属音频（改用返程全局默认）"
                    )
                } label: {
                    audioRow(title: "返程到站音频", audio: draft.returnArrivalAudio)
                }
                NavigationLink {
                    AudioEditorView(
                        title: "返程发车音频",
                        audio: Binding(get: { draft.returnDepartureAudio },
                                       set: { draft.returnDepartureAudio = $0 }),
                        defaultTemplate: AnnouncementKind.departure.defaultTemplate,
                        previewStationName: draft.name.isEmpty ? "本站" : draft.name,
                        previewNextName: nextStationName(direction: .inbound),
                        clearTitle: "清除专属音频（改用返程全局默认）"
                    )
                } label: {
                    audioRow(title: "返程发车音频", audio: draft.returnDepartureAudio)
                }
            } header: {
                Text("返程音频")
            } footer: {
                Text("返程时站序自动反转，这一组是返程经过本站时播的。不设置就用「设置」里的返程全局默认音频。")
            }

            if !isNew {
                Section {
                    Button {
                        store.setCurrent(draft)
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
        .alert("请先填站名", isPresented: $showNameAlert) {
            Button("知道了", role: .cancel) {}
        }
    }

    private var coordinateBinding: Binding<CLLocationCoordinate2D?> {
        Binding(
            get: { draft.coordinate },
            set: { newValue in
                draft.latitude = newValue?.latitude
                draft.longitude = newValue?.longitude
            }
        )
    }

    /// 试听文案里 {下一站} 的预览名，按对应方向的下一站。
    private func nextStationName(direction: RouteDirection) -> String {
        store.stationAfter(draft, direction: direction)?.name ?? "终点站"
    }

    private func audioRow(title: String, audio: AnnouncementAudio?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
            Text(audio?.summary ?? "使用全局默认")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    private func useCurrentLocation() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUse()
        }
        locationManager.start()
        if let coordinate = locationManager.location?.coordinate {
            draft.latitude = coordinate.latitude
            draft.longitude = coordinate.longitude
        }
    }

    private func save() {
        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.name.isEmpty else {
            showNameAlert = true
            return
        }
        if isNew {
            store.stations.append(draft)
            if store.settings.currentStationID == nil {
                store.settings.currentStationID = draft.id
            }
        } else if let idx = store.stations.firstIndex(where: { $0.id == draft.id }) {
            store.stations[idx] = draft
        }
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

        func syncAnnotation() {
            guard let mapView else { return }
            if let annotation { mapView.removeAnnotation(annotation) }
            if let circle { mapView.removeOverlay(circle) }
            annotation = nil
            circle = nil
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
