import Combine
import Foundation
import CoreLocation

// MARK: - 播报类型

enum AnnouncementKind {
    case arrival    // 到站
    case departure  // 发车

    var title: String {
        switch self {
        case .arrival: return "到站播报"
        case .departure: return "发车播报"
        }
    }

    /// 内置默认朗读文案。{站名} = 当前站，{下一站} = 下一站。
    var defaultTemplate: String {
        switch self {
        case .arrival:
            return "前方到站，{站名}，请下车的乘客做好准备"
        case .departure:
            return "车辆起步，请站稳扶好，下一站，{下一站}"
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

// MARK: - 一处音频的设置（文字朗读 / 音频文件，录音也存为音频文件）

struct AnnouncementAudio: Codable, Equatable {
    enum Kind: String, Codable {
        case tts    // 输入文字，中文 TTS 朗读
        case file   // 导入的音频文件或 App 内录音，存放在沙盒 Audio 目录
    }

    var kind: Kind
    var text: String          // kind == .tts 时的文案（可含 {站名}/{下一站}）
    var fileName: String?     // kind == .file 时沙盒里的文件名
    var displayName: String?  // 原始文件名 / “我的录音”等，给用户看的名字

    static func tts(_ text: String) -> AnnouncementAudio {
        AnnouncementAudio(kind: .tts, text: text, fileName: nil, displayName: nil)
    }

    static func file(fileName: String, displayName: String) -> AnnouncementAudio {
        AnnouncementAudio(kind: .file, text: "", fileName: fileName, displayName: displayName)
    }

    enum CodingKeys: String, CodingKey {
        case kind, text, fileName, displayName
    }

    var summary: String {
        switch kind {
        case .tts:
            return text.isEmpty ? "文字朗读" : "朗读：\(text)"
        case .file:
            return displayName ?? fileName ?? "音频文件"
        }
    }

    init(kind: Kind, text: String, fileName: String?, displayName: String?) {
        self.kind = kind
        self.text = text
        self.fileName = fileName
        self.displayName = displayName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decodeIfPresent(Kind.self, forKey: .kind) ?? .tts
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
        fileName = try c.decodeIfPresent(String.self, forKey: .fileName)
        displayName = try c.decodeIfPresent(String.self, forKey: .displayName)
    }
}

// MARK: - 站点

struct Station: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var latitude: Double?
    var longitude: Double?
    var radius: Double            // 触发半径（米），50–1000，默认 200
    var isEnabled: Bool
    var arrivalAudio: AnnouncementAudio?    // 去程到站，nil = 用去程全局默认
    var departureAudio: AnnouncementAudio?  // 去程发车，nil = 用去程全局默认
    var returnArrivalAudio: AnnouncementAudio?    // 返程到站，nil = 用返程全局默认
    var returnDepartureAudio: AnnouncementAudio?  // 返程发车，nil = 用返程全局默认

    init(id: UUID = UUID(),
         name: String = "",
         latitude: Double? = nil,
         longitude: Double? = nil,
         radius: Double = 200,
         isEnabled: Bool = true,
         arrivalAudio: AnnouncementAudio? = nil,
         departureAudio: AnnouncementAudio? = nil,
         returnArrivalAudio: AnnouncementAudio? = nil,
         returnDepartureAudio: AnnouncementAudio? = nil) {
        self.id = id
        self.name = name
        self.latitude = latitude
        self.longitude = longitude
        self.radius = radius
        self.isEnabled = isEnabled
        self.arrivalAudio = arrivalAudio
        self.departureAudio = departureAudio
        self.returnArrivalAudio = returnArrivalAudio
        self.returnDepartureAudio = returnDepartureAudio
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        latitude = try c.decodeIfPresent(Double.self, forKey: .latitude)
        longitude = try c.decodeIfPresent(Double.self, forKey: .longitude)
        radius = try c.decodeIfPresent(Double.self, forKey: .radius) ?? 200
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        arrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .arrivalAudio)
        departureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .departureAudio)
        // 返程字段是后加的，旧数据没有这两个键，解出来为 nil（用返程全局默认），不丢数据
        returnArrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnArrivalAudio)
        returnDepartureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .returnDepartureAudio)
    }

    enum CodingKeys: String, CodingKey {
        case id, name, latitude, longitude, radius, isEnabled
        case arrivalAudio, departureAudio, returnArrivalAudio, returnDepartureAudio
    }

    /// 某个方向某种播报的专属音频，nil 表示没设置、用该方向的全局默认。
    func audio(direction: RouteDirection, kind: AnnouncementKind) -> AnnouncementAudio? {
        switch (direction, kind) {
        case (.outbound, .arrival): return arrivalAudio
        case (.outbound, .departure): return departureAudio
        case (.inbound, .arrival): return returnArrivalAudio
        case (.inbound, .departure): return returnDepartureAudio
        }
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var hasLocation: Bool { coordinate != nil }
}

