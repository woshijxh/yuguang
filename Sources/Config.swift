import AppKit

// MARK: - 定时器工具

/// `Timer.scheduledTimer` 只挂在 RunLoop 的 .default 模式：菜单展开、拖动窗口、
/// 滚动条跟踪时 RunLoop 会切到 .eventTracking，定时器就停摆（菜单栏应用里最容易被忽略的坑）。
/// 统一挂到 .common（覆盖 default / eventTracking / modalPanel），行情轮询、轮播、
/// 收盘汇总、搜索防抖在用户操作期间也能按时触发。
@discardableResult
func makeCommonTimer(interval: TimeInterval, repeats: Bool, _ block: @escaping () -> Void) -> Timer {
    let t = Timer(timeInterval: interval, repeats: repeats) { _ in block() }
    RunLoop.main.add(t, forMode: .common)
    return t
}

// MARK: - 配置

struct Stock {
    var code: String   // sh600519 / sz000001 / hk00700 / usAAPL / sh000001(指数)
    var alias: String  // 显示名
}

/// 自选股分组：每组有各自的股票列表、状态栏勾选与排序
struct StockGroup {
    var name: String
    var stocks: [Stock] = []
    var bar: [String] = []
}

struct Config {
    static let defaultGroupName = "默认"

    var groups: [StockGroup] = []
    var activeGroupName = ""          // 当前分组名（找不到时回落到第一组）
    var barFormat = "pct"             // pct | price | full | icon
    var barTemplate = ""              // 非空且 barFormat != icon 时优先于 barFormat，占位符见 BarTemplate
    var barSeparator = "  "           // 单行里各只股票之间的分隔符（单行轮播不插在字段之间；多行时非空白分隔符画成竖线列）
    var barFontSize: Double = 0       // 状态栏字号（0 = 自动：1 行 12pt / 2 行 9.5pt）
    var barSpacing: Double = 2        // 状态栏各列之间的间距（pt）
    var appearance = "auto"           // 应用外观: auto=跟随系统 | light=浅色 | dark=深色（菜单栏那小块由系统/壁纸决定，不受此影响）
    var monoMode = false              // 全局黑白模式：所有页面、浮窗、图表、钉窗与菜单栏去色为黑白灰
    var bgOpacity: Double = 0.25      // 背景不透明度: 0.0=极透玻璃 ~ 1.0=实底（仅调整玻璃背景层，文字保持清晰）
    var updateFeedURL = ""            // 在线更新源：托管 update.json 的 https 地址（本机联调可用 http://127.0.0.1）
    var interval: Double = 30         // 交易时段刷新间隔（秒）
    var quietIcon = "fish"            // 老板模式矢量图标: fish/glimpse/wave/dot/text（默认纯矢量，无 Emoji）
    var quietTitle = ""               // 自定义老板模式文字（quietIcon == "text" 或手动填入时生效）
    var upIsRed = true                // true: 红涨绿跌（A股习惯）
    var startQuiet = false            // 启动即进入老板模式
    var bossHotkey = "⌥H"             // 全局老板键：⌥H / ⌥G / none（实时生效）
    var panelHotkey = "none"          // 全局唤出下拉面板：⌥S / ⌥D / ⌥Q / none
    var alertPct: Double = 0          // 涨跌幅提醒阈值（百分比，0=关闭），如 5 表示 ±5% 提醒
    var alertMode = "cross"           // cross=穿越阈值提醒一次（回落重新武装）| every=持续超限就重复提醒 | once=每次启动只提醒一次
    var alertCooldown: Double = 300   // every 模式下同一只票的最小提醒间隔（秒）
    var dndStart = ""                 // 免打扰开始 "22:00"（本地时间，空=关闭）
    var dndEnd = ""                   // 免打扰结束 "08:00"
    var dailySummary = ""             // 每日收盘汇总通知时间 "15:05"（北京时间，空=关闭）
    var barShowName = true            // 状态栏是否显示股票名称
    var barProfitMode = "none"        // 状态栏盈余显示：none=关闭 | today=今日盈亏 | total=总盈亏 | both=今日+总盈亏
    var barRows = 1                   // 状态栏行数（1-2），>1 时多只股票纵向堆叠
    var barIcon = "none"              // 状态栏前置矢量图标: glimpse/chart/trend/fish/wave/dot/none
    var barRotate: Double = 0         // 状态栏轮播间隔（秒，0=关闭），勾选股票多于行数时按页轮播
    var barColorful = true            // 状态栏涨跌是否着色（false=单色，仅箭头+数值）
    var barMonoColor = ""             // 单色模式自定义色（空=自动适配状态栏深浅）
    var holdings: [String: Double] = [:]   // 持仓股数 code -> 股数（0/缺省=未持仓）
    var costs: [String: Double] = [:]      // 每股成本 code -> 成本价（配合持仓算总盈亏）
    var alertPrices: [String: Double] = [:]   // 到价提醒 code -> 阈值（0=无）
    var alertPriceLows: [String: Double] = [:] // 下穿止损提醒 code -> 阈值（0=无；与 alertPrices 组成双阈值）
    var alertSpeedPct: Double = 0             // 急拉急跌异动提醒阈值（百分比，0=关闭）
    var alertVolRatio: Double = 0             // 放量异动量比阈值（0=关闭，如 3.0）
    var alertSessionBell: Bool = false        // A 股开盘/午休/收盘轻提示
    var pinnedStocks: [String] = []        // 钉在桌面的股票代码（可多只同时钉）
    var showSparkline = true               // 下拉列表是否显示迷你分时曲线
    var notes: [String: String] = [:]      // 个股备注 / 交易计划 code -> 文本
    var barKeyMigrated = false             // 运行时标记：bar 从「别名」迁移成了「代码」（不写进 JSON）

