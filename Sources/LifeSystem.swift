import SwiftUI
import CoreAudio
import IOKit.ps

enum Sky: String, CaseIterable {
    case clear = "晴天", rain = "下雨", snow = "下雪", other = "其他天气"

    case cloudy = "乌云", thunder = "雷雨", gale = "狂风"
    var raining: Bool { self == .rain || self == .thunder }
    static func resolve(code: Int, daylight: Bool) -> Sky {
        switch code {
        case 0, 1: return daylight ? .clear : .other
        case 71, 73, 75, 77, 85, 86: return .snow
        case 2, 3: return .cloudy
        case 51...67, 80...82: return .rain
        case 95...99: return .thunder
        default: return .other
        }
    }
}

struct WeatherCity: Codable, Identifiable, Equatable {
    let id: Int, name: String, admin1: String?, country: String?
    let latitude, longitude: Double
    var label: String { [name, admin1, country].compactMap { $0 }.joined(separator: " · ") }
}

struct LocalWeather: Decodable {
    struct Current: Decodable {
        let weather_code, is_day: Int
        let temperature_2m: Double
        let wind_speed_10m, wind_gusts_10m, wind_direction_10m: Double?
    }
    let current: Current
    static let fields = "weather_code,is_day,temperature_2m,wind_speed_10m,wind_gusts_10m,wind_direction_10m"
    var wind: Breeze {
        Breeze(speed:current.wind_speed_10m ?? 0, gust:current.wind_gusts_10m ?? 0,
               from:current.wind_direction_10m ?? 270)
    }
    var sky: Sky { .resolve(code: current.weather_code, daylight: current.is_day == 1) }
}