// MARK: - 全局设置

struct AppSettings: Codable, Equatable {
    var direction: RouteDirection   // 当前方向（去程/返程），持久化，重启保持
    var globalArrivalAudio: AnnouncementAudio          // 去程全局默认到站
    var globalDepartureAudio: AnnouncementAudio        // 去程全局默认发车
    var globalReturnArrivalAudio: AnnouncementAudio    // 返程全局默认到站
    var globalReturnDepartureAudio: AnnouncementAudio  // 返程全局默认发车
    var speechRate: Double          // TTS 语速，AVSpeechUtterance rate，默认 0.5
    var autoAnnounceEnabled: Bool   // 进入站点范围自动播报到站
    var autoDepartureEnabled: Bool  // 离开当前站范围自动播报发车（默认关）
    var currentStationID: UUID?

    init(direction: RouteDirection = .outbound,
         globalArrivalAudio: AnnouncementAudio = .tts(AnnouncementKind.arrival.defaultTemplate),
         globalDepartureAudio: AnnouncementAudio = .tts(AnnouncementKind.departure.defaultTemplate),
         globalReturnArrivalAudio: AnnouncementAudio = .tts(AnnouncementKind.arrival.defaultTemplate),
         globalReturnDepartureAudio: AnnouncementAudio = .tts(AnnouncementKind.departure.defaultTemplate),
         speechRate: Double = 0.5,
         autoAnnounceEnabled: Bool = false,
         autoDepartureEnabled: Bool = false,
         currentStationID: UUID? = nil) {
        self.direction = direction
        self.globalArrivalAudio = globalArrivalAudio
        self.globalDepartureAudio = globalDepartureAudio
        self.globalReturnArrivalAudio = globalReturnArrivalAudio
        self.globalReturnDepartureAudio = globalReturnDepartureAudio
        self.speechRate = speechRate
        self.autoAnnounceEnabled = autoAnnounceEnabled
        self.autoDepartureEnabled = autoDepartureEnabled
        self.currentStationID = currentStationID
    }

    enum CodingKeys: String, CodingKey {
        case direction, globalArrivalAudio, globalDepartureAudio
        case globalReturnArrivalAudio, globalReturnDepartureAudio
        case speechRate, autoAnnounceEnabled, autoDepartureEnabled, currentStationID
    }

