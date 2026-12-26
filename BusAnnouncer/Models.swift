import Combine
import Foundation
import CoreLocation
import UIKit
import SwiftUI
import AVFoundation
import CoreMedia
import UniformTypeIdentifiers

// MARK: - 播报类型

enum AnnouncementKind {
    case departure   // 出发：从本站出发时播，报下一站
    case approaching // 即将到达：进入下一站触发范围时自动播
    case arrival     // 到达：真正到站停稳（或手动点「到达」）时播，终点停车也播它

    var title: String {
        switch self {
        case .departure: return "出发"
        case .approaching: return "即将到达"
        case .arrival: return "到达"
        }
    }

    /// 这一段没上传时依次回退播哪一段：即将到达缺失用到达，
    /// 到达缺失用即将到达，不丢用户已上传的音频。
    var fallbackKinds: [AnnouncementKind] {
        switch self {
        case .departure: return [.departure]
        case .approaching: return [.approaching, .arrival]
        case .arrival: return [.arrival, .approaching]
        }
    }
}

// MARK: - 行车方向（去程 / 返程，两套音频、站序反转）

enum RouteDirection: String, Codable {
    case outbound   // 去程：按站点列表顺序走
    case inbound    // 返程：同一批站点，顺序自动反转，从终点往回走

    var title: String {
        switch self {
        case .outbound: return "去程"
        case .inbound: return "返程"
        }
    }

    var opposite: RouteDirection {
        self == .outbound ? .inbound : .outbound
    }

    var systemImage: String {
        switch self {
        case .outbound: return "arrow.right.circle.fill"
        case .inbound: return "arrow.uturn.backward.circle.fill"
        }
    }
}

// MARK: - 一处上传的音频（只保留用户上传的音频文件）

struct AnnouncementAudio: Codable, Equatable {
    var fileName: String     // 沙盒 Audio 目录里的文件名，空字符串 = 未上传
    var displayName: String  // 用户上传时的原始文件名，给司机看

    var isSet: Bool { !fileName.isEmpty }

    var summary: String {
        isSet ? displayName : "未上传"
    }

    init(fileName: String, displayName: String) {
        self.fileName = fileName
        self.displayName = displayName
    }

    enum CodingKeys: String, CodingKey {
        case kind, text, fileName, displayName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 旧版数据兼容：kind 不是 "file" 的旧配置没有可播的音频文件，
        // 迁移为未上传；kind == "file" 或无 kind 的按上传文件保留。
        let legacyKind = try c.decodeIfPresent(String.self, forKey: .kind)
        if let legacyKind, legacyKind != "file" {
            fileName = ""
            displayName = ""
        } else {
            let rawFileName = try c.decodeIfPresent(String.self, forKey: .fileName) ?? ""
            // 文件名只能是沙盒 Audio 目录里的单层文件名；带路径分隔符的
            // （导入的配置文件可能被改过）一律按未上传处理，防路径穿越。
            if rawFileName.contains("/") || rawFileName.contains("\\")
                || rawFileName == "." || rawFileName == ".." {
                fileName = ""
                displayName = ""
            } else {
                fileName = rawFileName
                displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? fileName
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(fileName, forKey: .fileName)
        try c.encode(displayName, forKey: .displayName)
    }
}

// MARK: - 站点

struct Station: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var latitude: Double?          // 去程站台位置
    var longitude: Double?
    var returnLatitude: Double?    // 返程站台位置（常在马路对面，可单独选；未设时用去程位置）
    var returnLongitude: Double?
    var radius: Double            // 即将到达触发半径（米），50–1000，默认 300
    var departureAudio: AnnouncementAudio?        // 去程·从本站出发时播（报下一站）
    var approachingAudio: AnnouncementAudio?      // 去程·即将到达本站（进入触发范围）时播
    var arrivalAudio: AnnouncementAudio?          // 去程·真正到达本站停稳时播（终点停车也播它）
    // 1.4 的终点到站字段只保留解码兼容：加载时若到达为空就迁作到达音频，
    // 之后清掉不再使用，界面也不再有这个入口。
    var terminusAudio: AnnouncementAudio?
    var returnDepartureAudio: AnnouncementAudio?  // 返程·从本站出发时播（报下一站）
    var returnApproachingAudio: AnnouncementAudio? // 返程·即将到达本站时播
    var returnArrivalAudio: AnnouncementAudio?    // 返程·真正到达本站停稳时播（终点停车也播它）
    var returnTerminusAudio: AnnouncementAudio?   // 同上，1.4 旧字段，仅解码迁移用