/// Only a confirmed city is persisted. Never request location or guess it from the IP.
final class LifePreferences: ObservableObject {
    private let defaults: UserDefaults
    private let session: URLSession
    private var searchTask: Task<Void, Never>?, forecastTask: Task<Void, Never>?
    private var nextRefresh = Date.distantPast
    private var lastSuccess = Date.distantPast
    @Published private(set) var city: WeatherCity?
    @Published private(set) var results = [WeatherCity]()
    @Published private(set) var searchStatus = ""
    @Published private(set) var status = ""
    @Published private(set) var sky: Sky? { didSet { if sky == nil { wind = .calm } } }
    private(set) var wind = Breeze.calm
    @Published private(set) var simulation: Sky?
    private var simulationEnd = Date.distantPast
    func simulate(_ weather: Sky?) {
        simulation = weather
        simulationEnd = Date().addingTimeInterval(20)
    }
    func conditions(at date: Date = Date()) -> (Sky?,Breeze) {
        if simulation != nil && date >= simulationEnd { simulation = nil }
        if let simulation {
            return (simulation,simulation == .gale ? .demo : .calm)
        }
        return enabled ? (sky,wind) : (nil,.calm)
    }
    @Published var enabled: Bool {
        didSet {
            simulation = nil
            defaults.set(enabled, forKey: "life.weather")
            if enabled { refresh() }
            else {
                searchTask?.cancel()
                forecastTask?.cancel()
                searchStatus = ""; results = []; status = ""; sky = nil
                nextRefresh = .distantPast
            }
        }
    }
    @Published var battery: Bool { didSet { defaults.set(battery, forKey: "life.battery") } }
    @Published var airPods: Bool { didSet { defaults.set(airPods, forKey: "life.airPods") } }
    @Published var routine: Bool { didSet { defaults.set(routine, forKey: "life.routine") } }
    @Published var routineOffset: Int { didSet { defaults.set(routineOffset,forKey:"life.routineOffset") } }
    func routineDate(_ date: Date) -> Date { date.addingTimeInterval(Double(routineOffset)*3600) }
    @Published var currentActivity = ""
    var preview: ((Routine) -> Void)?
    init(defaults: UserDefaults, session: URLSession = URLSession(configuration: .ephemeral)) {
        self.session = session
        battery = defaults.object(forKey: "life.battery") as? Bool ?? true
        airPods = defaults.object(forKey: "life.airPods") as? Bool ?? true
        routineOffset = max(-2,min(2,defaults.integer(forKey:"life.routineOffset")))
        routine = defaults.object(forKey: "life.routine") as? Bool ?? true
        self.defaults = defaults
        enabled = defaults.bool(forKey: "life.weather")
        city = defaults.data(forKey: "life.city").flatMap { try? JSONDecoder().decode(WeatherCity.self, from: $0) }
    }
    private func get<T: Decodable>(_ endpoint: String, _ params: [String:String]) async throws -> T {
        var components = URLComponents(string: endpoint)!
        components.queryItems = params.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components.url else { throw URLError(.badURL) }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }
    func search(_ name: String) {
        guard enabled else { return }
        searchTask?.cancel()
        results = []
        let query = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { searchStatus = "请至少输入两个字"; return }
        searchStatus = "正在查找城市…"
        searchTask = Task { @MainActor in
            struct Matches: Decodable { let results: [WeatherCity]? }
            do {
                let matches: Matches = try await get("https://geocoding-api.open-meteo.com/v1/search",
                    ["name": query, "language":"zh", "count":"5"])
                guard !Task.isCancelled else { return }
                results = matches.results ?? []
                searchStatus = results.isEmpty ? "未找到，请试试拼音或英文名" : "选择天气所在城市"
            } catch {
                if !Task.isCancelled { searchStatus = "无法查找城市，请检查网络后重试" }
            }
        }
    }
    func choose(_ selection: WeatherCity?) {
        city = selection
        defaults.set(selection.flatMap { try? JSONEncoder().encode($0) }, forKey: "life.city")
        searchTask?.cancel()
        forecastTask?.cancel()
        results = []; searchStatus = ""; sky = nil; status = ""
        nextRefresh = .distantPast
        refresh()
    }
    func refresh(now: Date = Date(), force: Bool = false) {
        guard enabled, let city else { return }
        if now.timeIntervalSince(lastSuccess) >= 7200 { sky = nil }
        guard force || now >= nextRefresh else { return }
        nextRefresh = now.addingTimeInterval(600)
        forecastTask?.cancel()
        status = "正在更新天气…"
        forecastTask = Task { @MainActor in
            do {
                let report: LocalWeather = try await get("https://api.open-meteo.com/v1/forecast", [
                    "latitude":String(city.latitude), "longitude":String(city.longitude),
                    "current":LocalWeather.fields, "wind_speed_unit":"kmh"])
                guard !Task.isCancelled else { return }
                lastSuccess = Date()
                nextRefresh = lastSuccess.addingTimeInterval(1800)
                sky = report.sky
                wind = report.wind
                status = "\(report.sky.rawValue) · \(report.current.temperature_2m.formatted()) °C" + (wind.strong ? " · 强风" : "")
            } catch {
                if !Task.isCancelled { status = "天气更新失败，10 分钟后重试" }
            }
        }
    }
}

enum Earwear: Equatable {
    case buds, pro, max
    static func detect(_ name: String, bluetoothOutput: Bool = false) -> Self? {
        let key = name.lowercased().filter { !$0.isWhitespace }
        guard !["speaker","soundbar","soundlink","音响","音箱","扬声器","homepod","车载","television"].contains(where:key.contains) else { return nil }
        if !key.contains("airpods") {
            return bluetoothOutput || ["sony","wh-","wf-","bose","beats","headphone","earbud","耳机"].contains(where:key.contains) ? .buds : nil
        }
        if key.contains("airpodsmax") { return .max }
        return key.contains("airpodspro") ? .pro : .buds
    }

