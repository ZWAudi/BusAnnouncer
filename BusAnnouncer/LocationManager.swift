import Combine
import Foundation
import CoreLocation

/// 定位：持续定位 + 区域监控双保险，服务「即将到达/到站自动播报」。
/// - 持续定位：导航级精度、不设距离过滤、系统不自动暂停，车载场景尽量不断流。
/// - 区域监控：只监控下一站一个 CLCircularRegion，锁屏/后台进入范围也能唤醒 App。
/// 后台定位需要「始终允许」权限 + Info.plist 的 location 后台模式（已配置）。
/// App 被司机手动划掉后系统不会再唤醒，自动播报无法工作（界面里已说明）。
final class LocationManager: NSObject, ObservableObject {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus = .notDetermined
    @Published private(set) var location: CLLocation?
    @Published private(set) var speedKmh: Double?
    @Published private(set) var locationError: String?

    /// 每次拿到精度合格的新定位时回调（主线程），由 App 入口接到自动播报判定。
    /// 精度差于 200 米的定位点只更新界面显示，不进触发判定。
    var onUpdate: ((CLLocation) -> Void)?
    /// 进入下一站监控区域时回调（站点 id）。
    var onRegionEnter: ((UUID) -> Void)?
    /// 离开下一站监控区域时回调（站点 id），用于防误报的「曾离开过」判定。
    var onRegionExit: ((UUID) -> Void)?

    private let manager = CLLocationManager()
    /// 当前希望监控的目标站（下一站）和自动播报开关，权限变化时据此重新挂监控。
    private var desiredRegionStation: Station?
    private var desiredRegionDirection: RouteDirection = .outbound
    private var desiredRegionEnabled = false
    /// 上一个已处理定位点的时间，丢弃乱序/重复点，停留时长才算得准。
    private var lastProcessedTimestamp: Date?

    override init() {
        super.init()
        authorizationStatus = manager.authorizationStatus
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = kCLDistanceFilterNone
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

    /// 权限档位短文案，驾驶页自动播报状态区显示用。
    var permissionText: String {
        switch authorizationStatus {
        case .authorizedAlways: return "始终允许"
        case .authorizedWhenInUse: return "使用 App 期间"
        case .denied, .restricted: return "已关闭"
        case .notDetermined: return "未开启"
        @unknown default: return "未知"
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
        applyRegionMonitoring()
    }

    func stop() {
        manager.stopUpdatingLocation()
    }

    private func applyBackgroundSetting() {
        // 只有「始终允许」时才开后台定位，避免系统拦截
        manager.allowsBackgroundLocationUpdates = authorizationStatus == .authorizedAlways
        manager.showsBackgroundLocationIndicator = authorizationStatus == .authorizedAlways
    }

    // MARK: 区域监控（只盯下一站）

    /// 目标站或开关变化时调用：把监控区域换成新的下一站。
    /// identifier 用站点 id，回调时据此确认进的是不是当前目标站。
    func updateMonitoredRegion(station: Station?,
                               direction: RouteDirection = .outbound,
                               enabled: Bool) {
        desiredRegionStation = station
        desiredRegionDirection = direction
        desiredRegionEnabled = enabled
        applyRegionMonitoring()
    }

    private func applyRegionMonitoring() {
        guard desiredRegionEnabled, isAuthorized,
              CLLocationManager.isMonitoringAvailable(for: CLCircularRegion.self),
              let station = desiredRegionStation,
              let coordinate = station.coordinate(direction: desiredRegionDirection) else {
            for region in manager.monitoredRegions {
                manager.stopMonitoring(for: region)
            }
            return
        }
        // 区域半径不能超过系统上限，站点半径最大 1000 米，这里再兜底夹一次
        let radius = min(station.radius, manager.maximumRegionMonitoringDistance)
        // 幂等：监控目标没变就不要反复拆了重挂。重挂会反复触发
        // requestState/进入事件，也浪费系统区域监控名额。
        let existing = manager.monitoredRegions.compactMap { $0 as? CLCircularRegion }
        if existing.count == 1, let current = existing.first,
           current.identifier == station.id.uuidString,
           abs(current.radius - radius) < 0.5,
           abs(current.center.latitude - coordinate.latitude) < 0.000001,
           abs(current.center.longitude - coordinate.longitude) < 0.000001 {
            return
        }
        for region in manager.monitoredRegions {
            manager.stopMonitoring(for: region)
        }
        let region = CLCircularRegion(center: coordinate,
                                      radius: radius,
                                      identifier: station.id.uuidString)
        region.notifyOnEntry = true
        region.notifyOnExit = true
        manager.startMonitoring(for: region)
        // 立刻问一次当前在不在区域内，避免刚挂监控时车已在范围内却收不到进入事件
        manager.requestState(for: region)
    }
}

extension LocationManager: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorizationStatus = manager.authorizationStatus
        applyBackgroundSetting()
        if isAuthorized {
            locationError = nil
            start()
        } else {
            // 权限被关后清掉旧定位，避免界面还显示过期距离/车速
            location = nil
            speedKmh = nil
            lastProcessedTimestamp = nil
            applyRegionMonitoring()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 后台/锁屏时系统会攒一批定位点一次送来：逐个按时间顺序处理，
        // 只取最后一个会漏掉中间的距离变化和停留过程。
        let ordered = locations.sorted { $0.timestamp < $1.timestamp }
        for point in ordered {
            // 丢弃明显过期、无效或乱序的定位点
            guard abs(point.timestamp.timeIntervalSinceNow) <= 30 else { continue }
            guard point.horizontalAccuracy >= 0 else { continue }
            if let last = lastProcessedTimestamp, point.timestamp <= last { continue }
            lastProcessedTimestamp = point.timestamp
            location = point
            let speedReliable = point.speed >= 0
                && point.speedAccuracy >= 0 && point.speedAccuracy <= 10
            speedKmh = speedReliable ? point.speed * 3.6 : nil
            locationError = nil
            // 精度太差的点不用于触发判定（隧道口漂移容易误报），只显示
            guard point.horizontalAccuracy <= 200 else { continue }
            onUpdate?(point)
        }
    }

    func locationManager(_ manager: CLLocationManager, didEnterRegion region: CLRegion) {
        guard let id = UUID(uuidString: region.identifier) else { return }
        onRegionEnter?(id)
    }

    func locationManager(_ manager: CLLocationManager, didExitRegion region: CLRegion) {
        guard let id = UUID(uuidString: region.identifier) else { return }
        onRegionExit?(id)
    }

    func locationManager(_ manager: CLLocationManager,
                         didDetermineState state: CLRegionState,
                         for region: CLRegion) {
        // requestState 的结果：已经在区域内时等同一次进入事件，走同一套防误报判定
        guard let id = UUID(uuidString: region.identifier) else { return }
        if state == .inside {
            onRegionEnter?(id)
        } else if state == .outside {
            // 挂监控时车在范围外，也算「曾离开过」，之后进入可以触发
            onRegionExit?(id)
        }
    }

    func locationManager(_ manager: CLLocationManager,
                         monitoringDidFailFor region: CLRegion?,
                         withError error: Error) {
        // 区域监控失败不弹窗：持续定位判定还在，只在状态区留一行小字
        let message = "区域监控没挂上，仍靠持续定位判定即将到达。"
        if locationError != message {
            locationError = message
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .locationUnknown {
            return // 暂时拿不到信号，继续等下一次，不打扰驾驶
        }
        let message = "定位失败：\(error.localizedDescription)"
        if locationError != message {
            locationError = message
        }
    }
}