    init(id: UUID = UUID(),
         name: String = "",
         latitude: Double? = nil,
         longitude: Double? = nil,
         returnLatitude: Double? = nil,
         returnLongitude: Double? = nil,
         radius: Double = 300,
         departureAudio: AnnouncementAudio? = nil,
         approachingAudio: AnnouncementAudio? = nil,
         arrivalAudio: AnnouncementAudio? = nil,
         returnDepartureAudio: AnnouncementAudio? = nil,
         returnApproachingAudio: AnnouncementAudio? = nil,
         returnArrivalAudio: AnnouncementAudio? = nil) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.returnLatitude = returnLatitude
        self.returnLongitude = returnLongitude
        self.radius = radius
        self.departureAudio = departureAudio
        self.approachingAudio = approachingAudio
        self.arrivalAudio = arrivalAudio
        self.terminusAudio = nil
        self.returnDepartureAudio = returnDepartureAudio
        self.returnApproachingAudio = returnApproachingAudio
        self.returnArrivalAudio = returnArrivalAudio
        self.returnTerminusAudio = nil
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        // 返程位置旧数据没有，decodeIfPresent 给 nil，判定自动回退去程位置
        returnLatitude = try c.decodeIfPresent(Double.self, forKey: .returnLatitude)
        returnLongitude = try c.decodeIfPresent(Double.self, forKey: .returnLongitude)
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 300
        // 旧数据里多出的键（比如 1.0 的 isEnabled）直接忽略，不影响解码；
        // 即将到达键旧数据没有，decodeIfPresent 给 nil，
        // 播报时按回退链用到达音频，不丢已上传的音频。
        departureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .departureAudio)
        approachingAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .approachingAudio)
        arrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .arrivalAudio)
        terminusAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .terminusAudio)
        returnDepartureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnDepartureAudio)
        returnApproachingAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnApproachingAudio)
        returnArrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnArrivalAudio)
        returnTerminusAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnTerminusAudio)
        // 1.4 终点到站迁移：到达为空时把终点音频迁作到达音频，之后清掉旧字段。
        if arrivalAudio?.isSet != true, terminusAudio?.isSet == true {
            arrivalAudio = terminusAudio
        }
        terminusAudio = nil
        if returnArrivalAudio?.isSet != true, returnTerminusAudio?.isSet == true {
            returnArrivalAudio = returnTerminusAudio
        }
        returnTerminusAudio = nil
    }

    enum CodingKeys: String, CodingKey {
        case id, name, latitude, longitude, returnLatitude, returnLongitude, radius
        case departureAudio, approachingAudio, arrivalAudio, terminusAudio
        case returnDepartureAudio, returnApproachingAudio, returnArrivalAudio, returnTerminusAudio
    }

    /// 某个方向某种播报上传的音频，nil 或未上传都表示没设置。
    func audio(direction: RouteDirection, kind: AnnouncementKind) -> AnnouncementAudio? {
        let result: AnnouncementAudio?
        switch (direction, kind) {
        case (.outbound, .departure): result = departureAudio
        case (.outbound, .approaching): result = approachingAudio
        case (.outbound, .arrival): result = arrivalAudio
        case (.inbound, .departure): result = returnDepartureAudio
        case (.inbound, .approaching): result = returnApproachingAudio
        case (.inbound, .arrival): result = returnArrivalAudio
        }
        guard let result, result.isSet else { return nil }
        return result
    }

    /// 六处音频（去程/返程各三种：出发、即将到达、到达）已上传几处
    /// （站点列表显示完整度用）。
    var uploadedAudioCount: Int {
        let all: [AnnouncementAudio?] = [departureAudio, approachingAudio,
                                          arrivalAudio,
                                          returnDepartureAudio, returnApproachingAudio,
                                          returnArrivalAudio]
        return all.filter { $0?.isSet == true }.count
    }

    /// 全部六处音频（孤儿清理等遍历用）。
    var allAudios: [AnnouncementAudio?] {
        [departureAudio, approachingAudio, arrivalAudio,
         returnDepartureAudio, returnApproachingAudio, returnArrivalAudio]
    }

    /// 去程站台位置。
    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// 返程单独选的位置，未单独选时为 nil。
    var returnCoordinate: CLLocationCoordinate2D? {
        guard let returnLatitude, let returnLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: returnLatitude, longitude: returnLongitude)
    }

    /// 某方向判定用的位置：返程优先用返程单独位置，未设回退去程位置。
    func coordinate(direction: RouteDirection) -> CLLocationCoordinate2D? {
        direction == .inbound ? (returnCoordinate ?? coordinate) : coordinate
    }

    var hasLocation: Bool { coordinate != nil }

    func hasLocation(direction: RouteDirection) -> Bool {
        coordinate(direction: direction) != nil
    }

    /// 把迁移留下的空音频清成 nil，界面和逻辑都只认 nil = 未上传。
    /// 同时夹紧半径、校验坐标，导入的异常数据不让自动播报逻辑跑偏。
    mutating func sanitizeLegacyAudio() {
        if !radius.isFinite || radius <= 0 {
            radius = 300
        } else {
            radius = min(max(radius, 50), 1000)
        }
        if latitude == 0, longitude == 0 {
            // (0,0) 是大西洋里的空坐标，多半是异常数据，按未设位置处理
            latitude = nil
            longitude = nil
        }
        if let latitude, !(latitude.isFinite && (-90...90).contains(latitude)) {
            self.latitude = nil
            longitude = nil
        }
        if let longitude, !(longitude.isFinite && (-180...180).contains(longitude)) {
            latitude = nil
            self.longitude = nil
        }
        // 返程位置同样校验，异常就清掉、回退用去程位置
        if returnLatitude == 0, returnLongitude == 0 {
            returnLatitude = nil
            returnLongitude = nil
        }
        if let returnLatitude, !(returnLatitude.isFinite && (-90...90).contains(returnLatitude)) {
            self.returnLatitude = nil
            returnLongitude = nil
        }
        if let returnLongitude, !(returnLongitude.isFinite && (-180...180).contains(returnLongitude)) {
            returnLatitude = nil
            self.returnLongitude = nil
        }
        if departureAudio?.isSet != true { departureAudio = nil }
        if approachingAudio?.isSet != true { approachingAudio = nil }
        if arrivalAudio?.isSet != true { arrivalAudio = nil }
        // 1.4 终点旧字段兜底迁移（正常解码时已迁，这里防导入等其他路径漏掉）
        if arrivalAudio == nil, terminusAudio?.isSet == true {
            arrivalAudio = terminusAudio
        }
        terminusAudio = nil
        if returnDepartureAudio?.isSet != true { returnDepartureAudio = nil }
        if returnApproachingAudio?.isSet != true { returnApproachingAudio = nil }
        if returnArrivalAudio?.isSet != true { returnArrivalAudio = nil }
        if returnArrivalAudio == nil, returnTerminusAudio?.isSet == true {
            returnArrivalAudio = returnTerminusAudio
        }
        returnTerminusAudio = nil
    }
}

// MARK: - 全局设置（行车状态也存在这里，重启保持）

struct AppSettings: Codable, Equatable {
    var direction: RouteDirection   // 当前方向（去程/返程）
    var autoAnnounceEnabled: Bool   // 定位自动播报开关（即将到达/到站）
    var autoDepartureBroadcastEnabled: Bool  // 自动发车播报开关（检测起步自动播报下一站，默认开，与到站开关独立）
    var autoDirectionSwitchEnabled: Bool    // 到终点自动切换返程开关（默认开）
    var currentStationID: UUID?     // 当前站（车现在停靠/刚经过的站）
    var enRoute: Bool               // 是否已发车、正在前往下一站
    var lastArrivalAt: Date?        // 最近一次到站推进时间，自动发车冷却用

    init(direction: RouteDirection = .outbound,
         autoAnnounceEnabled: Bool = true,
         autoDepartureBroadcastEnabled: Bool = true,
         autoDirectionSwitchEnabled: Bool = true,
         currentStationID: UUID? = nil,
         enRoute: Bool = false,
         lastArrivalAt: Date? = nil) {
        self.direction = direction
        self.autoAnnounceEnabled = autoAnnounceEnabled
        self.autoDepartureBroadcastEnabled = autoDepartureBroadcastEnabled
        self.autoDirectionSwitchEnabled = autoDirectionSwitchEnabled
        self.currentStationID = currentStationID
        self.enRoute = enRoute
        self.lastArrivalAt = lastArrivalAt
    }

    enum CodingKeys: String, CodingKey {
        case direction, autoAnnounceEnabled, autoDepartureBroadcastEnabled, autoDirectionSwitchEnabled
        case currentStationID, enRoute, lastArrivalAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // 旧版数据里已删除功能的键直接忽略；
        // enRoute 是 1.1 新加的，旧数据没有时按「停靠中」处理。
        direction = try c.decodeIfPresent(RouteDirection.self, forKey: .direction) ?? .outbound
        autoAnnounceEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoAnnounceEnabled) ?? false
        // 自动发车播报是 1.1 新功能，旧数据没有这个键时默认开
        autoDepartureBroadcastEnabled = try c.decodeIfPresent(
            Bool.self, forKey: .autoDepartureBroadcastEnabled) ?? true
        autoDirectionSwitchEnabled = try c.decodeIfPresent(
            Bool.self, forKey: .autoDirectionSwitchEnabled) ?? true
        currentStationID = try c.decodeIfPresent(UUID.self, forKey: .currentStationID)
        enRoute = try c.decodeIfPresent(Bool.self, forKey: .enRoute) ?? false
        lastArrivalAt = try c.decodeIfPresent(Date.self, forKey: .lastArrivalAt)
    }
}

private struct PersistedData: Codable {
    var version: Int = 2
    var stations: [Station]
    var settings: AppSettings

    enum CodingKeys: String, CodingKey {
        case version, stations, settings
    }

    init(stations: [Station], settings: AppSettings) {
        self.stations = stations
        self.settings = settings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? 1
        stations = try c.decodeIfPresent([Station].self, forKey: .stations) ?? []
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
    }
}

// MARK: - 数据存储（本地 JSON + 沙盒音频文件，不联网）

final class Store: ObservableObject {
    @Published var stations: [Station] = [] {
        didSet { if isLoaded { save() } }
    }
    @Published var settings: AppSettings = AppSettings() {
        didSet { if isLoaded { save() } }
    }
    /// 保存失败时给界面弹窗提示，不静默丢数据。
    @Published var saveError: String?

    // 自动播报运行时状态（不持久化，界面要显示所以 Published）
    /// 下一站是否已「武装」：满足防误报条件，进入触发范围就会自动播。
    @Published private(set) var autoArmed = false
    /// 自动播报触发了但没音频等情况的提示，显示在驾驶页。
    @Published var autoNotice: String?
    /// 终点自动切换方向后的大字提示，显示在驾驶页站点卡。
    @Published var directionSwitchNotice: String?
    /// 最近的自动播报记录（最新在前，最多 50 条），设置页查看，调触发参数用。
    @Published private(set) var eventLog: [String] = []