    /// 某个方向某种播报的全局默认音频。
    func globalAudio(direction: RouteDirection, kind: AnnouncementKind) -> AnnouncementAudio {
        switch (direction, kind) {
        case (.outbound, .arrival): return globalArrivalAudio
        case (.outbound, .departure): return globalDepartureAudio
        case (.inbound, .arrival): return globalReturnArrivalAudio
        case (.inbound, .departure): return globalReturnDepartureAudio
        }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        // direction 和返程全局音频是后加的，旧数据没有这些键时按去程 + 内置文案兜底
        direction = try c.decodeIfPresent(RouteDirection.self, forKey: .direction) ?? .outbound
        globalArrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .globalArrivalAudio)
            ?? .tts(AnnouncementKind.arrival.defaultTemplate)
        globalDepartureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .globalDepartureAudio)
            ?? .tts(AnnouncementKind.departure.defaultTemplate)
        globalReturnArrivalAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .globalReturnArrivalAudio)
            ?? .tts(AnnouncementKind.arrival.defaultTemplate)
        globalReturnDepartureAudio = try c.decodeIfPresent(AnnouncementAudio.self, forKey: .globalReturnDepartureAudio)
            ?? .tts(AnnouncementKind.departure.defaultTemplate)
        speechRate = try c.decodeIfPresent(Double.self, forKey: .speechRate) ?? 0.5
        autoAnnounceEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoAnnounceEnabled) ?? false
        autoDepartureEnabled = try c.decodeIfPresent(Bool.self, forKey: .autoDepartureEnabled) ?? false
        currentStationID = try c.decodeIfPresent(UUID.self, forKey: .currentStationID)
    }
}

private struct PersistedData: Codable {
    var version: Int = 1
    var stations: [Station]
    var settings: AppSettings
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

    private var isLoaded = false

