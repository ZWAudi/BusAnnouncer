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
        // 每次定位更新都判定一次是否进站/离站，自动播报
        locationManager.onUpdate = { [weak store, weak engine] location in
            guard let store, let engine else { return }
            evaluateAutoAnnouncement(location: location, store: store, engine: engine)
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