    private var isLoaded = false
    /// 数据文件存在但解码失败时为 true：此时绝不清理音频文件（站点列表是空的，
    /// 清理会把全部已上传音频当孤儿删掉），保存前先把坏文件备份一份。
    private var loadFailed = false
    /// data.json 不存在（首次安装或数据文件丢失）。此时不清理音频目录，
    /// 避免数据文件意外丢失时把已上传音频当孤儿全删掉。
    private var dataFileMissing = false

    // 自动播报防误报的跟踪状态（只盯下一站一个目标）
    private var trackedTargetID: UUID?
    private var hasLeftTargetRange = false       // 曾离开过目标站范围（>半径+100 米或区域退出）
    private var lastDistanceToTarget: Double?
    private var decreasingCount = 0              // 距离连续减小的次数
    private var lastSpeedKmh: Double = 0
    private var approachedTargetID: UUID?        // 已为这个目标播过「即将到达」，防重复
    private var closestDistanceToTarget: Double? // 本次接近目标的最近距离（驶离判定用）
    private var nearTargetSince: Date?           // 持续在站附近（近距离内）的起始时间
    private var insideTargetRangeSince: Date?    // 持续在触发范围内的起始时间（停留判定用）
    // 自动发车播报的起步检测状态
    private var departureSpeedSince: Date?       // 车速首次达到阈值的时间
    private var departureSpeedPointCount = 0     // 车速达标的连续定位点数
    private var lastDistanceFromCurrent: Double? // 与当前站站心的上次距离
    // 终点自动切换方向的待判定状态
    private var pendingTerminusStationID: UUID?
    private var pendingTerminusDirection: RouteDirection?
    private var terminusInsideSince: Date?       // 进入终点范围后持续在范围内的起始时间
    private var terminusAudioFinished = false    // 终点到达音频是否已播完
    private var pendingTerminusRecheck: DispatchWorkItem?  // 无定位更新时定时复查终点切换
    private var lastLocation: CLLocation?
    private var lastSpeedValid = false

    // MARK: 目录