    // 自动播报的运行时状态（不持久化）
    var insideStationIDs: Set<UUID> = []
    var lastArrivalTriggerAt: [UUID: Date] = [:]
    var lastDepartureTriggerAt: [UUID: Date] = [:]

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
        guard audio.kind == .file, let fileName = audio.fileName else { return false }
        return FileManager.default.fileExists(atPath: audioFileURL(fileName: fileName).path)
    }

    // MARK: 读写

    init() {
        load()
        cleanupOrphanAudioFiles()
        isLoaded = true
    }

    private func load() {
        guard let data = try? Data(contentsOf: dataFileURL) else { return }
        do {
            let decoded = try JSONDecoder().decode(PersistedData.self, from: data)
            stations = decoded.stations
            settings = decoded.settings
        } catch {
            saveError = "读取已保存的数据失败，已按默认设置打开。原数据文件没有被覆盖。\n\(error.localizedDescription)"
        }
    }

    func save() {
        let payload = PersistedData(stations: stations, settings: settings)
        do {
            let data = try JSONEncoder().encode(payload)
            try data.write(to: dataFileURL, options: [.atomic])
        } catch {
            saveError = "保存失败，刚才的修改可能没有存上，请检查手机存储空间后重试。\n\(error.localizedDescription)"
        }
    }

    /// 删除没有被任何站点/全局设置引用的音频文件（替换、清除后留下的）。
    private func cleanupOrphanAudioFiles() {
        var referenced: Set<String> = []
        let allAudios: [AnnouncementAudio?] =
            stations.flatMap { [$0.arrivalAudio, $0.departureAudio,
                                $0.returnArrivalAudio, $0.returnDepartureAudio] }
            + [settings.globalArrivalAudio, settings.globalDepartureAudio,
               settings.globalReturnArrivalAudio, settings.globalReturnDepartureAudio]
        for audio in allAudios {
            if let audio, audio.kind == .file, let fileName = audio.fileName {
                referenced.insert(fileName)
            }
        }
        let files = (try? FileManager.default.contentsOfDirectory(
            at: Store.audioDirectory, includingPropertiesForKeys: nil)) ?? []
        for file in files where !referenced.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: 方向 / 当前站 / 下一站

    var direction: RouteDirection { settings.direction }

    /// 当前方向的行车站序：去程按列表顺序，返程自动反转。
    /// 站点管理列表始终按去程顺序编辑，这里只是行车时的顺序。
    func orderedStations(direction: RouteDirection) -> [Station] {
        direction == .outbound ? stations : Array(stations.reversed())
    }

    var orderedStations: [Station] { orderedStations(direction: direction) }

    /// 切换去程/返程。当前站保持同一物理站点，下一站随之变成反方向的相邻站。
    func toggleDirection() {
        var newSettings = settings
        if newSettings.currentStationID == nil {
            // 还没钉住当前站时先钉住，避免切换后默认站跳到另一头
            newSettings.currentStationID = currentStation?.id
        }
        newSettings.direction = settings.direction.opposite
        settings = newSettings
    }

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

    /// 指定方向下某站的下一站（最后一站的下一站回到第一站，方便环线）。
    func stationAfter(_ station: Station?, direction: RouteDirection) -> Station? {
        let ordered = orderedStations(direction: direction)
        guard ordered.count > 1 else { return nil }
        guard let station, let idx = ordered.firstIndex(where: { $0.id == station.id }) else {
            return ordered.first
        }
        return ordered[(idx + 1) % ordered.count]
    }

    /// 当前方向下某站的下一站。
    func stationAfter(_ station: Station?) -> Station? {
        stationAfter(station, direction: direction)
    }

    var nextStation: Station? { stationAfter(currentStation) }

    /// 按当前方向站序切上一站/下一站（offset 为 +1 是行车方向的下一站）。
    func moveCurrent(by offset: Int) {
        let ordered = orderedStations
        guard !ordered.isEmpty else { return }
        let idx = currentIndex ?? 0
        let newIdx = (idx + offset % ordered.count + ordered.count) % ordered.count
        settings.currentStationID = ordered[newIdx].id
    }

    func setCurrent(_ station: Station) {
        settings.currentStationID = station.id
    }

    // MARK: 音频解析

    /// 某站某种播报最终要播的音频（默认按当前方向）：
    /// 当前方向的站点专属音频 → 当前方向的全局默认 → 内置默认文案。
    /// 音频文件丢失（比如导入配置后没重新导入音频）时自动退回内置文案，保证有声音。
    func resolvedAudio(station: Station?, kind: AnnouncementKind,
                       direction: RouteDirection? = nil) -> AnnouncementAudio {
        let direction = direction ?? settings.direction
        let specific = station?.audio(direction: direction, kind: kind)
        let global = settings.globalAudio(direction: direction, kind: kind)
        if let specific, isUsable(specific) { return specific }
        if isUsable(global) { return global }
        return .tts(kind.defaultTemplate)
    }

    private func isUsable(_ audio: AnnouncementAudio) -> Bool {
        switch audio.kind {
        case .tts: return !audio.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .file: return audioFileExists(audio)
        }
    }

    /// 把文案里的 {站名}/{当前站}/{下一站} 换成真实站名。
    func renderedText(template: String, station: Station?, next: Station?) -> String {
        let stationName = station?.name.isEmpty == false ? station!.name : "本站"
        let nextName = next?.name.isEmpty == false ? next!.name : "终点站"
        return template
            .replacingOccurrences(of: "{站名}", with: stationName)
            .replacingOccurrences(of: "{当前站}", with: stationName)
            .replacingOccurrences(of: "{下一站}", with: nextName)
    }

    /// 播放前打包好：音频设置 + 朗读文案（文件播失败时兜底朗读）+ 文件地址。
    /// {下一站} 按当前方向的下一站替换（返程时是反方向的相邻站）。
    func playbackPayload(station: Station?, kind: AnnouncementKind)
        -> (audio: AnnouncementAudio, spokenText: String, fileURL: URL?) {
        let audio = resolvedAudio(station: station, kind: kind)
        let next = stationAfter(station, direction: direction)
        let template = audio.kind == .tts && !audio.text.isEmpty ? audio.text : kind.defaultTemplate
        let spoken = renderedText(template: template, station: station, next: next)
        let fileURL = audio.kind == .file ? audio.fileName.map { audioFileURL(fileName: $0) } : nil
        return (audio, spoken, fileURL)
    }

    // MARK: 导入音频文件

    /// 把用户选的音频文件复制进沙盒，返回对应的音频设置。
    func importAudioFile(from url: URL) throws -> AnnouncementAudio {
        let needsScope = url.startAccessingSecurityScopedResource()
        defer { if needsScope { url.stopAccessingSecurityScopedResource() } }

        let ext = url.pathExtension.isEmpty ? "m4a" : url.pathExtension.lowercased()
        let fileName = "\(UUID().uuidString).\(ext)"
        let destination = audioFileURL(fileName: fileName)
        try FileManager.default.copyItem(at: url, to: destination)
        return .file(fileName: fileName, displayName: url.lastPathComponent)
    }

    /// 录音文件的新地址（录音器直接往这里写）。
    func newRecordingURL() -> (url: URL, audio: AnnouncementAudio) {
        let fileName = "\(UUID().uuidString).m4a"
        return (audioFileURL(fileName: fileName),
                .file(fileName: fileName, displayName: "我的录音"))
    }

    // MARK: 配置导出 / 导入（只含站点和设置，不含音频文件）

    func exportConfigData() throws -> Data {
        let payload = PersistedData(stations: stations, settings: settings)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(payload)
    }

    func importConfig(data: Data) throws {
        let decoded = try JSONDecoder().decode(PersistedData.self, from: data)
        stations = decoded.stations
        var newSettings = decoded.settings
        if let id = newSettings.currentStationID,
           !decoded.stations.contains(where: { $0.id == id }) {
            newSettings.currentStationID = decoded.stations.first?.id
        }
        settings = newSettings
        insideStationIDs = []
        save()
    }
}