    /// Core Audio only exposes connected audio devices. No pairing or microphone access.
    static func connected() -> Self? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                       mElement: kAudioObjectPropertyElementMain)
        }
        func number(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
            var key = address(selector), result: UInt32 = 0, bytes: UInt32 = 4
            return AudioObjectGetPropertyData(device, &key, 0, nil, &bytes, &result) == noErr ? result : 0
        }
        var key = address(kAudioHardwarePropertyDevices), bytes: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &bytes) == noErr, bytes > 0 else { return nil }
        var devices = [AudioObjectID](repeating: 0, count: Int(bytes)/4)
        guard AudioObjectGetPropertyData(system, &key, 0, nil, &bytes, &devices) == noErr else { return nil }
        let output = number(system, kAudioHardwarePropertyDefaultOutputDevice)
        for id in [output] + devices.filter({ $0 != output }) where id != 0 {
            let transport = number(id, kAudioDevicePropertyTransportType)
            guard transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE,
                  number(id, kAudioDevicePropertyDeviceIsAlive) == 1 else { continue }
            var streams = address(kAudioDevicePropertyStreams)
            streams.mScope = kAudioDevicePropertyScopeOutput
            var length: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id,&streams,0,nil,&length) == noErr, length > 0 else { continue }
            var names = [String]()
            for selector in [kAudioObjectPropertyModelName, kAudioObjectPropertyName] {
                var property = address(selector), value: Unmanaged<CFString>?
                var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
                if AudioObjectGetPropertyData(id, &property, 0, nil, &size, &value) == noErr,
                   let label = value?.takeRetainedValue() as String? { names.append(label) }
            }
            if !names.isEmpty, let model = detect(names.joined(separator:" "),bluetoothOutput:true) { return model }
        }
        return nil
    }
}

struct MacBattery: Equatable {
    let percent: Int, plugged: Bool
    var tired: Bool { !plugged && percent <= 20 }
    static func read() -> Self? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let fields = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String:Any],
                  fields[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let value = fields[kIOPSCurrentCapacityKey] as? Int,
                  let full = fields[kIOPSMaxCapacityKey] as? Int, full > 0,
                  let state = fields[kIOPSPowerSourceStateKey] as? String else { continue }
            return Self(percent: 100 * value / full, plugged: state == kIOPSACPowerValue)
        }
        return nil
    }
    enum Change { case low, restored }
    func change(from previous: Self?) -> Change? {
        if tired && previous?.tired != true { return .low }
        if plugged && previous?.plugged == false { return .restored }
        return nil
    }
}

enum Routine: String, CaseIterable {
    case wake = "早安伸展", read = "看书", lunch = "吃便当", coffee = "喝咖啡", nap = "打瞌睡"
    case pajamas = "换睡衣", sleep = "抱枕入睡", play = "自己玩"
    var duration: Double {
        switch self {
        case .wake, .play: return 7
        case .read: return 90
        case .lunch: return 42
        case .coffee, .nap: return 24
        case .pajamas: return 12
        case .sleep: return 300
        }
    }
    var seated: Bool { [.read, .lunch, .coffee, .nap, .sleep].contains(self) }
    static func nightwear(_ hour: Int) -> Bool { hour >= 20 || hour < 6 }
    static func nightStart(_ date: Date, calendar: Calendar = .current) -> Date? {
        let hour = calendar.component(.hour, from:date)
        guard nightwear(hour) else { return nil }
        return calendar.date(byAdding:.day,value:hour < 6 ? -1 : 0,to:calendar.startOfDay(for:date))
    }
}

struct DailySchedule {
    private var previous: Routine?
    private var next = 0.0, lastIdle = -Double.infinity
    private var afternoonNap = false
    static func period(_ hour: Int) -> Routine {
        switch hour {
        case 6..<9: return .wake
        case 9..<12: return .read
        case 12..<14: return .lunch
        case 14..<18: return .coffee
        case 18..<20: return .play
        case 20..<23: return .pajamas
        case 23, 0..<6: return .sleep
        default: return .play
        }
    }
    mutating func pick(hour: Int, idle: Double, now: Double) -> Routine? {
        let period = Self.period(hour)
        let task: Routine = period == .coffee && afternoonNap ? .nap : period
        if period != previous {
            previous = period
            next = now
        }
        if now >= next {
            if task == .nap || task == .coffee { afternoonNap.toggle() }
            next = now + (task == .sleep ? task.duration : task == .read || task == .coffee || task == .nap ? 2700 : 86400)
            lastIdle = now
            return task
        }
        if idle >= 300 && now - lastIdle >= 300 && task != .sleep {
            lastIdle = now
            return .play
        }
        return nil
    }
}