    static var baseDirectory: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = support.appendingPathComponent("BusAnnouncer", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static var audioDirectory: URL {
        let dir = baseDirectory.appendingPathComponent("Audio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private var dataFileURL: URL {
        Store.baseDirectory.appendingPathComponent("data.json")
    }

    func audioFileURL(fileName: String) -> URL {
        Store.audioDirectory.appendingPathComponent(fileName)
    }

    func audioFileExists(_ audio: AnnouncementAudio) -> Bool {
        guard audio.isSet else { return false }
        return FileManager.default.fileExists(atPath: audioFileURL(fileName: audio.fileName).path)
    }

    // MARK: 读写

    init() {
        eventLog = UserDefaults.standard.stringArray(forKey: "announcementEventLog") ?? []
        load()
        if !loadFailed {
            cleanupOrphanAudioFiles()
        }
        // 重启后若正停在终点且终点自动切换开着，重新挂上待切换：
        // 待切换状态不持久化，上次到终点后 App 被杀/重启也不能丢掉自动切换。
        // 刚启动没有音频在播，视为终点音频已播完，停稳/停留后即切换。
        if isAtTerminus {
            beginPendingTerminusSwitchIfNeeded()
            if isWaitingTerminusSwitch {
                terminusAudioFinished = true
            }
        }
        isLoaded = true
    }

    /// 记一条播报记录（自动发车/到站/切方向等），带时间，持久化到 UserDefaults。
    func logEvent(_ text: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm:ss"
        eventLog.insert("\(formatter.string(from: Date()))  \(text)", at: 0)
        if eventLog.count > 50 {
            eventLog = Array(eventLog.prefix(50))
        }
        UserDefaults.standard.set(eventLog, forKey: "announcementEventLog")
    }

    func clearEventLog() {
        eventLog = []
        UserDefaults.standard.removeObject(forKey: "announcementEventLog")
    }

    /// 站点 id 去重：导入的配置若有重复 id，区域监控和当前站判定会串，
    /// 重复的重新生成 id（当前站引用指向第一个同 id 站点，保持不变）。
    private func normalizeStationIDs(_ stations: [Station]) -> [Station] {
        var seen: Set<UUID> = []
        return stations.map { station in
            var station = station
            if seen.contains(station.id) {
                station.id = UUID()
            }
            seen.insert(station.id)
            if station.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                station.name = "未命名站点"
            }
            return station
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: dataFileURL) else {
            dataFileMissing = !FileManager.default.fileExists(atPath: dataFileURL.path)
            if !dataFileMissing { loadFailed = true }
            return
        }
        do {
            var decoded = try JSONDecoder().decode(PersistedData.self, from: data)
            for index in decoded.stations.indices {
                decoded.stations[index].sanitizeLegacyAudio()
            }
            stations = normalizeStationIDs(decoded.stations)
            settings = decoded.settings
            if settings.enRoute,
               let modified = (try? FileManager.default.attributesOfItem(
                   atPath: dataFileURL.path))?[.modificationDate] as? Date,
               Date().timeIntervalSince(modified) > 2 * 3600 {
                settings.enRoute = false
                autoNotice = "上次行车状态已过期，已重置为停靠状态，请确认当前站。"
            }
        } catch {
            loadFailed = true
            saveError = "读取已保存的数据失败，已按默认设置打开。原数据文件会先备份再保存新数据。\n\(error.localizedDescription)"
        }
    }

    func save() {
        let payload = PersistedData(stations: stations, settings: settings)
        do {
            if loadFailed {
                // 先把读不出来的原数据备份一份，备份成功才允许新数据覆盖；
                // 备份失败就停下报错，绝不直接覆盖掉唯一一份原数据。
                if FileManager.default.fileExists(atPath: dataFileURL.path) {
                    let backupURL = Store.baseDirectory.appendingPathComponent(
                        "data-backup-\(Int(Date().timeIntervalSince1970)).json")
                    try FileManager.default.copyItem(at: dataFileURL, to: backupURL)
                }
                loadFailed = false
            }
            let data = try JSONEncoder().encode(payload)
            try data.write(to: dataFileURL, options: [.atomic])
            dataFileMissing = false
        } catch {
            let message = "保存失败，刚才的修改可能没有存上，请检查手机存储空间后重试。\n\(error.localizedDescription)"
            if saveError != message {
                saveError = message
            }
        }
    }

    /// 删除没有被任何站点引用的音频文件（替换、删除后留下的）。
    /// 「复制去程到返程」后两处共用同一个文件，只要还有一处引用就不会删。
    func cleanupOrphanAudioFiles() {
        // 数据读不出来或数据文件丢失时，站点列表不可信，绝不清理音频。
        guard !loadFailed, !dataFileMissing else { return }
        var referenced: Set<String> = []
        for station in stations {
            for audio in station.allAudios {
                if let audio, audio.isSet {
                    referenced.insert(audio.fileName)
                }
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Store.audioDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: 行车状态机（当前站 → 发车 → 前往下一站 → 到站推进）

    var direction: RouteDirection { settings.direction }
    var enRoute: Bool { settings.enRoute }

    /// 当前方向的行车站序：去程按列表顺序，返程自动反转。
    /// 站点管理列表始终按去程顺序编辑，这里只是行车时的顺序。
    func orderedStations(direction: RouteDirection) -> [Station] {
        direction == .outbound ? stations : Array(stations.reversed())
    }

    var orderedStations: [Station] { orderedStations(direction: direction) }

    var currentStation: Station? {
        if let id = settings.currentStationID,
           let station = stations.first(where: { $0.id == id }) {
            return station
        }
        return orderedStations.first
    }

    /// 当前站在当前方向站序里的位置。
    var currentIndex: Int? {
        guard let current = currentStation else { return nil }
        return orderedStations.firstIndex(where: { $0.id == current.id })
    }

    /// 指定方向下某站的下一站。本方向最后一站（终点）没有下一站，不回绕——
    /// 到终点要靠司机点「返程」切换方向，下一站才会变成反方向相邻站。
    func stationAfter(_ station: Station?, direction: RouteDirection) -> Station? {
        let ordered = orderedStations(direction: direction)
        guard let station,
              let idx = ordered.firstIndex(where: { $0.id == station.id }),
              idx + 1 < ordered.count else {
            return nil
        }
        return ordered[idx + 1]
    }

    func stationAfter(_ station: Station?) -> Station? {
        stationAfter(station, direction: direction)
    }

    /// 下一站：自动播报唯一盯住的目标站。
    var nextStation: Station? { stationAfter(currentStation) }

    /// 当前站是不是本方向终点（有站点但没有下一站）。
    var isAtTerminus: Bool {
        currentStation != nil && nextStation == nil
    }

    /// 切换去程/返程：当前物理站点不变，下一站变成反方向相邻站。
    /// 例：去程到嘉和路站（终点）点返程，嘉和路站成为返程始发站，
    /// 下一站自动变成汽车南站宿舍。切换后按停靠中处理，要重新点发车。
    func toggleDirection() {
        var newSettings = settings
        if newSettings.currentStationID == nil {
            newSettings.currentStationID = currentStation?.id
        }
        newSettings.direction = settings.direction.opposite
        newSettings.enRoute = false
        newSettings.lastArrivalAt = nil
        settings = newSettings
        clearPendingTerminusSwitch()
        directionSwitchNotice = nil
        autoNotice = nil
        resetAutoTracking()
        logEvent("切换方向：\(direction.title)，当前站\(currentStation?.name ?? "无")，下一站\(nextStation?.name ?? "无")")
    }

    /// 终点点「发车」：点发车就是明确要走，不再让司机多点一次返程。
    /// 自动切换方向（终点变新方向始发站，清掉终点待切换防重复切换），
    /// 之后按新方向播本站出发音频。只有一个站点时切了也没有下一站，
    /// 返回 false 由界面说明原因。
    @discardableResult
    func switchDirectionForManualDeparture() -> Bool {
        guard isAtTerminus, stations.count >= 2,
              let current = currentStation else { return false }
        toggleDirection()   // 内部已清待切换、重置跟踪
        let nextName = nextStation?.name ?? "下一站"
        directionSwitchNotice = "已自动切换\(direction.title)，下一站：\(nextName)"
        logEvent("终点点发车：\(current.name)自动切换\(direction.title)，下一站\(nextName)")
        return true
    }

    /// 点「发车」播完音频后调用：进入前往下一站状态。
    func markDeparted(preserveSwitchNotice: Bool = false) {
        guard nextStation != nil else { return }
        if !settings.enRoute {
            settings.enRoute = true
        }
        if !preserveSwitchNotice {
            directionSwitchNotice = nil
        }
        refreshArmed()
    }

    /// 到站推进：当前站变成下一站，回到停靠状态，并开始盯新的下一站。
    func advanceToNextStation() {
        guard let next = nextStation else { return }
        var newSettings = settings
        newSettings.currentStationID = next.id
        newSettings.enRoute = false
        newSettings.lastArrivalAt = Date()
        settings = newSettings
        resetAutoTracking()
    }

    /// 手动纠正当前站（上一站/下一站小按钮）：不回绕，到头就停住。
    func moveCurrent(by offset: Int) {
        let ordered = orderedStations
        guard !ordered.isEmpty, let idx = currentIndex else { return }
        let newIdx = min(max(idx + offset, 0), ordered.count - 1)
        guard newIdx != idx else { return }
        var newSettings = settings
        newSettings.currentStationID = ordered[newIdx].id
        newSettings.enRoute = false
        newSettings.lastArrivalAt = nil
        settings = newSettings
        clearPendingTerminusSwitch()
        autoNotice = nil
        directionSwitchNotice = nil
        resetAutoTracking()
    }

    func setCurrent(_ station: Station) {
        var newSettings = settings
        newSettings.currentStationID = station.id
        newSettings.enRoute = false
        newSettings.lastArrivalAt = nil
        settings = newSettings
        clearPendingTerminusSwitch()
        autoNotice = nil
        directionSwitchNotice = nil
        resetAutoTracking()
    }

    // MARK: 音频取用（只认上传文件，没上传就是没设置）

    /// 某站某方向某种播报上传的音频；没上传返回 nil，界面据此提示司机去设置。
    func uploadedAudio(station: Station, kind: AnnouncementKind,
                       direction: RouteDirection? = nil) -> AnnouncementAudio? {
        station.audio(direction: direction ?? settings.direction, kind: kind)
    }

    /// 按回退链取实际要播的音频：即将到达缺失用到 达，到达缺失用即将到达。
    /// 文件不在手机里的也跳过继续回退。
    /// 返回实际播的是哪一种（界面/记录说明用），全都没有返回 nil。
    func resolvedAudio(station: Station, kind: AnnouncementKind,
                       direction: RouteDirection? = nil)
        -> (audio: AnnouncementAudio, usedKind: AnnouncementKind)? {
        for fallback in kind.fallbackKinds {
            if let audio = uploadedAudio(station: station, kind: fallback,
                                         direction: direction),
               audioFileExists(audio) {
                return (audio, fallback)
            }
        }
        return nil
    }

    /// 音频文件在沙盒里的地址（试听/播放用）。
    func fileURL(for audio: AnnouncementAudio) -> URL {
        audioFileURL(fileName: audio.fileName)
    }

    // MARK: 导入音频 / 视频文件（视频自动提取声音）

    /// 播报音频大小上限：一般几 MB，超过多半选错了文件。
    static let maxAudioImportBytes = 50 * 1024 * 1024

    /// 视频文件大小上限：视频比音频大得多，放宽到 200MB，
    /// 提取出的声音仍按音频上限把关。
    static let maxVideoImportBytes = 200 * 1024 * 1024

    /// 常见视频扩展名。有些格式（如 mkv）系统 UTType 不一定认，
    /// 按扩展名兜底判断，选进来后能不能提取由 AVFoundation 说了算。
    static let videoExtensions: Set<String> = [
        "mp4", "mov", "m4v", "avi", "mkv", "webm",
        "3gp", "3gpp", "wmv", "flv", "ts", "mpg", "mpeg",
    ]

    /// 常见音频扩展名（导入校验用）。
    static let audioExtensions: Set<String> = [
        "mp3", "m4a", "wav", "aac", "caf", "aiff", "aif", "flac",
    ]

    /// 这个文件能不能导入（音频或视频）。文件选择器放宽到所有文件可选，
    /// 避免视频在「文件」里被置灰点不动；选错类型在这里拦下并明确提示。
    func isSupportedImportFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if Store.videoExtensions.contains(ext) || Store.audioExtensions.contains(ext) {
            return true
        }
        // 没扩展名或扩展名不常见时，看文件本身的类型标识
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: ext)
        if let type {
            return type.conforms(to: .audio) || type.conforms(to: .movie)
                || type.conforms(to: .video)
        }
        return false
    }

    /// 这个文件是不是视频（决定走复制还是提取声音）。
    func isVideoFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        // 音频扩展名优先：m4a 等音频类型也可能被系统归到音视频大类，
        // 不能误判成视频去走提取流程。
        if Store.audioExtensions.contains(ext) { return false }
        if Store.videoExtensions.contains(ext) { return true }
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
            ?? UTType(filenameExtension: ext)
        if let type {
            return type.conforms(to: .movie) || type.conforms(to: .video)
        }
        return false
    }

    /// 导入入口：音频直接复制进沙盒；视频提取声音转成 m4a 存入同一目录。
    /// 失败抛中文错误，绝不改动已有音频（草稿没保存前旧音频照常可用）。
    func importAudioOrVideoFile(from url: URL) async throws -> AnnouncementAudio {
        guard isSupportedImportFile(url) else {
            throw NSError(domain: "BusAnnouncer", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "这个文件不是音频也不是视频，没法导入。请选 mp3、m4a、wav 等音频，或 mp4、mov 等视频。"])
        }
        guard isVideoFile(url) else {
            return try importAudioFile(from: url)
        }
        return try await extractAudioFromVideo(from: url)
    }