    /// 配置目录；GUPIAO_HOME 可覆盖（自己测试/想同时跑两份配置时用，日常不必设置）
    static var baseDir: URL {
        if let override = ProcessInfo.processInfo.environment["GUPIAO_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override)
        }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/gupiao")
    }

    static var url: URL { baseDir.appendingPathComponent("config.json") }

    static func isValidColorHex(_ text: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "0123456789ABCDEFabcdef")
        guard text.count == 3 || text.count == 6,
              text.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return false }
        return true
    }

    static func color(fromHex text: String) -> NSColor? {
        var hex = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard isValidColorHex(hex) else { return nil }
        if hex.count == 3 {
            hex = hex.map { String(repeating: String($0), count: 2) }.joined()
        }
        var value: UInt64 = 0
        guard Scanner(string: hex).scanHexInt64(&value) else { return nil }
        return NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255.0,
                       green: CGFloat((value >> 8) & 0xFF) / 255.0,
                        blue: CGFloat(value & 0xFF) / 255.0,
                       alpha: 1)
    }

    static func hex(from color: NSColor) -> String {
        let c = color.usingColorSpace(.sRGB) ?? NSColor.black
        func part(_ v: CGFloat) -> String { String(format: "%02X", min(255, max(0, Int(round(v * 255))))) }
        return part(c.redComponent) + part(c.greenComponent) + part(c.blueComponent)
    }

    // MARK: 分组访问器（其余代码继续按 cfg.stocks / cfg.bar 读写「当前分组」）

    /// 当前分组下标；activeGroupName 找不到时回落第一组
    var activeIndex: Int {
        if let i = groups.firstIndex(where: { $0.name == activeGroupName }) { return i }
        return 0
    }

    var activeGroup: StockGroup {
        groups.indices.contains(activeIndex)
            ? groups[activeIndex]
            : StockGroup(name: Self.defaultGroupName)
    }

    var stocks: [Stock] {
        get { groups.indices.contains(activeIndex) ? groups[activeIndex].stocks : [] }
        set {
            guard groups.indices.contains(activeIndex) else { return }
            groups[activeIndex].stocks = newValue
        }
    }

    var bar: [String] {
        get { groups.indices.contains(activeIndex) ? groups[activeIndex].bar : [] }
        set {
            guard groups.indices.contains(activeIndex) else { return }
            groups[activeIndex].bar = newValue
        }
    }

    /// 全部组的股票并集（拉行情用：只拉当前组会让切换分组后短暂无数据）
    var allCodes: [String] {
        var seen = Set<String>()
        var codes: [String] = []
        for g in groups {
            for s in g.stocks where seen.insert(s.code).inserted { codes.append(s.code) }
        }
        for code in pinnedStocks where seen.insert(code).inserted { codes.append(code) }
        for code in MarketBar.codes where seen.insert(code).inserted { codes.append(code) }   // 顶部大盘条
        return codes
    }

    /// 代码 -> 别名（跨分组，钉窗/提醒用）
    func anyStock(code: String) -> Stock? {
        for g in groups {
            if let s = g.stocks.first(where: { $0.code == code }) { return s }
        }
        return nil
    }

    /// bar 以代码为主键（别名可能重复，代码不会）；旧配置里存的是别名，这里一次性迁移成代码
    mutating func normalizeBarKeys() {
        for i in groups.indices {
            var aliasToCode: [String: String] = [:]
            for stock in groups[i].stocks where aliasToCode[stock.alias] == nil {
                aliasToCode[stock.alias] = stock.code
            }
            let codes = Set(groups[i].stocks.map(\.code))
            var seen = Set<String>()
            var converted: [String] = []
            for key in groups[i].bar {
                let code = codes.contains(key) ? key : (aliasToCode[key] ?? key)
                if code != key { barKeyMigrated = true }
                if seen.insert(code).inserted { converted.append(code) }
            }
            groups[i].bar = converted
        }
    }

    /// 归一化：保证至少一个分组、组名唯一非空、activeGroupName 有效、bar 用代码
    mutating func normalizeGroups() {
        if groups.isEmpty {
            groups = [StockGroup(name: Self.defaultGroupName,
                                 stocks: [
                                    Stock(code: "sh000001", alias: "上证"),
                                    Stock(code: "sz399001", alias: "深成"),
                                    Stock(code: "sh000300", alias: "沪深300"),
                                    Stock(code: "sz399006", alias: "创业板"),
                                    Stock(code: "sh600519", alias: "茅台"),
                                 ],
                                 bar: ["上证", "沪深300"])]
        }
        var used = Set<String>()
        for i in groups.indices {
            var name = groups[i].name.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { name = Self.defaultGroupName }
            if used.contains(name) {
                var n = 2
                while used.contains("\(name) \(n)") { n += 1 }
                name = "\(name) \(n)"
            }
            used.insert(name)
            groups[i].name = name
        }
        if !used.contains(activeGroupName) { activeGroupName = groups[0].name }
        if groups.indices.contains(activeIndex) { activeGroupName = groups[activeIndex].name }
        normalizeBarKeys()
    }

    /// 新建分组并切换过去；返回是否成功（重名或空名失败）
    mutating func addGroup(named raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !groups.contains(where: { $0.name == name }) else { return false }
        groups.append(StockGroup(name: name))
        activeGroupName = name
        return true
    }

    mutating func renameGroup(from old: String, to raw: String) -> Bool {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != old,
              !groups.contains(where: { $0.name == name }),
              let i = groups.firstIndex(where: { $0.name == old }) else { return false }
        groups[i].name = name
        if activeGroupName == old { activeGroupName = name }
        return true
    }

    /// 删除分组（最后一组不可删）；返回删除后应切换到的分组名
    @discardableResult
    mutating func removeGroup(named name: String) -> Bool {
        guard groups.count > 1, let i = groups.firstIndex(where: { $0.name == name }) else { return false }
        groups.remove(at: i)
        activeGroupName = groups[min(i, groups.count - 1)].name
        return true
    }

    static func parseStock(_ raw: String) -> Stock {
        let parts = raw.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2, !parts[1].isEmpty {
            return Stock(code: String(parts[0]), alias: String(parts[1]))
        }
        return Stock(code: raw, alias: raw)
    }

    static func load() -> Config {
        var c = Config()
        var legacyFile = false
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            if let data = try? Data(contentsOf: url),
               let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
                legacyFile = obj["groups"] == nil
                c.apply(obj)
            } else {
                // 已有配置文件但读不出来或 JSON 损坏：先备份原文件，绝不让默认模板无声覆盖用户的自选/持仓/成本
                let backup = url.deletingLastPathComponent()
                    .appendingPathComponent("config.corrupt-\(Int(Date().timeIntervalSince1970)).json")
                try? fm.copyItem(at: url, to: backup)
                NSLog("gupiao: 配置文件解析失败，已备份原文件到 %@，本次使用默认配置", backup.path)
                c.write()
            }
        } else {
            c.write()   // 首次运行写出模板，方便直接编辑
        }
        c.normalizeGroups()
        if legacyFile || c.barKeyMigrated {
            // 旧版配置（只有顶层 stocks/bar，或 bar 里存的是别名）一次性迁移后写回
            c.write()
            NSLog("gupiao: 配置已升级为当前格式（分组 / bar 用代码）\(url.path)")
        }
        return c
    }

    /// 解析配置字典（load 与「导入配置」共用）
    mutating func apply(_ obj: [String: Any]) {
        // 分组：优先读 groups；旧版配置只有顶层 stocks/bar，这里包成「默认」组
        if let raw = obj["groups"] as? [[String: Any]], !raw.isEmpty {
            groups = raw.map { g in
                StockGroup(name: (g["name"] as? String) ?? Self.defaultGroupName,
                           stocks: (g["stocks"] as? [String])?.map(Self.parseStock) ?? [],
                           bar: (g["bar"] as? [String]) ?? [])
            }
        } else if obj["stocks"] != nil || obj["bar"] != nil {
            groups = [StockGroup(name: Self.defaultGroupName,
                                 stocks: ((obj["stocks"] as? [String]) ?? []).map(Self.parseStock),
                                 bar: (obj["bar"] as? [String]) ?? [])]
        }
        if let s = obj["activeGroup"] as? String { activeGroupName = s }
        if let s = obj["barFormat"] as? String, ["pct", "price", "full", "icon"].contains(s) { barFormat = s }
        if let s = obj["barTemplate"] as? String { barTemplate = s }
        if let s = obj["barSeparator"] as? String, s.count <= 8 { barSeparator = s }
        if let v = obj["barFontSize"] as? Double, v == 0 || (8...20).contains(v) { barFontSize = v }
        if let v = obj["barSpacing"] as? Double, (0...20).contains(v) { barSpacing = v }
        if let s = obj["appearance"] as? String, ["auto", "light", "dark"].contains(s) { appearance = s }
        if let b = obj["monoMode"] as? Bool { monoMode = b }
        if let v = obj["bgOpacity"] as? Double { bgOpacity = min(max(v, 0), 1) }
        if let s = obj["updateFeedURL"] as? String, s.count <= 500 { updateFeedURL = s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let v = obj["interval"] as? Double, v >= 3 { interval = v }
        if let s = obj["quietIcon"] as? String, ["fish", "glimpse", "wave", "dot", "text"].contains(s) { quietIcon = s }
        if let s = obj["quietTitle"] as? String {
            let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
            // 旧版默认 🐟 Emoji 自动迁移为纯矢量摸鱼图标
            if trimmed == "🐟" {
                quietTitle = ""
                if obj["quietIcon"] == nil { quietIcon = "fish" }
            } else {
                quietTitle = trimmed
                if !trimmed.isEmpty && obj["quietIcon"] == nil { quietIcon = "text" }
            }
        }
        if let b = obj["upIsRed"] as? Bool { upIsRed = b }
        if let b = obj["startQuiet"] as? Bool { startQuiet = b }
        if let s = obj["bossHotkey"] as? String, ["⌥H", "⌥G", "none"].contains(s) { bossHotkey = s }
        if let s = obj["panelHotkey"] as? String, ["⌥S", "⌥D", "⌥Q", "none"].contains(s) { panelHotkey = s }
        if let v = obj["alertPct"] as? Double, v >= 0, v <= 50 { alertPct = v }
        if let s = obj["alertMode"] as? String, ["cross", "every", "once"].contains(s) { alertMode = s }
        if let v = obj["alertCooldown"] as? Double, v >= 30, v <= 86400 { alertCooldown = v }
        if let s = obj["dndStart"] as? String, DoNotDisturb.minutes(s) != nil || s.isEmpty { dndStart = s }
        if let s = obj["dndEnd"] as? String, DoNotDisturb.minutes(s) != nil || s.isEmpty { dndEnd = s }
        if let s = obj["dailySummary"] as? String, DoNotDisturb.minutes(s) != nil || s.isEmpty { dailySummary = s }
        if let b = obj["barShowName"] as? Bool { barShowName = b }
        if let s = obj["barProfitMode"] as? String, ["none", "today", "total", "both"].contains(s) { barProfitMode = s }
        if let v = obj["barRows"] as? Int, (1...2).contains(v) { barRows = v }
        if let s = obj["barIcon"] as? String, ["glimpse", "chart", "trend", "fish", "wave", "dot", "none"].contains(s) { barIcon = s }
        if let v = obj["barRotate"] as? Double, v >= 0, v <= 3600 { barRotate = v }
        if let b = obj["barColorful"] as? Bool { barColorful = b }
        if let s = obj["barMonoColor"] as? String, s.isEmpty || Self.isValidColorHex(s) { barMonoColor = s }
        if let dict = obj["holdings"] as? [String: Double] { holdings = dict.filter { $0.value > 0 } }
        if let dict = obj["costs"] as? [String: Double] { costs = dict.filter { $0.value > 0 } }
        if let dict = obj["alertPrices"] as? [String: Double] { alertPrices = dict.filter { $0.value > 0 } }
        if let dict = obj["alertPriceLows"] as? [String: Double] { alertPriceLows = dict.filter { $0.value > 0 } }
        if let v = obj["alertSpeedPct"] as? Double, v >= 0, v <= 30 { alertSpeedPct = v }
        if let v = obj["alertVolRatio"] as? Double, v >= 0, v <= 50 { alertVolRatio = v }
        if let b = obj["alertSessionBell"] as? Bool { alertSessionBell = b }
        if let b = obj["showSparkline"] as? Bool { showSparkline = b }
        if let dict = obj["notes"] as? [String: String] {
            var cleaned: [String: String] = [:]
            for (k, v) in dict {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { cleaned[k] = t }
            }
            notes = cleaned
        }
        if let arr = obj["pinnedStocks"] as? [String] {
            pinnedStocks = arr
        } else if let s = obj["pinnedStock"] as? String, !s.isEmpty {
            pinnedStocks = [s]      // 旧配置（只能钉一只）迁移
        }
    }

    /// 配置字典（写配置文件与「导出配置」共用）
    func jsonObject() -> [String: Any] {
        var c = self
        c.normalizeGroups()
        return [
            "groups": c.groups.map { g -> [String: Any] in
                ["name": g.name,
                 "stocks": g.stocks.map { "\($0.code):\($0.alias)" },
                 "bar": g.bar]
            },
            "activeGroup": c.activeGroupName,
            "barFormat": barFormat,
            "barTemplate": barTemplate,
            "barSeparator": barSeparator,
            "barFontSize": barFontSize,
            "barSpacing": barSpacing,
            "appearance": appearance,
            "monoMode": monoMode,
            "bgOpacity": bgOpacity,
            "updateFeedURL": updateFeedURL,
            "interval": interval,
            "quietIcon": quietIcon,
            "quietTitle": quietTitle,
            "upIsRed": upIsRed,
            "startQuiet": startQuiet,
            "bossHotkey": bossHotkey,
            "panelHotkey": panelHotkey,
            "alertPct": alertPct,
            "alertMode": alertMode,
            "alertCooldown": alertCooldown,
            "dndStart": dndStart,
            "dndEnd": dndEnd,
            "dailySummary": dailySummary,
            "barShowName": barShowName,
            "barProfitMode": barProfitMode,
            "barRows": barRows,
            "barIcon": barIcon,
            "barRotate": barRotate,
            "barColorful": barColorful,
            "barMonoColor": barMonoColor,
            "holdings": holdings,
            "costs": costs,
            "alertPrices": alertPrices,
            "alertPriceLows": alertPriceLows,
            "alertSpeedPct": alertSpeedPct,
            "alertVolRatio": alertVolRatio,
            "alertSessionBell": alertSessionBell,
            "pinnedStocks": pinnedStocks,
            "showSparkline": showSparkline,
            "notes": notes,
        ]
    }

    func write() {
        Config.write(jsonObject(), to: Self.url)
    }

    /// 把配置字典写到指定文件（配置文件与「导出配置」共用）；返回是否真的写成功
    @discardableResult
    static func write(_ obj: [String: Any], to url: URL) -> Bool {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        guard let d = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            NSLog("gupiao: 配置序列化失败")
            return false
        }
        do {
            // 原子写：写一半崩溃/断电不会留下截断的配置（里面是自选、持仓、成本、提醒价）
            try d.write(to: url, options: [.atomic])
            return true
        } catch {
            NSLog("gupiao: 配置写入失败 %@", error.localizedDescription)
            return false
        }
    }
}

