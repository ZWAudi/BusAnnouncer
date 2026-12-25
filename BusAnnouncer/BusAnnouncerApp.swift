import SwiftUI

@main
struct BusAnnouncerApp: App {
    @StateObject private var store: Store
    @StateObject private var engine: AudioEngine
    @StateObject private var locationManager: LocationManager

    init() {
        let store = Store()
        let engine = AudioEngine()
        let locationManager = LocationManager()

        // 双保险之一：持续定位判定。推进到新站后把区域监控换成新的下一站。
        locationManager.onUpdate = { [weak store, weak engine, weak locationManager] location in
            guard let store, let engine else { return }
            let targetBefore = store.nextStation?.id
            let advanced = store.evaluateLocation(location, engine: engine)
            // 推进到新站或终点自动切换方向后，区域监控都要换成新的下一站
            if advanced || store.nextStation?.id != targetBefore {
                locationManager?.updateMonitoredRegion(
                    station: store.nextStation,
                    direction: store.direction,
                    enabled: store.settings.autoAnnounceEnabled)
            }
        }
        // 双保险之二：区域监控进入事件（锁屏/后台也能唤醒）。
        locationManager.onRegionEnter = { [weak store, weak engine, weak locationManager] stationID in
            guard let store, let engine else { return }
            let advanced = store.evaluateRegionEntry(stationID: stationID, engine: engine)
            if advanced {
                locationManager?.updateMonitoredRegion(
                    station: store.nextStation,
                    direction: store.direction,
                    enabled: store.settings.autoAnnounceEnabled)
            }
        }
        locationManager.onRegionExit = { [weak store] stationID in
            store?.noteRegionExit(stationID: stationID)
        }
        // 终点到达音频播完后，再判定一次是否自动切换方向。
        engine.onPlaybackFinished = { [weak store, weak engine, weak locationManager] in
            guard let store, let engine else { return }
            store.notePlaybackFinished(engine: engine)
            locationManager?.updateMonitoredRegion(
                station: store.nextStation,
                direction: store.direction,
                enabled: store.settings.autoAnnounceEnabled)
        }

        _store = StateObject(wrappedValue: store)
        _engine = StateObject(wrappedValue: engine)
        _locationManager = StateObject(wrappedValue: locationManager)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
                .environmentObject(engine)
                .environmentObject(locationManager)
        }
    }
}