    /// 把用户选的音频文件复制进沙盒，返回对应的音频设置。
    func importAudioFile(from url: URL) throws -> AnnouncementAudio {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        // 播报音频一般几 MB，超过 50MB 多半选错了文件，拦下来防占满手机存储
        if let size = (try? FileManager.default.attributesOfItem(
            atPath: url.path))?[.size] as? Int, size > Store.maxAudioImportBytes {
            throw NSError(domain: "BusAnnouncer", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "这个音频文件太大了（超过 50MB），播报音频一般只有几 MB，请确认选对了文件。"])
        }
        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let fileName = "\(UUID().uuidString).\(ext)"
        let destination = audioFileURL(fileName: fileName)
        try FileManager.default.copyItem(at: url, to: destination)
        return AnnouncementAudio(fileName: fileName, displayName: url.lastPathComponent)
    }

    /// 从视频里提取声音：只取第一条音轨，导出 m4a（AAC）存进音频目录，
    /// 命名规则与上传音频一致（UUID.m4a），后续试听/保存/播报走同一套流程。
    private func extractAudioFromVideo(from url: URL) async throws -> AnnouncementAudio {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        if let size = (try? FileManager.default.attributesOfItem(
            atPath: url.path))?[.size] as? Int, size > Store.maxVideoImportBytes {
            throw NSError(domain: "BusAnnouncer", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "这个视频太大了（超过 200MB），请先剪短一点再导入。"])
        }

        let asset = AVURLAsset(url: url)
        let audioTracks: [AVAssetTrack]
        do {
            audioTracks = try await asset.loadTracks(withMediaType: .audio)
        } catch {
            throw NSError(domain: "BusAnnouncer", code: 3, userInfo: [
                NSLocalizedDescriptionKey: "这个视频读不出来，可能是格式不支持。请换成 mp4 或 mov 视频再试。"])
        }
        guard let audioTrack = audioTracks.first else {
            throw NSError(domain: "BusAnnouncer", code: 4, userInfo: [
                NSLocalizedDescriptionKey: "这个视频没有声音，没法提取。请换一个有声音的视频。"])
        }
        let duration: CMTime = try await asset.load(.duration)
        guard duration.isValid, duration.seconds.isFinite, duration.seconds > 0 else {
            throw NSError(domain: "BusAnnouncer", code: 5, userInfo: [
                NSLocalizedDescriptionKey: "这个视频读不出来，可能是格式不支持。请换成 mp4 或 mov 视频再试。"])
        }

        // 只把音轨放进合成里再导出，保证导出的是纯声音、没有画面
        let composition = AVMutableComposition()
        guard let compositionTrack = composition.addMutableTrack(
            withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw NSError(domain: "BusAnnouncer", code: 6, userInfo: [
                NSLocalizedDescriptionKey: "提取视频声音失败，请换一个视频再试。"])
        }
        // 播报音频一般几十秒；超过 10 分钟多半选错了长视频，
        // 先拦下，避免提取半天还占满存储。
        guard duration.seconds <= 600 else {
            throw NSError(domain: "BusAnnouncer", code: 12, userInfo: [
                NSLocalizedDescriptionKey: "这个视频太长了（超过 10 分钟），请先剪出要播报的那一段再导入。"])
        }
        // 按音轨自己的时间范围插入：有些视频音轨比画面短或有起始偏移，
        // 用整片时长插入会直接失败。
        let trackRange = (try? await audioTrack.load(.timeRange))
            ?? CMTimeRange(start: .zero, duration: duration)
        do {
            try compositionTrack.insertTimeRange(
                trackRange,
                of: audioTrack, at: .zero)
        } catch {
            throw NSError(domain: "BusAnnouncer", code: 7, userInfo: [
                NSLocalizedDescriptionKey: "提取视频声音失败，可能是这个视频的音轨格式不支持。请换成 mp4 或 mov 视频再试。"])
        }

        guard let exportSession = AVAssetExportSession(
            asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw NSError(domain: "BusAnnouncer", code: 8, userInfo: [
                NSLocalizedDescriptionKey: "提取视频声音失败，请换一个视频再试。"])
        }

        // 先导出到临时文件，成功且大小合格才搬进音频目录，
        // 失败不留半截文件，已有音频不受影响
        let fileName = "\(UUID().uuidString).m4a"
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("extract-\(fileName)")
        defer { try? FileManager.default.removeItem(at: tempURL) }
        exportSession.outputURL = tempURL
        exportSession.outputFileType = .m4a
        exportSession.shouldOptimizeForNetworkUse = false

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            exportSession.exportAsynchronously {
                continuation.resume()
            }
        }
        guard exportSession.status == .completed else {
            throw NSError(domain: "BusAnnouncer", code: 9, userInfo: [
                NSLocalizedDescriptionKey: "提取视频声音失败，可能是这个视频的格式不支持。请换成 mp4 或 mov 视频再试。"])
        }
        if let size = (try? FileManager.default.attributesOfItem(
            atPath: tempURL.path))?[.size] as? Int, size > Store.maxAudioImportBytes {
            throw NSError(domain: "BusAnnouncer", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "这个视频太长了，提取出的声音超过 50MB。请先把视频剪短一点再导入。"])
        }
        let destination = audioFileURL(fileName: fileName)
        try FileManager.default.moveItem(at: tempURL, to: destination)
        return AnnouncementAudio(
            fileName: fileName,
            displayName: "\(url.lastPathComponent)（已提取声音）")
    }

    // MARK: 配置导出 / 导入（只含站点和设置，不含音频文件）

    func exportConfigData() throws -> Data {
        let payload = PersistedData(stations: stations, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    func importConfig(data: Data) throws {
        // 配置文件正常只有几十 KB；异常大的文件先拦下，防误选/损坏文件拖垮导入。
        guard data.count <= 10 * 1024 * 1024 else {
            throw NSError(domain: "BusAnnouncer", code: 20, userInfo: [
                NSLocalizedDescriptionKey: "这个配置文件太大了，不像「公交播报」导出的配置。"])
        }
        var decoded = try JSONDecoder().decode(PersistedData.self, from: data)
        guard decoded.stations.count <= 500 else {
            throw NSError(domain: "BusAnnouncer", code: 21, userInfo: [
                NSLocalizedDescriptionKey: "这个配置里的站点太多了（超过 500 个），不像正常线路配置。"])
        }
        for index in decoded.stations.indices {
            decoded.stations[index].sanitizeLegacyAudio()
        }
        stations = normalizeStationIDs(decoded.stations)
        var newSettings = decoded.settings
        if let id = newSettings.currentStationID,
           !stations.contains(where: { $0.id == id }) {
            newSettings.currentStationID = stations.first?.id
            newSettings.enRoute = false
        }
        settings = newSettings
        // 导入后状态要自洽：终点/无下一站不能还挂着「前往中」
        if nextStation == nil, settings.enRoute {
            settings.enRoute = false
        }
        clearPendingTerminusSwitch()
        directionSwitchNotice = nil
        autoNotice = nil
        resetAutoTracking()
        save()
    }

    // MARK: 自动播报跟踪（只盯下一站）

    /// 目标站变了（推进、切换方向、手动纠正）就清掉旧目标的防误报状态。
    func resetAutoTracking() {
        trackedTargetID = nextStation?.id
        hasLeftTargetRange = false
        lastDistanceToTarget = nil
        decreasingCount = 0
        // 目标站没变时保留「已报即将到达」标记：编辑站点保存、开关重开等
        // 引起的重置不能让同一站的即将到达重复播一遍。
        if approachedTargetID != nextStation?.id {
            approachedTargetID = nil
        }
        closestDistanceToTarget = nil
        nearTargetSince = nil
        insideTargetRangeSince = nil
        setAutoArmed(false)
        resetDepartureTracking()
        refreshArmed()
    }

    /// 清掉自动发车的起步检测状态（开关变化、推进、切换方向时调用）。
    func resetDepartureTracking() {
        departureSpeedSince = nil
        departureSpeedPointCount = 0
        lastDistanceFromCurrent = nil
    }

    private func setAutoArmed(_ armed: Bool) {
        if autoArmed != armed {
            autoArmed = armed
        }
    }

    /// 已发车（enRoute）本身就是武装条件之一；界面开关变化后也刷新显示。
    func refreshArmed() {
        if settings.enRoute, nextStation != nil {
            setAutoArmed(true)
        } else if hasLeftTargetRange {
            setAutoArmed(true)
        } else if lastSpeedKmh > 5 && decreasingCount >= 2 {
            setAutoArmed(true)
        } else {
            setAutoArmed(false)
        }
    }

    /// 区域监控退出目标站范围：算「曾离开过」，之后重新进入可以触发。
    func noteRegionExit(stationID: UUID) {
        guard nextStation?.id == stationID else { return }
        if trackedTargetID != stationID {
            resetAutoTracking()
        }
        hasLeftTargetRange = true
        refreshArmed()
    }

    /// 每次定位更新（精度合格）时判定：先看自动发车，再看即将到达/到站。
    /// 两个开关相互独立，司机可只开其一。返回是否需要更新区域监控目标。
    @discardableResult
    func evaluateLocation(_ location: CLLocation, engine: AudioEngine) -> Bool {
        guard settings.autoAnnounceEnabled || settings.autoDepartureBroadcastEnabled
                || settings.autoDirectionSwitchEnabled else {
            clearPendingTerminusSwitch()
            return false
        }
        // 车速本身也有精度：精度太差的车速（隧道口漂移）按无效处理，
        // 不拿它做停稳/起步判定。
        let speedReliable = location.speed >= 0
            && location.speedAccuracy >= 0 && location.speedAccuracy <= 10
        let speedKmh = speedReliable ? location.speed * 3.6 : 0
        lastSpeedKmh = speedKmh
        lastSpeedValid = speedReliable
        lastLocation = location

        // 终点待切换判定（播完+停稳/停留才切，路过离开范围就取消）。
        // 切换后下一站会变，所以判定完再取目标站。
        checkPendingTerminusSwitch(location: location, engine: engine)

        let target = nextStation
        if trackedTargetID != target?.id {
            resetAutoTracking()
        }

        // 自动发车播报：检测到车辆真正起步就自动播出发音频报下一站，
        // 司机可以全程不用点发车。手动已发车（enRoute）时不会重复播。
        if !settings.enRoute {
            evaluateAutoDeparture(location: location, speedKmh: speedKmh, engine: engine)
        }

        guard settings.autoAnnounceEnabled else { return false }
        guard let target, let coordinate = target.coordinate(direction: direction) else {
            setAutoArmed(false)
            return false
        }
        let targetLocation = CLLocation(latitude: coordinate.latitude,
                                        longitude: coordinate.longitude)
        let distance = location.distance(from: targetLocation)

        if distance > target.radius + 100 {
            hasLeftTargetRange = true
        }
        if let last = lastDistanceToTarget {
            if distance < last - 2 {
                decreasingCount += 1
            } else if distance > last + 10 {
                decreasingCount = 0
            }
        }
        lastDistanceToTarget = distance
        if let closest = closestDistanceToTarget {
            closestDistanceToTarget = min(closest, distance)
        } else {
            closestDistanceToTarget = distance
        }
        // 近距离（真正到站判定区）：触发半径的 1/3，夹在 40–80 米之间，
        // 半径设得小也不会小到 GPS 误差都进不去。
        let nearDistance = min(80, max(40, target.radius / 3))
        if distance <= nearDistance {
            if nearTargetSince == nil { nearTargetSince = location.timestamp }
        } else {
            nearTargetSince = nil
        }
        if distance <= target.radius {
            if insideTargetRangeSince == nil {
                insideTargetRangeSince = location.timestamp
            }
        } else {
            insideTargetRangeSince = nil
        }

        let movingToward = speedKmh > 5 && decreasingCount >= 2
        setAutoArmed(settings.enRoute || hasLeftTargetRange || movingToward)

        // 第一段：进入触发范围先播「即将到达」（缺失回退到达音频），不推进当前站。
        if approachedTargetID != target.id {
            if autoArmed, distance <= target.radius {
                triggerApproaching(target: target, engine: engine)
            }
            return false
        }

        // 第二段：已报即将到达，等真正到站——进入近距离且车速低下来，
        // 或在近距离/范围内停留够久（站牌坐标有偏差时靠停留兜底）。
        let nearDwell = nearTargetSince.map {
            location.timestamp.timeIntervalSince($0)
        } ?? 0
        let rangeDwell = insideTargetRangeSince.map {
            location.timestamp.timeIntervalSince($0)
        } ?? 0
        let stoppedNear = distance <= nearDistance
            && ((lastSpeedValid && speedKmh < 5)
                || (nearDwell >= 8 && (!lastSpeedValid || speedKmh < 8)))
        // 站牌坐标有偏差时车停在近距离圈外：150 米内停留够久且停稳也算到站；
        // 再远的堵车停留不算，避免还没到站就误报。
        let stoppedInRange = distance <= min(target.radius, 150)
            && rangeDwell >= 25
            && (!lastSpeedValid || speedKmh < 3)
        // 精度差于 100 米时只播即将到达，不做停稳到站/驶离推进判定，
        // 避免漂移定位把状态提前推进。
        if location.horizontalAccuracy <= 100, stoppedNear || stoppedInRange {
            return triggerArrival(target: target, engine: engine)
        }

        // 没停稳就驶离了（适停停靠没人下车、或只是路过）：距离重新超过
        // 触发范围外圈就推进状态，避免卡在这一站；到达音频不再补播
        // （车都开走了再报到站只会误导），记录里写明。
        if location.horizontalAccuracy <= 100,
           distance > target.radius + 100,
           let closest = closestDistanceToTarget, closest <= target.radius {
            return passStationWithoutStopping(target: target)
        }
        return false
    }

    /// 自动发车判定（防误报参数）：
    /// - 当前站有位置：车速 ≥10 km/h 持续约 5 秒（且至少 3 个定位点达标），
    ///   同时已离开站心 >60 米且距离不再明显减小 → 判定起步。
    /// - 当前站没位置：纯车速判定，阈值更高（≥15 km/h 持续约 8 秒）。
    /// - 刚到站后 20 秒冷却内不自动发车；停站挪动、GPS 漂移、堵车蠕行
    ///   达不到车速+距离双条件，不会误触发。
    /// - 自动发车开关关、但到站自动播报开时：车离开当前站范围只静默进入
    ///   enRoute（不播出发音频），保证即将到达仍能自动播。
    private func evaluateAutoDeparture(location: CLLocation, speedKmh: Double,
                                       engine: AudioEngine) {
        guard let current = currentStation, let next = nextStation else {
            resetDepartureTracking()
            return
        }

        var distanceFromCurrent: Double?
        if let coordinate = current.coordinate(direction: direction) {
            let currentLocation = CLLocation(latitude: coordinate.latitude,
                                             longitude: coordinate.longitude)
            distanceFromCurrent = location.distance(from: currentLocation)
        }

        // 离站兜底：已离开当前站范围且车确实在动（>5 km/h）才进入 enRoute。
        // 必须带车速门槛：车停在下一站附近、当前站还停留在上一站时开 App，
        // 无条件 enRoute 会武装到站判定，停着就误播到站并推进状态。
        // 自动发车开着时这里补播出发音频（慢起步车速判定没凑满的情况，
        // 晚报下一站也比不报强）；只开到站自动播报时静默进入 enRoute。
        if let distanceFromCurrent,
           distanceFromCurrent > max(200, current.radius),
           speedKmh > 5,
           location.horizontalAccuracy <= 100 {
            // 刚到站 20 秒冷却内不补播出发音频（上下客挪动不算发车）；
            // 冷却过后车还在范围外且在动，下一轮判定自然会补播。
            let inArrivalCooldown = settings.lastArrivalAt.map {
                let since = location.timestamp.timeIntervalSince($0)
                return since >= 0 && since < 20
            } ?? false
            if settings.autoDepartureBroadcastEnabled, !inArrivalCooldown {
                triggerAutoDeparture(current: current, next: next, engine: engine)
            } else if !settings.autoDepartureBroadcastEnabled,
                      settings.autoAnnounceEnabled {
                settings.enRoute = true
                resetDepartureTracking()
                refreshArmed()
                logEvent("已离开\(current.name)站范围，进入前往\(next.name)状态（未播出发音频）")
            }
            return
        }

        guard settings.autoDepartureBroadcastEnabled else {
            resetDepartureTracking()
            return
        }
        // 刚到站冷却：上下客期间车辆挪动不算发车
        if let lastArrivalAt = settings.lastArrivalAt {
            let sinceArrival = location.timestamp.timeIntervalSince(lastArrivalAt)
            if sinceArrival >= 0, sinceArrival < 20 {
                resetDepartureTracking()
                lastDistanceFromCurrent = distanceFromCurrent
                return
            }
        }

        let hasLocation = distanceFromCurrent != nil
        let speedThreshold: Double = hasLocation ? 10 : 15
        let sustainSeconds: TimeInterval = hasLocation ? 5 : 8

        if speedKmh >= speedThreshold {
            if departureSpeedSince == nil {
                departureSpeedSince = location.timestamp
                departureSpeedPointCount = 0
            }
            departureSpeedPointCount += 1
        } else if speedKmh < speedThreshold - 2 {
            // 车速明显掉下来（停车/蠕行）就重新计时，中间小幅波动不打断
            departureSpeedSince = nil
            departureSpeedPointCount = 0
        }

        let speedSustained: Bool
        if let since = departureSpeedSince {
            speedSustained = location.timestamp.timeIntervalSince(since) >= sustainSeconds
                && departureSpeedPointCount >= 3
        } else {
            speedSustained = false
        }

        let leftStation: Bool
        if let distanceFromCurrent {
            let notHeadingBack: Bool
            if let last = lastDistanceFromCurrent {
                notHeadingBack = distanceFromCurrent >= last - 5
            } else {
                notHeadingBack = true
            }
            leftStation = distanceFromCurrent > 60 && notHeadingBack
        } else {
            leftStation = true   // 没位置时只靠更高车速阈值判定
        }
        lastDistanceFromCurrent = distanceFromCurrent

        guard speedSustained, leftStation else { return }
        triggerAutoDeparture(current: current, next: next, engine: engine)
    }

    /// 自动发车触发：播当前站出发音频（报下一站）一次并进入 enRoute。
    /// 正在播别的就排队；出发音频未上传时不播报但仍进入 enRoute 并提示。
    private func triggerAutoDeparture(current: Station, next: Station, engine: AudioEngine) {
        resetDepartureTracking()
        let audio = uploadedAudio(station: current, kind: .departure)
        if let audio, audioFileExists(audio) {
            autoNotice = "已自动发车，前往\(next.name)"
            engine.playOrQueue(
                title: "\(direction.title) · \(current.name)发车 · 下一站\(next.name)",
                tag: .departure,
                fileURL: fileURL(for: audio))
        } else {
            autoNotice = "已自动发车前往\(next.name)，但\(current.name)站还没上传出发音频，这次没有播报。"
        }
        settings.enRoute = true
        directionSwitchNotice = nil
        refreshArmed()
        logEvent("自动发车：\(current.name) → 下一站\(next.name)")
    }

    /// 双保险之二：CLCircularRegion 进入事件（后台/锁屏也能唤醒 App）。
    /// 区域进入只触发「即将到达」播报，不推进状态；真正到站仍靠持续定位
    /// 的近距离+停稳判定（或手动点「到站」）。返回是否需要更新区域监控目标。
    @discardableResult
    func evaluateRegionEntry(stationID: UUID, engine: AudioEngine) -> Bool {
        guard settings.autoAnnounceEnabled else { return false }
        guard let target = nextStation, target.id == stationID else { return false }
        if trackedTargetID != target.id {
            resetAutoTracking()
        }
        refreshArmed()
        // 区域进入只证明车在范围内，仍要满足防误报武装条件才播；
        // 没武装时等持续定位判定（离开再进来、或发车后）再触发。
        guard autoArmed, approachedTargetID != target.id else { return false }
        triggerApproaching(target: target, engine: engine)
        return false
    }

    /// 即将到达触发：进入触发范围播下一站的即将到达音频
    /// （缺失回退到达音频，正在播别的就排队），不推进当前站。
    /// 没上传任何音频也标记已报，驾驶页提示，状态机继续等真正到站。
    private func triggerApproaching(target: Station, engine: AudioEngine) {
        guard approachedTargetID != target.id else { return }
        approachedTargetID = target.id
        // 区域监控触发时持续定位可能还没记录到圈内距离，
        // 先记一个圈内最近距离，驶离判定才不会失效。
        if let closest = closestDistanceToTarget {
            closestDistanceToTarget = min(closest, target.radius)
        } else {
            closestDistanceToTarget = target.radius
        }

        if let resolved = resolvedAudio(station: target, kind: .approaching) {
            autoNotice = nil
            engine.playOrQueue(
                title: "\(direction.title) · 即将到达 \(target.name)",
                tag: .approaching,
                fileURL: fileURL(for: resolved.audio))
            let fallbackNote = resolved.usedKind == .approaching
                ? "" : "（未上传即将到达音频，用到达音频代替）"
            logEvent("即将到达播报：\(target.name)（\(direction.title)）\(fallbackNote)")
        } else {
            autoNotice = "即将到\(target.name)站，但这站还没上传即将到达/到达音频，这次没有播报。去「站点」里给它上传。"
            logEvent("即将到达未播报：\(target.name)未上传即将到达/到达音频（\(direction.title)）")
        }
    }

    /// 真正到达触发：已报即将到达、车辆在站附近停稳后播到达音频
    /// （终点站停车也播该站的到达音频），然后推进状态。
    /// 回退链：到达→即将到达。没上传任何音频也照样推进状态，
    /// 只在驾驶页提示，不卡死。
    private func triggerArrival(target: Station, engine: AudioEngine) -> Bool {
        let isTerminus = stationAfter(target, direction: direction) == nil
        let arrivalDirection = direction

        if let resolved = resolvedAudio(station: target, kind: .arrival) {
            autoNotice = nil
            engine.playOrQueue(
                title: isTerminus
                    ? "\(direction.title) · 终点站 \(target.name) 到了"
                    : "\(direction.title) · \(target.name) 到了",
                tag: .arrival,
                fileURL: fileURL(for: resolved.audio))
            let fallbackNote = resolved.usedKind == .arrival
                ? "" : "（未上传到达音频，用\(resolved.usedKind.title)音频代替）"
            logEvent(isTerminus
                ? "终点到达播报：\(target.name)停车后播到达音频（\(direction.title)）\(fallbackNote)"
                : "到达播报：\(target.name)停稳后播报（\(direction.title)）\(fallbackNote)")
        } else {
            autoNotice = isTerminus
                ? "已到终点\(target.name)站，但这站还没上传到达/即将到达音频，这次没有播报。去「站点」里给它上传。"
                : "已到\(target.name)站，但这站还没上传到达/即将到达音频，这次没有播报。去「站点」里给它上传。"
            logEvent(isTerminus
                ? "终点到达未播报：\(target.name)未上传到达/即将到达音频（\(direction.title)）"
                : "到达未播报：\(target.name)未上传到达/即将到达音频（\(direction.title)）")
        }
        advanceToNextStation()
        if isTerminus, settings.autoDirectionSwitchEnabled {
            // 终点站：到达音频已播（或排队等即将到达播完），
            // 等播完且停稳/停留后再自动切方向，不双播、不提前切。
            pendingTerminusStationID = target.id
            pendingTerminusDirection = arrivalDirection
            terminusInsideSince = Date()
            terminusAudioFinished = !engine.isPlaying
            schedulePendingTerminusRecheck(engine: engine)
        }
        return true
    }

    /// 已报即将到达但没停稳就驶离（适停停靠没人下车、路过）：
    /// 推进状态避免卡死，到达音频不补播，记录写明。
    /// 终点站驶离不挂待切换（没停车就不切方向），等司机点「发车」自动切返程。
    private func passStationWithoutStopping(target: Station) -> Bool {
        let isTerminus = stationAfter(target, direction: direction) == nil
        logEvent(isTerminus
            ? "路过终点\(target.name)未停车：不播到达音频、不自动切方向（\(direction.title)）"
            : "经过\(target.name)未停稳：已推进到该站，不补播到达音频（\(direction.title)）")
        autoNotice = isTerminus
            ? "已路过终点\(target.name)站未停车，没有自动切换方向，需要时点「发车」自动切返程。"
            : nil
        advanceToNextStation()
        return true
    }

    // MARK: 终点自动切换方向

    func clearPendingTerminusSwitch() {
        pendingTerminusRecheck?.cancel()
        pendingTerminusRecheck = nil
        pendingTerminusStationID = nil
        pendingTerminusDirection = nil
        terminusInsideSince = nil
        terminusAudioFinished = false
    }

    /// 编辑/删除/排序站点后调用：待切换还成立就保留（停在终点时去站点页
    /// 改个音频，回来仍应自动切方向，不能清掉后干等、起步也不自动发车），
    /// 不成立（当前站变了、不再是终点、只剩一个站等）才取消。
    func cancelPendingTerminusSwitchIfInvalid() {
        guard let stationID = pendingTerminusStationID,
              let arrivalDirection = pendingTerminusDirection else { return }
        if !settings.autoDirectionSwitchEnabled || stations.count < 2
            || direction != arrivalDirection
            || currentStation?.id != stationID || !isAtTerminus {
            clearPendingTerminusSwitch()
        }
    }

    /// 是否正在等终点停稳后自动切换（驾驶页状态显示用）。
    var isWaitingTerminusSwitch: Bool {
        pendingTerminusStationID != nil
    }

    /// 手动点「到站」推进到终点时调用：和自动到站一样挂上待切换，
    /// 播完停稳后自动切方向（车不在终点范围内时判定会自动取消）。
    func beginPendingTerminusSwitchIfNeeded(engine: AudioEngine? = nil) {
        // 只有一个站点时本站在两个方向都是「终点」，切方向没有下一站，
        // 绝不能挂待切换：否则停在该站打开 App 就会莫名翻到返程，
        // 之后加了第二个站也会卡在「终点」没有下一站，自动发车静默不播。
        guard settings.autoDirectionSwitchEnabled, stations.count >= 2,
              isAtTerminus, let current = currentStation else { return }
        pendingTerminusStationID = current.id
        pendingTerminusDirection = direction
        terminusInsideSince = Date()
        terminusAudioFinished = false
        if let engine {
            schedulePendingTerminusRecheck(engine: engine)
        }
    }

    /// 终点待切换的定时复查：切换判定平时靠定位更新和播完回调驱动，
    /// 但没定位权限/定位中断时两者都不会再来，停留够久也永远不切，
    /// 状态就卡在终点。挂一个定时器，停留时长够了自动再判定一次；
    /// 还不满足就由判定末尾再挂下一轮，切换/取消时统一取消。
    private func schedulePendingTerminusRecheck(engine: AudioEngine) {
        pendingTerminusRecheck?.cancel()
        let work = DispatchWorkItem { [weak self, weak engine] in
            guard let self, let engine else { return }
            self.checkPendingTerminusSwitch(location: self.lastLocation, engine: engine)
        }
        pendingTerminusRecheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 11, execute: work)
    }

    /// 音频自然播完时由 App 入口回调：终点音频播完了就再判定一次切换。
    func notePlaybackFinished(engine: AudioEngine) {
        guard pendingTerminusStationID != nil else { return }
        terminusAudioFinished = true
        checkPendingTerminusSwitch(location: lastLocation, engine: engine)
    }

    /// 终点切换判定。条件（全部满足才切）：
    /// - 「到终点自动切换返程」开着，当前站就是该终点站；
    /// - 终点到达音频已播完（没上传音频视为已播完）；
    /// - 车辆已停稳（车速 <3 km/h）或在终点范围内停留约 10 秒，任一满足。
    /// 只是路过终点范围、未停稳未停留就离开（>半径+100 米）：取消待切换，不误切。
    func checkPendingTerminusSwitch(location: CLLocation?, engine: AudioEngine) {
        guard let stationID = pendingTerminusStationID,
              let arrivalDirection = pendingTerminusDirection else { return }
        guard settings.autoDirectionSwitchEnabled, stations.count >= 2,
              direction == arrivalDirection,
              currentStation?.id == stationID, isAtTerminus else {
            clearPendingTerminusSwitch()
            return
        }
        if !engine.isPlaying {
            terminusAudioFinished = true
        }

        var dwellSeconds: TimeInterval = 0
        if let location, let current = currentStation,
           let coordinate = current.coordinate(direction: arrivalDirection) {
            let stationLocation = CLLocation(latitude: coordinate.latitude,
                                             longitude: coordinate.longitude)
            let distance = location.distance(from: stationLocation)
            if distance > current.radius + 100 {
                // 路过离开了：不切换，等司机点「发车」切返程或下次真正到终点停靠
                clearPendingTerminusSwitch()
                return
            }
            if distance <= current.radius {
                if terminusInsideSince == nil {
                    terminusInsideSince = location.timestamp
                }
                if let since = terminusInsideSince {
                    dwellSeconds = location.timestamp.timeIntervalSince(since)
                }
            } else {
                terminusInsideSince = nil
            }
        } else if let since = terminusInsideSince {
            dwellSeconds = Date().timeIntervalSince(since)
        }

        let stopped = lastSpeedValid && lastSpeedKmh < 3
        // 停留判定要求车速也低下来：半径设得大时慢速穿过范围超过 10 秒
        // 不能误判为停靠终点（车速无效时才只看停留时长）
        let dwelled = dwellSeconds >= 10 && (!lastSpeedValid || lastSpeedKmh < 5)
        guard terminusAudioFinished, stopped || dwelled else {
            // 还没满足（音频没播完/没停稳/停留不够）：挂定时复查，
            // 没有后续定位更新时也不会卡在终点不切换。
            schedulePendingTerminusRecheck(engine: engine)
            return
        }

        // 自动切换方向：终点站变反方向始发站，下一站变反方向相邻站，
        // 进入自动发车待命（enRoute=false、清到站冷却），起步再自动播报。
        clearPendingTerminusSwitch()
        toggleDirection()
        let nextName = nextStation?.name ?? "下一站"
        directionSwitchNotice = "已到终点，已自动切换\(direction.title)，下一站：\(nextName)"
        autoNotice = nil
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }
}