// MARK: - 开机自启（LaunchAgent，与 install.sh 保持一致）

enum LaunchAtLogin {
    static let label = "com.gupiao.menubar"
    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: plistURL.path)
    }

    @discardableResult
    static func setEnabled(_ enabled: Bool) -> Bool {
        let fm = FileManager.default
        if !enabled {
            runLaunchctl(["unload", plistURL.path])
            try? fm.removeItem(at: plistURL)
            return !isEnabled
        }
        guard let execPath = Bundle.main.executablePath, fm.isExecutableFile(atPath: execPath) else {
            NSLog("gupiao: 开机自启失败，找不到当前可执行文件")
            return false
        }
        let escaped = execPath
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Label</key><string>\(label)</string>
            <key>ProgramArguments</key>
            <array>
                <string>\(escaped)</string>
            </array>
            <key>RunAtLoad</key><true/>
            <key>StandardErrorPath</key><string>/tmp/gupiao.log</string>
        </dict>
        </plist>
        """
        do {
            try fm.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try plist.write(to: plistURL, atomically: true, encoding: .utf8)
            runLaunchctl(["unload", plistURL.path])
            runLaunchctl(["load", plistURL.path])
            return true
        } catch {
            NSLog("gupiao: 写入 LaunchAgent 失败 %@", error.localizedDescription)
            return false
        }
    }

    private static func runLaunchctl(_ args: [String]) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }
}