// MARK: - 定位自动播报判定

/// 每次定位更新时调用。进入启用站点的触发半径 → 按当前方向播到站并切到该站；
/// 离开半径+缓冲后才允许再次触发；同一站 60 秒冷却防重复。
/// 可选：离开当前站范围时按当前方向自动播发车。
func evaluateAutoAnnouncement(location: CLLocation, store: Store, engine: AudioEngine) {
    guard store.settings.autoAnnounceEnabled else { return }
    let now = Date()
    let cooldown: TimeInterval = 60

    var arrivalCandidates: [(station: Station, distance: Double)] = []

    for station in store.stations where station.isEnabled {
        guard let coordinate = station.coordinate else { continue }
        let stationLocation = CLLocation(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let distance = location.distance(from: stationLocation)
        let exitThreshold = max(station.radius * 1.5, station.radius + 100)

        if distance <= station.radius {
            if !store.insideStationIDs.contains(station.id) {
                store.insideStationIDs.insert(station.id)
                arrivalCandidates.append((station, distance))
            }
        } else if distance > exitThreshold, store.insideStationIDs.contains(station.id) {
            store.insideStationIDs.remove(station.id)
            // 自动发车：离开的是当前站才播
            if store.settings.autoDepartureEnabled,
               store.currentStation?.id == station.id,
               now.timeIntervalSince(store.lastDepartureTriggerAt[station.id] ?? .distantPast) > cooldown,
               !engine.isPlaying {
                store.lastDepartureTriggerAt[station.id] = now
                let payload = store.playbackPayload(station: station, kind: .departure)
                engine.play(title: "\(store.direction.title) · \(station.name) · 发车播报", tag: .departure,
                            audio: payload.audio, spokenText: payload.spokenText,
                            fileURL: payload.fileURL, speechRate: store.settings.speechRate)
            }
        }
    }

    // 同时进入多个站范围时只播最近的一个，其余已标记为“在范围内”不会补播
    guard let nearest = arrivalCandidates.min(by: { $0.distance < $1.distance }) else { return }
    let station = nearest.station
    store.setCurrent(station)
    guard now.timeIntervalSince(store.lastArrivalTriggerAt[station.id] ?? .distantPast) > cooldown else { return }
    store.lastArrivalTriggerAt[station.id] = now
    // 正在播别的（比如手动点的）就不打断，只切当前站
    guard !engine.isPlaying else { return }
    let payload = store.playbackPayload(station: station, kind: .arrival)
    engine.play(title: "\(store.direction.title) · \(station.name) · 到站播报", tag: .arrival,
                audio: payload.audio, spokenText: payload.spokenText,
                fileURL: payload.fileURL, speechRate: store.settings.speechRate)
}
