import Combine
import Foundation
import CoreLocation

/// 持续定位：驾驶页显示速度/距离，自动播报靠每次定位更新判定是否进站。
/// 后台定位需要「始终允许」权限 + Info.plist 的 location 后台模式（已配置）。
final class LocationManager: NSObject, ObservableObject {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var location: CLLocation?
    @Published private(set) var speedKmh: Double?
    @Published private(set) var locationError: String?

    /// 每次拿到新定位时回调（主线程），由 App 入口接到自动播报判定。
    var onUpdate: ((CLLocation) -> Void)?

    private let manager = CLLocationManager()

    override init() {
        super.init()
        authorizationStatus = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .automotiveNavigation
        applyBackgroundSetting()
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    var isDenied: Bool {
        authorizationStatus == .denied || authorizationStatus == .restricted
    }

    var statusText: String {
        switch authorizationStatus {
        case .notDetermined: return "定位未开启"
        case .restricted: return "定位被限制"
        case .denied: return "定位已关闭"
        case .authorizedWhenInUse: return location == nil ? "定位中…" : "定位正常（使用期间）"
        case .authorizedAlways: return location == nil ? "定位中…" : "定位正常（始终允许）"
        @unknown default: return "定位状态未知"
        }
    }

    func requestWhenInUse() {
        manager.requestWhenInUseAuthorization()
    }

    /// 先有「使用期间」权限后，再请求升级为「始终允许」，这样切后台/锁屏也能自动播报。
    func requestAlways() {
        manager.requestAlwaysAuthorization()
    }

    func start() {
        guard isAuthorized else { return }
        applyBackgroundSetting()
        manager.startUpdatingLocation()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    private func applyBackgroundSetting() {
        // 只有「始终允许」时才开后台定位，避免系统拦截
        manager.allowsBackgroundLocationUpdates = authorizationStatus == .authorizedAlways
        manager.showsBackgroundLocationIndicator = authorizationStatus == .authorizedAlways
    }
}

extension LocationManager: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        applyBackgroundSetting()
        if isAuthorized {
            locationError = nil
            start()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        // 过滤明显过期的缓存定位
        guard abs(latest.timestamp.timeIntervalSinceNow) < 30 else { return }
        location = latest
        speedKmh = latest.speed >= 0 ? latest.speed * 3.6 : nil
        locationError = nil
        onUpdate?(latest)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .locationUnknown {
            return // 暂时拿不到信号，继续等下一次，不打扰驾驶
        }
        locationError = "定位失败：\(error.localizedDescription)"
    }
}
