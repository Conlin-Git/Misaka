import AppKit
import OSLog

/// A zip for bug reports: the Mac and the app, this run's log, the preferences and the imported files by name and size.
enum Diagnostics {
    static let contentsSummary = "版本号和 build 号、macOS 版本、机型、屏幕和刷新率；本次运行以来（最多最近 24 小时）的应用日志；"
        + "偏好设置的键和值（大块二进制数据只记大小）；已导入角色和服装的名称与大小，不含文件本身。"
    static let logWindow: TimeInterval = 24*3600
    static let logLimit = 20_000

    static func defaultFileName(now: Date = Date()) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier:"en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmm"
        return "汐见音羽-诊断信息-\(format.string(from:now)).zip"
    }

    /// Gathers on the main thread what needs it, reads the log and writes the zip in the background.
    /// `preferences` defaults to the app's own preference domain.
    static func export(library: Library, preferences: [String:Any]? = nil, to url: URL,
                       completion: @escaping (Error?) -> Void) {
        let domain = preferences ?? Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:)) ?? [:]
        var files = ["系统信息.txt":system(),"偏好设置.txt":Self.preferences(domain),"角色与服装.txt":imports(library)]
        DispatchQueue.global(qos:.userInitiated).async {
            files["日志.txt"] = logs(since:Date().addingTimeInterval(-logWindow))
            let result = Result { try writeZip(files,to:url) }
            DispatchQueue.main.async {
                if case .failure(let error) = result { completion(error) } else { completion(nil) }
            }
        }
    }

    // MARK: Contents

    static func system() -> String {
        let info = Bundle.main.infoDictionary ?? [:]
        let process = ProcessInfo.processInfo
        var lines = [
            "汐见音羽 \(info["CFBundleShortVersionString"] ?? "?")（build \(info["CFBundleVersion"] ?? "?")）",
            "包标识：\(Bundle.main.bundleIdentifier ?? "?")",
            "应用位置：\(Bundle.main.bundlePath)",
            "macOS：\(process.operatingSystemVersionString)",
            "机型：\(sysctl("hw.model") ?? "?")",
            "处理器：\(sysctl("machdep.cpu.brand_string") ?? "?")",
            "内存：\(ByteCountFormatter.string(fromByteCount:Int64(process.physicalMemory),countStyle:.memory))",
            "低电量模式：\(process.isLowPowerModeEnabled ? "开" : "关")",
            "温度状态：\(["正常","偏高","严重","危急"][min(3,process.thermalState.rawValue)])",
            "导出时间：\(ISO8601DateFormatter().string(from:Date()))",
            "",
            "屏幕："
        ]
        for (index,screen) in NSScreen.screens.enumerated() {
            let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            let mode = id.flatMap(CGDisplayCopyDisplayMode)
            let refresh = mode.map { $0.refreshRate > 0 ? String(format:"%.0f Hz",$0.refreshRate) : "未报告" } ?? "未知"
            let size = screen.frame.size, scale = screen.backingScaleFactor
            lines.append("  \(index+1). \(screen.localizedName)：\(Int(size.width))×\(Int(size.height)) 点，"
                         + "\(Int(size.width*scale))×\(Int(size.height*scale)) 像素（\(scale)x），"
                         + "最高 \(screen.maximumFramesPerSecond) 帧，当前模式 \(refresh)\(screen == NSScreen.main ? "，主屏幕" : "")")
        }
        return lines.joined(separator:"\n")+"\n"
    }

    static func sysctl(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name,nil,&size,nil,0) == 0, size > 0 else { return nil }
        var buffer = [CChar](repeating:0,count:size)
        guard sysctlbyname(name,&buffer,&size,nil,0) == 0 else { return nil }
        return String(cString:buffer)
    }

    /// Every key and value, sorted by key; binary data only by its size.
    static func preferences(_ values: [String:Any]) -> String {
        values.keys.sorted().map { "\($0) = \(describe(values[$0]!))" }.joined(separator:"\n")+"\n"
    }
    static func describe(_ value: Any) -> String {
        switch value {
        case let data as Data: return "<二进制数据，\(data.count) 字节>"
        case let text as String: return "\"\(text.replacingOccurrences(of:"\n",with:"\\n"))\""
        case let number as NSNumber:
            return CFGetTypeID(number) == CFBooleanGetTypeID() ? (number.boolValue ? "true" : "false") : number.stringValue
        case let date as Date: return ISO8601DateFormatter().string(from:date)
        case let list as [Any]: return "["+list.map(describe).joined(separator:", ")+"]"
        case let map as [String:Any]: return "{"+map.keys.sorted().map { "\($0): \(describe(map[$0]!))" }.joined(separator:", ")+"}"
        default: return String(describing:value)
        }
    }

    /// Imported characters and every wardrobe item, by name and size on disk.
    static func imports(_ library: Library) -> String {
        var lines = [String]()
        for profile in library.profiles {
            let builtIn = profile.id == "original"
            let size = builtIn ? "" : "，\(bytes(library.folder(profile.id)))"
            lines.append("\(profile.name)（\(builtIn ? "内置角色" : "导入角色")\(size)）")
            let items = library.wardrobe(profile.id)
            if items.isEmpty { lines.append("  服装：无") }
            for item in items {
                lines.append("  服装：\(item.spec.name)（\(item.spec.slot.rawValue)，\(bytes(item.folder))）")
            }
        }
        return lines.joined(separator:"\n")+"\n"
    }
    private static func bytes(_ folder: URL) -> String {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey,.fileSizeKey,.isRegularFileKey]
        var total = 0
        let walker = FileManager.default.enumerator(at:folder,includingPropertiesForKeys:keys)
        while let file = walker?.nextObject() as? URL {
            guard let values = try? file.resourceValues(forKeys:Set(keys)), values.isRegularFile == true else { continue }
            total += values.totalFileAllocatedSize ?? values.fileSize ?? 0
        }
        return ByteCountFormatter.string(fromByteCount:Int64(total),countStyle:.file)
    }

    /// This process's log since `since`: everything from the app's own subsystems, and errors from the frameworks it uses.
    static func logs(since: Date) -> String {
        do {
            let store = try OSLogStore(scope:.currentProcessIdentifier)
            var lines = [String]()
            let format = ISO8601DateFormatter()
            format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
            for case let entry as OSLogEntryLog in try store.getEntries(at:store.position(date:since)) {
                let ours = entry.subsystem.hasPrefix("local.shiomi-otoha")
                guard ours || entry.level == .error || entry.level == .fault else { continue }
                let level = [.debug:"debug",.info:"info",.notice:"notice",.error:"error",.fault:"fault"][entry.level] ?? "log"
                lines.append("\(format.string(from:entry.date)) [\(level)] \(entry.subsystem) \(entry.category)：\(entry.composedMessage)")
                if lines.count > logLimit { lines.removeFirst(lines.count-logLimit) }
            }
            let from = max(since,processStart() ?? since)
            let header = "本进程 \(ProcessInfo.processInfo.processIdentifier) 的日志，自 \(format.string(from:from)) 起，共 \(lines.count) 条。"
            return ([header,""]+lines).joined(separator:"\n")+"\n"
        } catch {
            return "无法读取日志：\(error.localizedDescription)\n"
        }
    }
    /// When this process started; the log of the current process begins there.
    private static func processStart() -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var name = [CTL_KERN,KERN_PROC,KERN_PROC_PID,getpid()]
        guard Darwin.sysctl(&name,4,&info,&size,nil,0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970:Double(start.tv_sec)+Double(start.tv_usec)/1_000_000)
    }

    /// One folder of text files, zipped with ditto so Finder and Archive Utility open it as usual.
    static func writeZip(_ files: [String:String], to url: URL) throws {
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("otoha-diagnostics-\(UUID().uuidString)")
        let folder = staging.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
        defer { try? FileManager.default.removeItem(at:staging) }
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        for (name,text) in files { try text.write(to:folder.appendingPathComponent(name),atomically:true,encoding:.utf8) }
        if FileManager.default.fileExists(atPath:url.path) { try FileManager.default.removeItem(at:url) }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath:"/usr/bin/ditto")
        zip.arguments = ["-c","-k","--sequesterRsrc","--keepParent",folder.path,url.path]
        try zip.run()
        zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw PetError("压缩诊断包失败") }
    }
}
