import Foundation
import UserNotifications

// MARK: - 免打扰与收盘汇总时间

/// A 股法定节假日/休市日历（轻量内置表，仅用于长假期间自动降频与跳过收盘汇总）
enum AShareCalendar {
    /// 2025–2027 主要法定休市日（北京时间 YYYY-MM-DD；周末本就休市，此处只列工作日休市）
    private static let holidays: [String: String] = [
        // 2025
        "2025-01-01": "元旦",
        "2025-01-28": "春节", "2025-01-29": "春节", "2025-01-30": "春节", "2025-01-31": "春节",
        "2025-02-03": "春节", "2025-02-04": "春节",
        "2025-04-04": "清明节",
        "2025-05-01": "劳动节", "2025-05-02": "劳动节", "2025-05-05": "劳动节",
        "2025-06-02": "端午节",
        "2025-10-01": "国庆节", "2025-10-02": "国庆节", "2025-10-03": "国庆节",
        "2025-10-06": "国庆/中秋", "2025-10-07": "国庆/中秋", "2025-10-08": "国庆/中秋",
        // 2026
        "2026-01-01": "元旦", "2026-01-02": "元旦",
        "2026-02-16": "春节", "2026-02-17": "春节", "2026-02-18": "春节", "2026-02-19": "春节",
        "2026-02-20": "春节", "2026-02-23": "春节",
        "2026-04-06": "清明节",
        "2026-05-01": "劳动节", "2026-05-04": "劳动节", "2026-05-05": "劳动节",
        "2026-06-19": "端午节",
        "2026-09-25": "中秋节",
        "2026-10-01": "国庆节", "2026-10-02": "国庆节", "2026-10-05": "国庆节",
        "2026-10-06": "国庆节", "2026-10-07": "国庆节",
        // 2027（元旦/常见长假占位，具体以交易所休市公告为准）
        "2027-01-01": "元旦",
        "2027-02-05": "春节", "2027-02-08": "春节", "2027-02-09": "春节", "2027-02-10": "春节",
        "2027-02-11": "春节", "2027-02-12": "春节",
        "2027-04-05": "清明节",
        "2027-05-03": "劳动节", "2027-05-04": "劳动节", "2027-05-05": "劳动节",
        "2027-06-09": "端午节",
        "2027-09-15": "中秋节",
        "2027-10-01": "国庆节", "2027-10-04": "国庆节", "2027-10-05": "国庆节",
        "2027-10-06": "国庆节", "2027-10-07": "国庆节",
    ]

    /// 是否为已知法定节假日（北京时间）
    static func holidayName(_ date: Date = Date()) -> String? {
        holidays[DoNotDisturb.beijingDayKey(date)]
    }

    static func isHoliday(_ date: Date = Date()) -> Bool {
        holidayName(date) != nil
    }

    /// 是否为交易日（非周末且非法定节假日）
    static func isTradingDay(_ date: Date = Date()) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        guard let wd = cal.dateComponents([.weekday], from: date).weekday, wd != 1, wd != 7 else {
            return false
        }
        return !isHoliday(date)
    }
}

/// 时间点解析与免打扰判断（免打扰用本地时间，收盘汇总用北京时间）
enum DoNotDisturb {
    /// Config 是值类型、通知层又拿不到实例，这里做一份镜像，由 AppDelegate 在配置变化时刷新
    private static var startText = ""
    private static var endText = ""

    static func update(from cfg: Config) {
        startText = cfg.dndStart
        endText = cfg.dndEnd
    }

    /// "22:00" → 1320（分钟）；格式不对返回 nil
    static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]),
              (0...23).contains(h), (0...59).contains(m) else { return nil }
        return h * 60 + m
    }

    /// 是否处于免打扰时段（支持跨零点，如 22:00–08:00）
    static func isActive(date: Date = Date()) -> Bool {
        guard let start = minutes(startText), let end = minutes(endText), start != end else { return false }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let c = cal.dateComponents([.hour, .minute], from: date)
        let now = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return start < end ? (now >= start && now < end) : (now >= start || now < end)
    }

    /// 北京时间当天日期串（收盘汇总去重）
    static func beijingDayKey(_ date: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let c = cal.dateComponents([.year, .month, .day, .weekday], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }
}

// MARK: - 系统通知

struct AlertRecord: Codable, Identifiable {
    var id: String
    var title: String
    var body: String
    var at: Date
}

final class AlertCenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = AlertCenter()
    private static let historyKey = "alertHistory"
    private static let maxHistory = 20

    /// 最近触发的提醒记录（最多保留 20 条，供设置页查看）
    private(set) static var history: [AlertRecord] = loadHistory()

    private static func loadHistory() -> [AlertRecord] {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let decoded = try? JSONDecoder().decode([AlertRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func appendHistory(title: String, body: String, id: String) {
        var list = history
        list.insert(AlertRecord(id: id, title: title, body: body, at: Date()), at: 0)
        if list.count > maxHistory { list = Array(list.prefix(maxHistory)) }
        history = list
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    static func clearHistory() {
        history = []
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    /// 发送一条测试通知（跳过免打扰，用于确认系统通知权限是否正常）
    @discardableResult
    static func sendTestNotification() -> Bool {
        shared.requestAndSetDelegate()
        let id = "test-\(Int(Date().timeIntervalSince1970))"
        return post(title: "余光 · 测试通知", body: "如果你看到这条横幅，说明系统通知权限已正常工作。", id: id, bypassDND: true)
    }

    /// 通知中心要求进程在 .app 包里（bundleProxyForCurrentProcess 为 nil 时 current() 直接抛异常）。
    /// 裸二进制跑（比如调试时直接执行可执行文件）就静默跳过，别让提醒功能把应用带崩。
    static var available: Bool { Bundle.main.bundleIdentifier != nil }

    func requestAndSetDelegate() {
        guard Self.available else {
            NSLog("gupiao: 当前进程不在 app bundle 内，跳过通知授权")
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { granted, error in
            if let error { NSLog("gupiao: 通知授权失败 \(error.localizedDescription)") }
            if granted { NSLog("gupiao: 通知提醒已开启") }
        }
    }

    /// 所有提醒的统一出口：免打扰时段内直接丢弃，返回是否真的投递
    @discardableResult
    static func post(title: String, body: String, id: String, bypassDND: Bool = false) -> Bool {
        guard Self.available else {
            NSLog("gupiao: 进程不在 app bundle 内，跳过通知「%@」", title)
            return false
        }
        guard bypassDND || !DoNotDisturb.isActive() else {
            NSLog("gupiao: 免打扰时段，跳过通知「%@」", title)
            return false
        }
        if getenv("GUPIAO_DEBUG") != nil { NSLog("gupiao: 通知「%@」%@", title, body) }
        appendHistory(title: title, body: body, id: id)
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req) { err in
            if let err { NSLog("gupiao: 通知发送失败 \(err.localizedDescription)") }
        }
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