struct LifeSettings: View {
    @ObservedObject var life: LifePreferences
    @State private var query = ""
    var body: some View {
        Section("作息与设备") {
            Toggle("按本地时间自主生活", isOn: $life.routine)
            if life.routine {
                Picker("作息时间", selection:$life.routineOffset) {
                    Text("早起（提前 2 小时）").tag(2)
                    Text("标准").tag(0)
                    Text("夜猫子（推迟 2 小时）").tag(-2)
                }
                HStack {
                    Text(life.currentActivity.isEmpty ? "早安伸展、读书、午餐、下午茶、傍晚娱乐与夜间休息" : life.currentActivity)
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Menu("体验作息") {
                        ForEach(Routine.allCases, id: \.self) { scene in
                            Button(scene.rawValue) { life.preview?(scene) }
                        }
                    }.fixedSize()
                }
            }
            Toggle("电量低至 20% 时犯困，接上电源时打起精神", isOn: $life.battery)
            Toggle("连接蓝牙耳机时戴上律动头戴耳机", isOn: $life.airPods)
        }
        Section("天气") {
            HStack {
                Toggle("天气互动与风力效果", isOn: $life.enabled)
                Spacer()
                Menu(life.simulation.map { "体验中 · " + $0.rawValue } ?? "体验天气") {
                    ForEach(Sky.allCases.filter { $0 != .other }, id: \.self) { state in
                        Button(state.rawValue) { life.simulate(state) }
                    }
                    Divider()
                    Button("结束体验") { life.simulate(nil) }
                }.fixedSize()
            }
            Text("体验天气持续 20 秒，无需联网。开启后可选择城市跟随当地天气。")
                .font(.caption).foregroundStyle(.secondary)
            if life.enabled {
                if let city = life.city {
                    HStack {
                        Text(city.label)
                        Text(life.status).foregroundStyle(.secondary)
                        Spacer()
                        Button("刷新") { life.refresh(force: true) }
                        Button("移除") { life.choose(nil) }
                    }
                }
                HStack {
                    TextField("输入城市名或拼音", text: $query).onSubmit { life.search(query) }
                    Button("查找城市") { life.search(query) }
                }
                if !life.searchStatus.isEmpty { Text(life.searchStatus).font(.caption) }
                ForEach(life.results) { city in
                    Button(city.label) { life.choose(city); query = "" }
                }
                Text("仅向 [Open-Meteo](https://open-meteo.com/) 发送搜索词或选定城市的坐标，每 30 分钟更新。城市数据来自 GeoNames。")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The top priority owns the body. Audio progress and passive accessories can coexist.
struct LifeContext {
    enum Owner { case unavailable, manual, reminder, attention, music, work, routine }
    let unavailable, manual, reminder, attention, music, work: Bool
    var owner: Owner {
        if unavailable { return .unavailable }
        if manual { return .manual }
        if reminder { return .reminder }
        if attention { return .attention }
        if music { return .music }
        if work { return .work }
        return .routine
    }
    static func interruptsMusic(_ event: CodexEvent) -> Bool {
        event.needsAttention || event == .failed
    }
}

struct InterruptedRitual {
    let task: Routine
    let remaining: Double
    let hour: Int
    let expires: Double
    func valid(now: Double, hour: Int) -> Bool {
        now < expires && remaining > 4 && task.seated && task != .nap &&
        DailySchedule.period(hour) == DailySchedule.period(self.hour)
    }
}
