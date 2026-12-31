import AppKit
import SwiftUI

// MARK: - 状态栏自定义模板

/// 状态栏模板：把 `barTemplate` 里的占位符展开成带颜色的字段。
/// 每个占位符是一段独立字段，多行/轮播时按字段分列对齐（数字列右对齐）。
enum BarTemplate {
    struct Style {
        let fontSize: CGFloat
        let colorful: Bool
        let up: NSColor
        let down: NSColor
        let flat: NSColor
        let monoColor: NSColor

        var label: NSColor { monoColor }

        func trend(_ pct: Double) -> NSColor {
            if !colorful { return label }
            if pct > 0 { return up }
            if pct < 0 { return down }
            return flat
        }
    }

    /// 标签式模板：勾选即可（常用的一组直接列在菜单里，其余在「更多指标」里）
    static let commonTags: [(token: String, label: String)] = [
        ("{name}", "名称"),
        ("{price}", "现价"),
        ("{chg}", "涨跌额"),
        ("{pct}", "涨跌幅"),
        ("{arrow}", "涨跌箭头"),
        ("{turnover}", "换手率"),
        ("{vol}", "成交量"),
        ("{amount}", "成交额"),
    ]

    /// 全部标签（顺序即模板里的固定顺序：先常用，再扩展指标）
    static let tags: [(token: String, label: String)] = [
        ("{name}", "名称"),
        ("{price}", "现价"),
        ("{chg}", "涨跌额"),
        ("{pct}", "涨跌幅"),
        ("{arrow}", "涨跌箭头"),
        ("{turnover}", "换手率"),
        ("{vol}", "成交量"),
        ("{amount}", "成交额"),
        ("{amp}", "振幅"),
        ("{pe}", "市盈率"),
        ("{cap}", "总市值"),
        ("{ratio}", "量比"),
        ("{open}", "今开"),
        ("{high}", "最高"),
        ("{low}", "最低"),
        ("{prev}", "昨收"),
        ("{code}", "代码"),
    ]

    static let help = "可用占位符：{name} 名称 · {code} 代码 · {price} 现价 · {chg} 涨跌额 · "
        + "{pct} 涨跌幅 · {arrow} 箭头 · {open} 今开 · {high}/{low} 最高最低 · {prev} 昨收 · "
        + "{vol} 成交量 · {amount} 成交额 · {turnover} 换手率 · {amp} 振幅 · {pe} 市盈率 · "
        + "{pb} 市净率 · {cap} 总市值 · {floatcap} 流通市值 · {ratio} 量比 · "
        + "{limitup}/{limitdown} 涨停跌停 · {avg} 均价（接口没给的显示「—」）"

    private static func attrs(_ size: CGFloat, _ color: NSColor) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
         .foregroundColor: color]
    }

    private static func text(_ value: String, _ size: CGFloat, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: value, attributes: attrs(size, color))
    }

    /// 模板里是否含至少一个占位符（没有就当作普通文本，不做模板渲染）
    static func hasPlaceholder(_ template: String) -> Bool {
        guard let open = template.firstIndex(of: "{"), let close = template[open...].firstIndex(of: "}") else {
            return false
        }
        return close > template.index(after: open)
    }

    static func placeholderValue(_ key: String, stock: Stock, quote: Quote?, style: Style,
                                 code: String) -> NSAttributedString? {
        switch key {
        case "name", "alias", "名称", "别名":
            return text(stock.alias, style.fontSize, style.label)
        case "code", "代码":
            return text(stock.code, style.fontSize, style.label)
        default:
            break
        }
        let basic = ["price", "chg", "pct", "arrow", "high", "low", "prev", "open",
                     "价格", "现价", "涨跌额", "涨跌幅", "箭头", "最高", "最低", "昨收", "今开"]
        // 扩展字段：成交量/成交额/换手率/振幅/市盈率/市净率/市值/量比/涨跌停/均价
        let ext = ["vol", "amount", "turnover", "amp", "pe", "pb", "cap", "floatcap",
                   "ratio", "limitup", "limitdown", "avg",
                   "成交量", "成交额", "换手率", "换手", "振幅", "市盈率", "市净率",
                   "市值", "总市值", "流通市值", "量比", "涨停", "跌停", "均价"]
        guard basic.contains(key) || ext.contains(key) else { return nil }
        guard let q = quote else {
            return text("…", style.fontSize, style.label)
        }
        // 缺失的字段统一渲染成「—」，一眼能分辨「没有这个数据」和「数据是 0」
        func optional(_ value: String?) -> NSAttributedString {
            guard let value else { return text("—", style.fontSize, style.label) }
            return text(value, style.fontSize, style.label)
        }
        switch key {
        case "price", "价格", "现价":
            return text(fmtByCode(q.price, code: code), style.fontSize, style.label)
        case "chg", "涨跌额":
            return text(chgTextOf(q), style.fontSize, style.trend(q.changePct))
        case "pct", "涨跌幅":
            return text(pctTextOf(q), style.fontSize, style.trend(q.changePct))
        case "arrow", "箭头":
            let arrow = q.changePct > 0 ? "▲" : (q.changePct < 0 ? "▼" : "—")
            return text(arrow, style.fontSize, style.trend(q.changePct))
        case "open", "今开":
            guard q.open > 0 else { return optional(nil) }
            return text(fmtByCode(q.open, code: code), style.fontSize, style.label)
        case "high", "最高":
            return text(fmtByCode(q.high, code: code), style.fontSize, style.label)
        case "low", "最低":
            return text(fmtByCode(q.low, code: code), style.fontSize, style.label)
        case "prev", "昨收":
            return text(fmtByCode(q.prevClose, code: code), style.fontSize, style.label)
        case "vol", "成交量":
            return optional(fmtVolumeOf(q))
        case "amount", "成交额":
            return optional(fmtAmountOf(q))
        case "turnover", "换手率", "换手":
            return optional(fmtOptPct(q.turnoverPct))
        case "amp", "振幅":
            return optional(fmtOptPct(q.amplitudePct))
        case "pe", "市盈率":
            return optional(fmtOptNum(q.pe))
        case "pb", "市净率":
            return optional(fmtOptNum(q.pb))
        case "cap", "市值", "总市值":
            return optional(fmtCapOf(q.marketCap))
        case "floatcap", "流通市值":
            return optional(fmtCapOf(q.floatCap))
        case "ratio", "量比":
            return optional(fmtOptNum(q.volumeRatio))
        case "limitup", "涨停":
            return optional(fmtOptNum(q.limitUp))
        case "limitdown", "跌停":
            return optional(fmtOptNum(q.limitDown))
        default:   // avg 均价
            return optional(fmtOptNum(q.avgPrice))
        }
    }

    /// 模板 × 股票 → 字段序列（每个占位符一段，占位符前后的字面文本并入相邻字段）
    static func fields(template: String, stock: Stock, quote: Quote?, style: Style) -> [NSAttributedString] {
        var columns: [NSAttributedString] = []
        var literal = ""
        var index = template.startIndex
        while index < template.endIndex {
            let ch = template[index]
            if ch == "{", let close = template[index...].firstIndex(of: "}") {
                let key = String(template[template.index(after: index)..<close]).lowercased()
                if let value = placeholderValue(key, stock: stock, quote: quote, style: style, code: stock.code) {
                    let field = NSMutableAttributedString()
                    if !literal.isEmpty {
                        field.append(text(literal, style.fontSize, style.label))
                        literal = ""
                    }
                    field.append(value)
                    columns.append(field)
                    index = template.index(after: close)
                    continue
                }
            }
            literal.append(ch)
            index = template.index(after: index)
        }
        if !literal.isEmpty {
            let tail = text(literal, style.fontSize, style.label)
            if let last = columns.last {
                let merged = NSMutableAttributedString(attributedString: last)
                merged.append(tail)
                columns[columns.count - 1] = merged
            } else {
                columns.append(tail)
            }
        }
        return columns
    }
}

// MARK: - 状态栏可视化设置页

/// 设置页顶部预览所需的完整渲染数据，与真实状态栏 `renderTitle()` 保持一致。
struct SettingsPreviewData {
    var icon: NSImage?
    var columns: [[NSAttributedString]] = []   // 外层 = 行，内层 = 列
    var separator: String?                     // 多行分列时的竖线分隔符
    var spacing: CGFloat = 2
    var fontSize: CGFloat = 12
    var isRotating: Bool = false
    var fallbackText: NSAttributedString?
    var accessibilityText: String = ""
    var pageIndex: Int = 0
    var pageCount: Int = 1
}

/// SwiftUI 页面状态：所有控件都通过 AppDelegate 的设置接口写配置，
/// 避免视图自己绕过轮播 Timer / 外观 / 状态栏缓存这些副作用。
fileprivate enum SettingsTemplateSegment: Hashable {
    case field(String)
    case text(String)
}

fileprivate final class SettingsPageModel: ObservableObject {
    @Published var cfg: Config
    @Published var separatorText: String
    @Published var templateText: String
    @Published var customTemplateText: String = ""
    @Published var quietTitleText: String
    @Published var launchAtLogin: Bool = LaunchAtLogin.isEnabled
    @Published var detailsHidden: Bool = false
    @Published var alertPctText: String
    @Published var dndStartText: String
    @Published var dndEndText: String
    @Published var dailySummaryText: String
    @Published var alertMessage: String?
    @Published var alertHistory: [AlertRecord] = AlertCenter.history
    @Published var alertHistoryExpanded = false
    @Published var templateMessage: String?
    @Published var templateMessageIsError = false
    @Published var previewData: SettingsPreviewData
    @Published var previewPage = 0
    /// nil = 跟随真实菜单栏深浅；true/false = 临时模拟深色/浅色菜单栏背景
    @Published var previewDarkOverride: Bool? = nil
    @Published var pane: SettingsPane = .display
    @Published var advancedTemplateExpanded = false
    /// 高级模板输入框最近一次的光标/选区（UTF-16）。插入按钮在这里落点，不抢焦点也不会丢位置。
    var templateCursor: NSRange?
    weak var appDelegate: AppDelegate?
    weak var controller: SettingsWindowController?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        let config = appDelegate.settingsConfig()
        self.cfg = config
        self.separatorText = config.barSeparator
        self.templateText = config.barTemplate
        self.quietTitleText = config.quietTitle
        self.detailsHidden = appDelegate.areDetailsHiddenByBoss()
        self.alertPctText = config.alertPct > 0 ? String(format: "%.1f", config.alertPct) : ""
        self.dndStartText = config.dndStart
        self.dndEndText = config.dndEnd
        self.dailySummaryText = config.dailySummary
        self.previewData = appDelegate.settingsPreviewData(page: 0)
    }

    func refresh() {
        guard let ad = appDelegate else { return }
        cfg = ad.settingsConfig()
        updatePreview()
    }
    func refreshPreview() {
        guard let ad = appDelegate else { return }
        cfg = ad.settingsConfig()
        updatePreview()
    }

    func refreshFields() {
        guard let ad = appDelegate else { return }
        cfg = ad.settingsConfig()
        templateText = cfg.barTemplate
        if templateText.isEmpty { templateCursor = nil }
        separatorText = cfg.barSeparator
        quietTitleText = cfg.quietTitle
        launchAtLogin = LaunchAtLogin.isEnabled
        detailsHidden = ad.areDetailsHiddenByBoss()
        alertPctText = cfg.alertPct > 0 ? String(format: "%.1f", cfg.alertPct) : ""
        dndStartText = cfg.dndStart
        dndEndText = cfg.dndEnd
        dailySummaryText = cfg.dailySummary
        alertMessage = nil
        updatePreview()
    }

    private func updatePreview() {
        guard let ad = appDelegate else { return }
        let data = ad.settingsPreviewData(page: previewPage, darkOverride: previewDarkOverride)
        previewPage = data.pageIndex
        previewData = data
    }

    func stepPreviewPage(_ delta: Int) {
        guard previewData.pageCount > 1 else { return }
        let count = previewData.pageCount
        previewPage = (previewPage + delta % count + count) % count
        updatePreview()
    }

    func togglePreviewBackground() {
        let currentDark = previewDarkOverride ?? (appDelegate?.settingsMenuBarIsDark() ?? false)
        previewDarkOverride = !currentDark
        updatePreview()
    }

    func setFormat(_ value: String) {
        templateMessage = nil
        templateMessageIsError = false
        templateCursor = nil
        previewPage = 0
        appDelegate?.settingsSetFormat(value)
        refreshFields()
    }

    func setTemplate(_ value: String) {
        guard let ad = appDelegate else { return }
        if let result = ad.settingsSetTemplate(value) {
            templateMessage = result.message
            templateMessageIsError = result.isError
            if result.isError {
                cfg = ad.settingsConfig()
                updatePreview()
            } else {
                templateCursor = nil
                refreshFields()
            }
        } else {
            templateMessage = nil
            templateMessageIsError = false
            refreshFields()
        }
    }

    func applyTemplateText() { setTemplate(templateText) }

    /// 在高级模板的当前光标 / 选区处插入文字；还没有光标时追加到末尾。
    func insertTemplateText(_ value: String) {
        let nsText = templateText as NSString
        let length = nsText.length
        var range = templateCursor ?? NSRange(location: length, length: 0)
        if range.location < 0 || range.location > length {
            range = NSRange(location: length, length: 0)
        }
        range.length = min(max(range.length, 0), length - range.location)
        let updated = nsText.replacingCharacters(in: range, with: value)
        templateText = updated
        templateCursor = NSRange(location: range.location + (value as NSString).length, length: 0)
        applyTemplateText()
    }

    /// 把模板拆成字段与文字段，字段排序时不会丢掉用户写进去的分隔符。
    func templateSegments() -> [SettingsTemplateSegment] {
        var segments: [SettingsTemplateSegment] = []
        var literal = ""
        var index = cfg.barTemplate.startIndex
        while index < cfg.barTemplate.endIndex {
            let ch = cfg.barTemplate[index]
            if ch == "{", let close = cfg.barTemplate[index...].firstIndex(of: "}") {
                let key = String(cfg.barTemplate[cfg.barTemplate.index(after: index)..<close]).lowercased()
                if SettingsWindowController.templateFields.contains(where: { $0.token == key }) {
                    if !literal.isEmpty { segments.append(.text(literal)); literal = "" }
                    segments.append(.field(key))
                    index = cfg.barTemplate.index(after: close)
                    continue
                }
            }
            literal.append(ch)
            index = cfg.barTemplate.index(after: index)
        }
        if !literal.isEmpty { segments.append(.text(literal)) }
        return segments
    }

    private func templateString(from segments: [SettingsTemplateSegment]) -> String {
        segments.map { segment in
            switch segment {
            case .field(let token): return "{\(token)}"
            case .text(let text): return text
            }
        }.joined()
    }

    /// 移除一个片段后清理相邻产生的多余空白（避免 `{name}  ({pct})` 或首尾空格）。
    private func cleanupSpacing(in segments: inout [SettingsTemplateSegment]) {
        func isPlainSpaces(_ seg: SettingsTemplateSegment) -> Bool {
            if case .text(let value) = seg, !value.isEmpty, value.allSatisfy({ $0 == " " }) { return true }
            return false
        }
        var merged: [SettingsTemplateSegment] = []
        for seg in segments {
            if let last = merged.last, isPlainSpaces(last), isPlainSpaces(seg) {
                merged[merged.count - 1] = .text(" ")
            } else {
                merged.append(seg)
            }
        }
        while let first = merged.first, isPlainSpaces(first) { merged.removeFirst() }
        while let last = merged.last, isPlainSpaces(last) { merged.removeLast() }
        segments = merged
    }

    func toggleField(_ token: String) {
        var segments = templateSegments()
        if segments.contains(where: { if case .field(token) = $0 { return true } else { return false } }) {
            segments.removeAll { if case .field(token) = $0 { return true } else { return false } }
            cleanupSpacing(in: &segments)
        } else {
            let prefix = segments.isEmpty ? "" : " "
            if !prefix.isEmpty { segments.append(.text(prefix)) }
            segments.append(.field(token))
        }
        setTemplate(templateString(from: segments))
    }

    func moveSegment(at index: Int, delta: Int) {
        var segments = templateSegments()
        guard segments.indices.contains(index), case .field = segments[index] else { return }
        var target = index + delta
        while segments.indices.contains(target) {
            if case .field = segments[target] { break }
            target += delta
        }
        guard segments.indices.contains(target) else { return }
        // 直接交换两个字段位置：周围的分隔符原样保留，上移与下移对称正确。
        segments.swapAt(index, target)
        setTemplate(templateString(from: segments))
    }

    func removeSegment(at index: Int) {
        var segments = templateSegments()
        guard segments.indices.contains(index) else { return }
        segments.remove(at: index)
        cleanupSpacing(in: &segments)
        setTemplate(templateString(from: segments))
    }

    func clearTemplate() {
        templateCursor = nil
        setTemplate("")
    }

    func templateTokens() -> [String] {
        templateSegments().compactMap { segment in
            if case .field(let token) = segment { return token }
            return nil
        }
    }

    func displayTemplate(_ text: String) -> String {
        text.replacingOccurrences(of: " ", with: "␣")
            .replacingOccurrences(of: "\t", with: "⇥")
            .replacingOccurrences(of: "\n", with: "⏎")
    }

    func setRows(_ value: Int) {
        appDelegate?.settingsSetRows(value)
        previewPage = 0
        refresh()
    }

    func setFontSize(_ value: Double) {
        appDelegate?.settingsSetFontSize(value)
        refresh()
    }

    func setSpacing(_ value: Double) {
        appDelegate?.settingsSetSpacing(value)
        refresh()
    }

    func setRotate(_ value: Double) {
        appDelegate?.settingsSetRotate(value)
        refresh()
    }

    func setSeparator(_ value: String) {
        appDelegate?.settingsSetSeparator(value)
        refresh()
        separatorText = cfg.barSeparator
    }

    func setCustomSeparator() {
        appDelegate?.settingsSetSeparator(separatorText)
        refresh()
    }

    func setIcon(_ value: String) {
        appDelegate?.settingsSetIcon(value)
        refresh()
    }

    func setColorful(_ value: Bool) {
        appDelegate?.settingsSetColorful(value)
        refresh()
    }

    func setUpIsRed(_ value: Bool) {
        appDelegate?.settingsSetUpIsRed(value)
        refresh()
    }

    func setShowSparkline(_ value: Bool) {
        appDelegate?.settingsSetShowSparkline(value)
        refresh()
    }

    func setBarProfitMode(_ value: String) {
        appDelegate?.settingsSetBarProfitMode(value)
        refresh()
    }

    func setQuietTitle(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleaned = trimmed == "🐟" ? "" : trimmed
        quietTitleText = cleaned
        appDelegate?.settingsSetQuietTitle(cleaned)
        refresh()
    }

    func setQuietIcon(_ value: String) {
        appDelegate?.settingsSetQuietIcon(value)
        refreshFields()
    }

    func setBgOpacity(_ value: Double, persist: Bool = true) {
        appDelegate?.settingsSetBgOpacity(value, persist: persist)
        cfg.bgOpacity = min(max(value, 0), 1)
        refresh()
    }

    func setBossHotkey(_ value: String) {
        appDelegate?.settingsSetBossHotkey(value)
        refresh()
    }

    func setPanelHotkey(_ value: String) {
        appDelegate?.settingsSetPanelHotkey(value)
        refresh()
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        let ok = LaunchAtLogin.setEnabled(enabled)
        launchAtLogin = LaunchAtLogin.isEnabled
        if !ok {
            NSLog("gupiao: 切换开机自启失败")
        }
    }

    // MARK: 软件更新

    func autoCheckUpdateIfNeeded() {
        guard UpdateManager.shared.phase == .idle else { return }
        UpdateManager.shared.check(feedURL: UpdateManager.effectiveFeedURL(override: cfg.updateFeedURL))
    }

    func checkForUpdates() {
        UpdateManager.shared.check(feedURL: UpdateManager.effectiveFeedURL(override: cfg.updateFeedURL))
    }

    func downloadUpdate() { UpdateManager.shared.downloadAndPrepare() }
    func installUpdate() { _ = UpdateManager.shared.installAndRelaunch() }
    func openRepository() { NSWorkspace.shared.open(UpdateManager.repositoryURL) }
    func openReleases() { NSWorkspace.shared.open(UpdateManager.releasesURL) }

    func toggleDetailWindowsHidden() {
        appDelegate?.toggleDetailWindowsHidden()
        detailsHidden = appDelegate?.areDetailsHiddenByBoss() ?? false
    }

    func setAlertPct(_ value: Double) {
        appDelegate?.settingsSetAlertPct(value)
        alertPctText = value > 0 ? String(format: "%.1f", value) : ""
        alertMessage = nil
        refresh()
    }

    func applyCustomAlertPct() {
        let trimmed = alertPctText.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty {
            setAlertPct(0)
            return
        }
        guard let v = Double(trimmed), v >= 0, v <= 50 else {
            alertMessage = "涨跌幅阈值需在 0–50 之间"
            return
        }
        setAlertPct(v)
    }

    func setAlertMode(_ value: String) {
        appDelegate?.settingsSetAlertMode(value)
        refresh()
    }

    func setAlertCooldown(_ value: Double) {
        appDelegate?.settingsSetAlertCooldown(value)
        refresh()
    }

    func setDndPreset(start: String, end: String) {
        appDelegate?.settingsSetDnd(start: start, end: end)
        dndStartText = start
        dndEndText = end
        alertMessage = nil
        refresh()
    }

    func applyCustomDnd() {
        let s = dndStartText.trimmingCharacters(in: .whitespaces)
        let e = dndEndText.trimmingCharacters(in: .whitespaces)
        if s.isEmpty && e.isEmpty {
            setDndPreset(start: "", end: "")
            return
        }
        guard DoNotDisturb.minutes(s) != nil, DoNotDisturb.minutes(e) != nil else {
            alertMessage = "免打扰时间格式应为 HH:mm（例如 22:00 与 08:00）"
            return
        }
        setDndPreset(start: s, end: e)
    }

    func setDailySummary(_ value: String) {
        appDelegate?.settingsSetDailySummary(value)
        dailySummaryText = value
        alertMessage = nil
        refresh()
    }

    func applyCustomDailySummary() {
        let t = dailySummaryText.trimmingCharacters(in: .whitespaces)
        guard t.isEmpty || DoNotDisturb.minutes(t) != nil else {
            alertMessage = "收盘汇总时间格式应为 HH:mm（例如 15:05）"
            return
        }
        setDailySummary(t)
    }

    func setAlertSpeedPct(_ value: Double) {
        appDelegate?.settingsSetAlertSpeedPct(value)
        refresh()
    }

    func setAlertVolRatio(_ value: Double) {
        appDelegate?.settingsSetAlertVolRatio(value)
        refresh()
    }

    func setAlertSessionBell(_ enabled: Bool) {
        appDelegate?.settingsSetAlertSessionBell(enabled)
        refresh()
    }

    func sendTestNotification() {
        let sent = AlertCenter.sendTestNotification()
        alertHistory = AlertCenter.history
        alertMessage = sent ? "已发送测试通知，请留意右上角通知横幅。" : "当前进程无法发送系统通知（请在 .app 中运行）。"
    }

    func refreshAlertHistory() {
        alertHistory = AlertCenter.history
    }

    func clearAlertHistory() {
        AlertCenter.clearHistory()
        alertHistory = []
    }

    func setMonoColor(_ color: Color) {
        appDelegate?.settingsSetMonoColor(Config.hex(from: NSColor(color)))
        refresh()
    }

    func resetMonoColor() {
        appDelegate?.settingsSetMonoColor(nil)
        refresh()
    }

    func setAppearance(_ value: String) {
        appDelegate?.settingsSetAppearance(value)
        refresh()
    }

    func setMonoMode(_ enabled: Bool) {
        appDelegate?.settingsSetMonoMode(enabled)
        refresh()
    }

}

fileprivate enum SettingsPane: String, CaseIterable, Identifiable {
    case display
    case style
    case system

    var id: String { rawValue }
}

private struct SettingsPageView: View {
    private static let alertTimeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()
    @ObservedObject var model: SettingsPageModel
    @ObservedObject private var appearanceState = AppAppearanceState.shared
    @ObservedObject private var updateManager = UpdateManager.shared

    var body: some View {
        VStack(spacing: 0) {
            topBar
            if model.pane != .system {
                previewBar
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    .padding(.bottom, 6)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch model.pane {
                    case .display: displayPane
                    case .style: stylePane
                    case .system: systemPane
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .id(model.pane)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .windowGlassSurface()
        .onAppear { model.autoCheckUpdateIfNeeded() }
    }

    // MARK: 顶部标题条（自绘：关闭 + 标题 + 玻璃分段切换，可拖动）

    private var topBar: some View {
        HStack(spacing: 10) {
            Button { model.controller?.closeSettings() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("关闭（ESC）")

            VStack(alignment: .leading, spacing: 1) {
                Text("余光 · 偏好设置")
                    .font(.system(size: 14, weight: .semibold))
                Text(appDelegateSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .layoutPriority(1)
            Spacer(minLength: 12)
            GlassSegmentPicker(
                titles: ["显示", "样式", "提醒与系统"],
                enabled: [true, true, true],
                selected: model.pane == .display ? 0 : (model.pane == .style ? 1 : 2),
                onSelect: {
                    switch $0 {
                    case 0: model.pane = .display
                    case 1: model.pane = .style
                    default: model.pane = .system
                    }
                }
            )
            .frame(width: 220)
        }
        .padding(.leading, 10)
        .padding(.trailing, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(NSColor.separatorColor).opacity(0.45))
                .frame(height: 1)
        }
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in
                    guard let win = model.controller?.window,
                          let ev = NSApp.currentEvent else { return }
                    win.performDrag(with: ev)
                }
        )
    }

    private var previewBar: some View {
        let dark = model.previewDarkOverride ?? (model.appDelegate?.settingsMenuBarIsDark() ?? false)
        let iconColor = dark ? Color.white.opacity(0.92) : Color.black.opacity(0.72)
        let data = model.previewData
        let isOverriding = model.previewDarkOverride != nil

        return HStack(spacing: 10) {
            // 左侧：预览元信息 + 背景/分页切换
            HStack(spacing: 6) {
                Text("实时预览")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(dark ? Color.white.opacity(0.68) : Color.black.opacity(0.50))
                Button {
                    model.togglePreviewBackground()
                } label: {
                    Image(systemName: dark ? "moon.fill" : "sun.max.fill")
                        .font(.system(size: 10))
                        .frame(width: 20, height: 20)
                        .background(dark ? Color.white.opacity(isOverriding ? 0.22 : 0.10)
                                         : Color.black.opacity(isOverriding ? 0.14 : 0.06))
                        .clipShape(Circle())
                }
                .buttonStyle(.plain)
                .foregroundStyle(dark ? Color.white.opacity(0.82) : Color.black.opacity(0.66))
                .help(dark ? "当前模拟深色菜单栏，点击切换浅色" : "当前模拟浅色菜单栏，点击切换深色")

                if data.pageCount > 1 {
                    HStack(spacing: 2) {
                        Button { model.stepPreviewPage(-1) } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 9, weight: .semibold))
                                .frame(width: 16, height: 18)
                        }
                        .buttonStyle(.plain)
                        Text("\(data.pageIndex + 1)/\(data.pageCount)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                        Button { model.stepPreviewPage(1) } label: {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                                .frame(width: 16, height: 18)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
                    .clipShape(Capsule())
                    .foregroundStyle(dark ? Color.white.opacity(0.76) : Color.black.opacity(0.60))
                    .help("切换预览分页（不影响状态栏当前轮播）")
                }
            }

            Spacer(minLength: 8)

            // 右侧：按内容收紧的状态栏胶囊（模拟 macOS 菜单栏项）
            HStack(spacing: max(3, data.spacing)) {
                if let icon = data.icon {
                    Image(nsImage: icon)
                        .renderingMode(.template)
                        .foregroundStyle(iconColor)
                }
                if let fallback = data.fallbackText {
                    Text(AttributedString(fallback))
                        .lineLimit(1)
                } else if !data.columns.isEmpty {
                    previewGrid(data, dark: dark)
                }
            }
            .padding(.horizontal, data.columns.isEmpty && data.fallbackText == nil ? 9 : 10)
            .padding(.vertical, data.columns.count > 1 ? 4 : 6)
            .background(dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 42)
        .background(
            LinearGradient(
                colors: dark
                    ? [Color(white: 0.14).opacity(0.92), Color(white: 0.10).opacity(0.92)]
                    : [Color.white.opacity(0.86), Color(white: 0.94).opacity(0.82)],
                startPoint: .top, endPoint: .bottom
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(dark ? Color.white.opacity(0.14) : Color(NSColor.separatorColor).opacity(0.55),
                        lineWidth: 1)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("状态栏预览：\(data.accessibilityText)")
    }

    /// 用与真实状态栏一致的分列对齐与间距渲染预览文字
    private func previewGrid(_ data: SettingsPreviewData, dark: Bool) -> some View {
        let colCount = data.columns.map(\.count).max() ?? 0
        let sepColor = Color(model.appDelegate?.settingsMonoColor(darkOverride: model.previewDarkOverride) ?? (dark ? .white : .black))
        let spacing = (data.columns.count > 1 || data.isRotating) ? data.spacing + 2 : 0
        return Grid(alignment: .trailing, horizontalSpacing: spacing, verticalSpacing: 1) {
            ForEach(0..<data.columns.count, id: \.self) { row in
                GridRow {
                    ForEach(0..<colCount, id: \.self) { col in
                        if col > 0, let sep = data.separator {
                            Text(data.columns[row].indices.contains(col) ? sep : "")
                                .font(.system(size: data.fontSize, weight: .regular).monospacedDigit())
                                .foregroundStyle(sepColor)
                                .fixedSize()
                        }
                        if data.columns[row].indices.contains(col) {
                            Text(AttributedString(data.columns[row][col]))
                                .lineLimit(1)
                                .fixedSize()
                        } else {
                            Text("")
                        }
                    }
                }
            }
        }
    }

    private var appDelegateSummary: String {
        let mode = cfg.barFormat == "icon" ? "仅图标"
            : (BarTemplate.hasPlaceholder(cfg.barTemplate) ? "自定义模板" : "基础格式")
        let rotation = cfg.barRotate > 0 ? "\(Int(cfg.barRotate)) 秒轮播" : "不轮播"
        let color = cfg.monoMode ? "黑白" : (cfg.barColorful ? (cfg.upIsRed ? "红涨绿跌" : "绿涨红跌") : "单色")
        let updateSuffix = UpdateManager.shared.phase == .available ? " · 有新版本" : ""
        return "\(mode) · \(cfg.barRows) 行 · \(rotation) · \(color)\(updateSuffix)"
    }

    // MARK: 第 1 页：显示

    private var displayPane: some View {
        let usingTemplate = !cfg.barTemplate.isEmpty
        let selectedCount = Set(model.templateTokens()).count
        let modes: [(value: String, title: String, desc: String)] = [
            ("pct", "涨跌幅", "仅涨跌百分比"),
            ("price", "现价", "仅当前价格"),
            ("full", "价格 + 涨跌", "现价、涨跌额与幅度"),
            ("icon", "仅图标", "隐藏全部数字"),
        ]
        return VStack(alignment: .leading, spacing: 12) {
            panel {
                sectionHeader("显示模式", trailing: usingTemplate ? AnyView(
                    HStack(spacing: 6) {
                        Text("自定义模板生效中")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(Capsule())
                        Button("切回基础") { model.clearTemplate() }
                            .controlSize(.mini)
                    }
                ) : nil)
                HStack(spacing: 8) {
                    ForEach(modes, id: \.value) { item in
                        let selected = !usingTemplate && cfg.barFormat == item.value
                        Button {
                            model.setFormat(item.value)
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .font(.system(size: 12, weight: selected ? .semibold : .medium))
                                Text(item.desc)
                                    .font(.system(size: 10))
                                    .foregroundStyle(selected ? Color.accentColor.opacity(0.85) : Color.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(selected ? Color.accentColor.opacity(0.14) : Color(NSColor.labelColor).opacity(0.04))
                            .foregroundStyle(selected ? Color.accentColor : Color.primary)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(selected ? Color.accentColor.opacity(0.55) : Color(NSColor.separatorColor).opacity(0.45),
                                            lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            panel {
                sectionHeader("字段与顺序", trailing: selectedCount > 0 ? AnyView(
                    HStack(spacing: 6) {
                        Text("已选 \(selectedCount) / \(SettingsWindowController.templateFields.count)")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Button("清空") { model.clearTemplate() }
                            .controlSize(.mini)
                    }
                ) : AnyView(
                    Text("0 / \(SettingsWindowController.templateFields.count)")
                        .font(.system(size: 11))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                ))
                fieldOrderRows

                Divider()

                fieldPicker

                Divider()

                DisclosureGroup(isExpanded: Binding(
                    get: { model.advancedTemplateExpanded },
                    set: { model.advancedTemplateExpanded = $0 }
                )) {
                    advancedTemplateEditor
                        .padding(.top, 8)
                } label: {
                    HStack(spacing: 6) {
                        Text("高级模板")
                            .font(.system(size: 12, weight: .medium))
                        Text("支持自定义分隔符与任意文字")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private var fieldOrderRows: some View {
        let segments = Array(model.templateSegments().enumerated())
        let numbers = fieldNumbers(in: segments)
        let totalFields = numbers.count
        let visibleSegments = segments.filter { item in
            switch item.element {
            case .field:
                return true
            case .text(let value):
                return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return Group {
            if visibleSegments.isEmpty {
                Text(cfg.barFormat == "icon"
                     ? "当前为仅图标模式；勾选下方字段即可自定义显示内容。"
                     : "当前使用基础格式；勾选下方字段即可自定义内容与顺序。")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 2)
            } else {
                VStack(spacing: 5) {
                    ForEach(visibleSegments, id: \.offset) { item in
                        switch item.element {
                        case .field(let token):
                            fieldOrderRow(segmentIndex: item.offset,
                                          token: token,
                                          order: numbers[item.offset] ?? 0,
                                          total: totalFields)
                        case .text(let value):
                            textOrderRow(segmentIndex: item.offset, value: value)
                        }
                    }
                }
            }
        }
    }

    private func fieldOrderRow(segmentIndex: Int, token: String, order: Int, total: Int) -> some View {
        HStack(spacing: 8) {
            Text("\(order)")
                .font(.system(size: 10, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
                .background(Color(NSColor.labelColor).opacity(0.06))
                .clipShape(Circle())
            Text(label(for: token))
                .font(.system(size: 12.5, weight: .medium))
            Text("{\(token)}")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
            Spacer(minLength: 8)
            orderButton("chevron.up", help: "上移", disabled: order <= 1) {
                model.moveSegment(at: segmentIndex, delta: -1)
            }
            orderButton("chevron.down", help: "下移", disabled: order >= total) {
                model.moveSegment(at: segmentIndex, delta: 1)
            }
            orderButton("xmark", help: "移除字段", disabled: false) {
                model.removeSegment(at: segmentIndex)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 30)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.labelColor).opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func textOrderRow(segmentIndex: Int, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "textformat")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Text("文字：\(model.displayTemplate(value))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            orderButton("xmark", help: "移除文字", disabled: false) {
                model.removeSegment(at: segmentIndex)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.labelColor).opacity(0.025))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }

    private func orderButton(_ symbol: String, help: String, disabled: Bool,
                             action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(Color(NSColor.labelColor).opacity(disabled ? 0 : 0.04))
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.28) : Color.secondary)
        .disabled(disabled)
        .help(help)
        .accessibilityLabel(help)
    }

    private var advancedTemplateEditor: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                TextField("例如：{name} {price} ({pct})",
                          text: $model.templateText,
                          selection: templateSelectionBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12, design: .monospaced))
                    .onSubmit { model.applyTemplateText() }
                Button("应用") { model.applyTemplateText() }
                    .controlSize(.small)
            }
            if let message = model.templateMessage {
                Label(message, systemImage: model.templateMessageIsError
                      ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(model.templateMessageIsError ? Color.orange : Color.secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Text("快捷插入")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    ForEach(SettingsWindowController.templateSeparators, id: \.label) { item in
                        Button(item.label) {
                            model.insertTemplateText(item.value)
                        }
                        .controlSize(.small)
                        .help("插入「\(model.displayTemplate(item.value))」到光标 / 选区处")
                    }
                }
                HStack(spacing: 6) {
                    Text("自定义片段")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    TextField("如： |  或 涨 ", text: $model.customTemplateText)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 12, design: .monospaced))
                        .frame(width: 140)
                        .onSubmit { insertCustomTemplateText() }
                    Button("插入") { insertCustomTemplateText() }
                        .controlSize(.small)
                        .disabled(model.customTemplateText.isEmpty)
                        .help("插入到光标 / 选区处")
                }
            }
        }
    }

    private var fieldPicker: some View {
        let activeTokens = Set(model.templateTokens())
        return LazyVGrid(columns: fieldColumns, alignment: .leading, spacing: 8) {
            ForEach(SettingsWindowController.templateFields, id: \.token) { field in
                Toggle(field.label, isOn: fieldBinding(field.token))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .font(.system(size: 12, weight: activeTokens.contains(field.token) ? .medium : .regular))
                    .help("{\(field.token)}")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldBinding(_ token: String) -> Binding<Bool> {
        Binding(
            get: { model.templateTokens().contains(token) },
            set: { newValue in
                let active = model.templateTokens().contains(token)
                if newValue != active { model.toggleField(token) }
            }
        )
    }

    private func fieldNumbers(in segments: [(offset: Int, element: SettingsTemplateSegment)]) -> [Int: Int] {
        var numbers: [Int: Int] = [:]
        var ordinal = 0
        for item in segments {
            if case .field = item.element {
                ordinal += 1
                numbers[item.offset] = ordinal
            }
        }
        return numbers
    }

    private func insertCustomTemplateText() {
        guard !model.customTemplateText.isEmpty else { return }
        model.insertTemplateText(model.customTemplateText)
        model.customTemplateText = ""
    }

    // MARK: 第 2 页：样式

    private var stylePane: some View {
        let autoPt = cfg.barRows > 1 ? "9.5pt" : "12pt"
        let isSingleRow = cfg.barRows == 1
        let isRotating = cfg.barRotate > 0
        let hasCustomMono = Config.color(fromHex: cfg.barMonoColor) != nil
        let barStockCount = cfg.bar.filter { key in cfg.stocks.contains { $0.code == key || $0.alias == key } }.count
        let separatorHint: String = {
            if !isSingleRow {
                return "2 行分列时，非空白符号画在字段列之间作竖线"
            }
            if isRotating {
                return "单行轮播仅显 1 只；关闭轮播或切 2 行生效"
            }
            return barStockCount >= 2
                ? "当前横向分隔状态栏中的 \(barStockCount) 只股票"
                : "勾选 2 只以上股票上状态栏可看到分隔效果"
        }()

        return VStack(alignment: .leading, spacing: 12) {
            panel {
                sectionHeader("排版与分隔")
                VStack(alignment: .leading, spacing: 10) {
                    settingRow("显示行数",
                               subtitle: isSingleRow ? "关闭轮播时多只股票横向并排" : "每页上下堆叠最多 2 只股票") {
                        Picker("显示行数", selection: rowsBinding) {
                            Text("1 行").tag(1)
                            Text("2 行").tag(2)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Divider()
                    settingRow("字号大小",
                               subtitle: cfg.barFontSize == 0 ? "自动模式当前为 \(autoPt)" : "手动固定字号",
                               help: "自动：1 行 12pt，2 行 9.5pt") {
                        Picker("字号大小", selection: fontBinding) {
                            Text("自动").tag(0.0)
                            Text("10").tag(10.0)
                            Text("11").tag(11.0)
                            Text("12").tag(12.0)
                            Text("13").tag(13.0)
                            Text("14").tag(14.0)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Divider()
                    settingRow("列间距") {
                        Picker("列间距", selection: spacingBinding) {
                            Text("紧凑").tag(0.0)
                            Text("标准").tag(2.0)
                            Text("宽松").tag(6.0)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Divider()
                    settingRow("轮播间隔") {
                        Picker("轮播间隔", selection: rotateBinding) {
                            Text("关闭").tag(0.0)
                            Text("5秒").tag(5.0)
                            Text("10秒").tag(10.0)
                            Text("15秒").tag(15.0)
                            Text("30秒").tag(30.0)
                            Text("60秒").tag(60.0)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                    }
                    Divider()
                    settingRow("股票分隔符",
                               subtitle: separatorHint,
                               alignment: .top,
                               help: "单行不轮播时分隔多只股票；2 行分列时非空白符号画成竖线") {
                        VStack(alignment: .trailing, spacing: 8) {
                            HStack(spacing: 6) {
                                ForEach(SettingsWindowController.separators, id: \.value) { item in
                                    pillOptionButton(
                                        selected: cfg.barSeparator == item.value,
                                        title: item.label
                                    ) {
                                        model.setSeparator(item.value)
                                    }
                                }
                            }
                            HStack(spacing: 8) {
                                if !isSeparatorPreset {
                                    Text("自定义生效中")
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(Color.accentColor)
                                }
                                Text("自定义")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                TextField("最多 8 字符", text: $model.separatorText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(size: 12, design: .monospaced))
                                    .frame(width: 110)
                                    .onSubmit { model.setCustomSeparator() }
                                Button("应用") { model.setCustomSeparator() }
                                    .controlSize(.small)
                                    .disabled(model.separatorText.count > 8)
                            }
                        }
                    }
                }
            }

            panel {
                sectionHeader("外观与配色")
                VStack(alignment: .leading, spacing: 10) {
                    settingRow("应用主题", subtitle: "菜单栏深浅由系统与壁纸决定") {
                        HStack(spacing: 6) {
                            pillOptionButton(selected: cfg.appearance == "auto",
                                             title: "跟随系统",
                                             systemImage: "circle.lefthalf.filled") {
                                model.setAppearance("auto")
                            }
                            pillOptionButton(selected: cfg.appearance == "light",
                                             title: "浅色",
                                             systemImage: "sun.max") {
                                model.setAppearance("light")
                            }
                            pillOptionButton(selected: cfg.appearance == "dark",
                                             title: "深色",
                                             systemImage: "moon") {
                                model.setAppearance("dark")
                            }
                        }
                    }
                    Divider()
                    settingRow("黑白模式",
                               subtitle: "所有页面、浮窗、图表、钉窗与菜单栏统一去色为黑白灰") {
                        Toggle("黑白模式", isOn: Binding(
                            get: { cfg.monoMode },
                            set: { model.setMonoMode($0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("黑白模式")
                    }
                    Divider()
                    settingRow("背景不透明度",
                               subtitle: "当前 \(Int(round(appearanceState.bgOpacity * 100)))%（同步所有玻璃浮窗、钉窗与下拉面板；文字保持清晰）",
                               alignment: .top) {
                        VStack(alignment: .trailing, spacing: 8) {
                            HStack(spacing: 8) {
                                Slider(value: bgOpacityBinding, in: 0...1) { editing in
                                    if !editing {
                                        model.setBgOpacity(appearanceState.bgOpacity, persist: true)
                                    }
                                }
                                .frame(width: 170)
                                .accessibilityLabel("背景不透明度")
                                Text("\(Int(round(appearanceState.bgOpacity * 100)))%")
                                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 38, alignment: .trailing)
                            }
                            HStack(spacing: 6) {
                                ForEach([(0.0, "极透"), (0.30, "通透"), (0.65, "磨砂"), (0.95, "实底")], id: \.0) { val, label in
                                    pillOptionButton(selected: abs(appearanceState.bgOpacity - val) < 0.03,
                                                     title: label) {
                                        model.setBgOpacity(val, persist: true)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("前置图标") {
                        HStack(spacing: 5) {
                            ForEach(SettingsWindowController.icons, id: \.value) { item in
                                iconOptionButton(value: item.value, label: item.label)
                            }
                        }
                    }
                    Divider()
                    settingRow("涨跌配色") {
                        HStack(spacing: 8) {
                            Picker("涨跌配色", selection: colorfulBinding) {
                                Text("彩色").tag(true)
                                Text("单色").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .disabled(cfg.monoMode)
                            .opacity(cfg.monoMode ? 0.45 : 1)

                            Picker("方向", selection: upIsRedBinding) {
                                Text("红涨绿跌").tag(true)
                                Text("绿涨红跌").tag(false)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .disabled(!cfg.barColorful || cfg.monoMode)
                            .opacity(cfg.barColorful && !cfg.monoMode ? 1 : 0.45)
                        }
                    }
                    Divider()
                    settingRow("迷你分时曲线",
                               subtitle: "在下拉行情列表的名称与现价之间显示当日迷你折线") {
                        Toggle("显示迷你分时曲线", isOn: Binding(
                            get: { cfg.showSparkline },
                            set: { model.setShowSparkline($0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("显示迷你分时曲线")
                    }
                    Divider()
                    settingRow("菜单栏盈余",
                               subtitle: "在顶部菜单栏显示当前持仓盈亏（需在管理窗口填写持仓/成本）") {
                        HStack(spacing: 6) {
                            ForEach([("none", "关闭"), ("today", "今日盈亏"), ("total", "总盈亏"), ("both", "今日 + 总")], id: \.0) { val, label in
                                pillOptionButton(selected: cfg.barProfitMode == val, title: label) {
                                    model.setBarProfitMode(val)
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("指标文字颜色",
                               subtitle: cfg.monoMode ? "黑白模式下自动适配" : (cfg.barColorful ? "彩色模式下仅影响非涨跌指标" : "单色模式下所有文字使用此颜色")) {
                        HStack(spacing: 8) {
                            Text(hasCustomMono ? "#\(cfg.barMonoColor)" : "自动适配")
                                .font(.system(size: 11, design: hasCustomMono ? .monospaced : .default))
                                .foregroundStyle(.secondary)
                            ColorPicker("指标文字颜色", selection: monoColorBinding, supportsOpacity: false)
                                .labelsHidden()
                                .fixedSize()
                                .accessibilityLabel("指标文字颜色")
                                .disabled(cfg.monoMode)
                                .opacity(cfg.monoMode ? 0.45 : 1)
                            Button("恢复自动") { model.resetMonoColor() }
                                .controlSize(.small)
                                .disabled(!hasCustomMono)
                        }
                    }
                }
            }
        }
    }

    // MARK: 第 3 页：提醒与系统

    private var systemPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            panel {
                sectionHeader("提醒与通知")
                VStack(alignment: .leading, spacing: 12) {
                    settingRow("涨跌幅提醒",
                               subtitle: "任意自选涨跌幅达到阈值时发送系统通知（0 或留空关闭）") {
                        HStack(spacing: 6) {
                            ForEach([(0.0, "关闭"), (3.0, "±3%"), (5.0, "±5%"), (8.0, "±8%")], id: \.0) { val, label in
                                pillOptionButton(selected: abs(cfg.alertPct - val) < 0.01, title: label) {
                                    model.setAlertPct(val)
                                }
                            }
                            TextField("自定义", text: $model.alertPctText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 60)
                                .onSubmit { model.applyCustomAlertPct() }
                            Button("应用") { model.applyCustomAlertPct() }
                                .controlSize(.small)
                        }
                    }
                    Divider()
                    settingRow("提醒方式") {
                        HStack(spacing: 6) {
                            ForEach([("cross", "穿越一次"), ("every", "持续重复"), ("once", "启动一次")], id: \.0) { val, label in
                                pillOptionButton(selected: cfg.alertMode == val, title: label) {
                                    model.setAlertMode(val)
                                }
                            }
                        }
                    }
                    if cfg.alertMode == "every" {
                        Divider()
                        settingRow("重复冷却间隔", subtitle: "持续超限模式下同一只股票的最小通知间隔") {
                            HStack(spacing: 6) {
                                ForEach([(60.0, "1分"), (300.0, "5分"), (900.0, "15分"), (1800.0, "30分")], id: \.0) { val, label in
                                    pillOptionButton(selected: abs(cfg.alertCooldown - val) < 1, title: label) {
                                        model.setAlertCooldown(val)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("免打扰时段",
                               subtitle: "本地时间（支持跨零点），时段内跳过所有提醒") {
                        HStack(spacing: 6) {
                            pillOptionButton(selected: cfg.dndStart.isEmpty, title: "关闭") {
                                model.setDndPreset(start: "", end: "")
                            }
                            pillOptionButton(selected: cfg.dndStart == "22:00" && cfg.dndEnd == "08:00",
                                             title: "22–08") {
                                model.setDndPreset(start: "22:00", end: "08:00")
                            }
                            TextField("开始", text: $model.dndStartText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 58)
                                .onSubmit { model.applyCustomDnd() }
                            Text("–")
                                .foregroundStyle(.secondary)
                            TextField("结束", text: $model.dndEndText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 58)
                                .onSubmit { model.applyCustomDnd() }
                            Button("应用") { model.applyCustomDnd() }
                                .controlSize(.small)
                        }
                    }
                    Divider()
                    settingRow("收盘汇总通知",
                               subtitle: "交易日北京时间推送今日持仓盈亏与领涨/领跌（留空关闭）") {
                        HStack(spacing: 6) {
                            ForEach([("", "关闭"), ("15:05", "15:05"), ("15:30", "15:30"), ("16:00", "16:00")], id: \.0) { val, label in
                                pillOptionButton(selected: cfg.dailySummary == val, title: label) {
                                    model.setDailySummary(val)
                                }
                            }
                            TextField("HH:mm", text: $model.dailySummaryText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 60)
                                .onSubmit { model.applyCustomDailySummary() }
                            Button("应用") { model.applyCustomDailySummary() }
                                .controlSize(.small)
                        }
                    }
                    Divider()
                    settingRow("急拉急跌异动",
                               subtitle: "交易时段 5 分钟内涨跌幅达到阈值时提醒") {
                        HStack(spacing: 6) {
                            ForEach([(0.0, "关闭"), (1.5, "1.5%"), (2.0, "2%"), (3.0, "3%"), (5.0, "5%")], id: \.0) { val, label in
                                pillOptionButton(selected: abs(cfg.alertSpeedPct - val) < 0.01, title: label) {
                                    model.setAlertSpeedPct(val)
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("放量异动提醒",
                               subtitle: "交易时段量比达到阈值时当日提醒一次") {
                        HStack(spacing: 6) {
                            ForEach([(0.0, "关闭"), (2.0, "≥2"), (3.0, "≥3"), (5.0, "≥5")], id: \.0) { val, label in
                                pillOptionButton(selected: abs(cfg.alertVolRatio - val) < 0.01, title: label) {
                                    model.setAlertVolRatio(val)
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("开盘 / 午休 / 收盘提示",
                               subtitle: "交易日 09:30 / 11:30 / 15:00 发送轻量通知（自动跳过法定节假日）") {
                        Toggle("关键时点提示", isOn: Binding(
                            get: { cfg.alertSessionBell },
                            set: { model.setAlertSessionBell($0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("开盘 / 午休 / 收盘提示")
                    }
                    Divider()
                    settingRow("测试通知与记录",
                               subtitle: "发送测试横幅（跳过免打扰）确认通知权限，并保留最近 20 条提醒") {
                        HStack(spacing: 6) {
                            Button("发送测试通知") { model.sendTestNotification() }
                                .controlSize(.small)
                            Button("刷新记录") { model.refreshAlertHistory() }
                                .controlSize(.small)
                            if !model.alertHistory.isEmpty {
                                Button("清空") { model.clearAlertHistory() }
                                    .controlSize(.small)
                            }
                        }
                    }
                    if !model.alertHistory.isEmpty {
                        DisclosureGroup(isExpanded: $model.alertHistoryExpanded) {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(model.alertHistory) { rec in
                                    HStack(alignment: .top, spacing: 8) {
                                        Text(Self.alertTimeFormatter.string(from: rec.at))
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .frame(width: 78, alignment: .leading)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(rec.title)
                                                .font(.system(size: 11, weight: .medium))
                                                .lineLimit(1)
                                            Text(rec.body)
                                                .font(.system(size: 10.5))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .padding(.top, 4)
                        } label: {
                            Text("最近提醒记录（\(model.alertHistory.count)）")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let msg = model.alertMessage {
                        Label(msg, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                    }
                }
            }

            panel {
                sectionHeader("摸鱼模式与系统")
                VStack(alignment: .leading, spacing: 12) {
                    settingRow("摸鱼模式图标",
                               subtitle: "按下老板键后状态栏显示的纯矢量图标（无 Emoji），或切换自定义文字",
                               alignment: .top) {
                        VStack(alignment: .trailing, spacing: 8) {
                            HStack(spacing: 5) {
                                ForEach(SettingsWindowController.quietIcons, id: \.value) { item in
                                    quietIconOptionButton(value: item.value, label: item.label)
                                }
                            }
                            if cfg.quietIcon == "text" {
                                HStack(spacing: 6) {
                                    TextField("输入占位文字", text: $model.quietTitleText)
                                        .textFieldStyle(.roundedBorder)
                                        .frame(width: 96)
                                        .onSubmit { model.setQuietTitle(model.quietTitleText) }
                                    Button("应用") { model.setQuietTitle(model.quietTitleText) }
                                        .controlSize(.small)
                                    ForEach(["•", "●", "—", "12:00"], id: \.self) { preset in
                                        Button(preset) { model.setQuietTitle(preset) }
                                            .controlSize(.small)
                                    }
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("全局老板键",
                               subtitle: "任意应用前台一键隐藏/恢复状态栏数字与浮窗（即时生效）") {
                        HStack(spacing: 6) {
                            ForEach([("⌥H", "⌥H"), ("⌥G", "⌥G"), ("none", "关闭")], id: \.0) { val, label in
                                pillOptionButton(selected: cfg.bossHotkey == val, title: label) {
                                    model.setBossHotkey(val)
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("全局唤出面板",
                               subtitle: "任意应用前台一键弹出/收起下拉行情面板") {
                        HStack(spacing: 6) {
                            ForEach([("none", "关闭"), ("⌥S", "⌥S"), ("⌥D", "⌥D"), ("⌥Q", "⌥Q")], id: \.0) { val, label in
                                pillOptionButton(selected: cfg.panelHotkey == val, title: label) {
                                    model.setPanelHotkey(val)
                                }
                            }
                        }
                    }
                    Divider()
                    settingRow("详情浮窗显隐",
                               subtitle: "单独隐藏或恢复当前已打开的个股/板块详情页") {
                        Button(model.detailsHidden ? "恢复详情浮窗" : "隐藏全部详情窗") {
                            model.toggleDetailWindowsHidden()
                        }
                        .controlSize(.small)
                    }
                    Divider()
                    settingRow("开机自启",
                               subtitle: "登录 macOS 时自动在顶部菜单栏启动") {
                        Toggle("开机自启", isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { model.setLaunchAtLogin($0) }
                        ))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .accessibilityLabel("开机自启")
                    }
                }
            }

            panel {
                sectionHeader("软件更新")
                VStack(alignment: .leading, spacing: 12) {
                    settingRow("当前版本", subtitle: "自动检测 GitHub Releases 新版本；有对应增量包时只下载变化的文件块，无需填写更新地址") {
                        Text("v\(updateManager.currentVersion) · build \(updateManager.currentBuild)")
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    }
                    Divider()
                    settingRow("开源仓库",
                               subtitle: "woshijxh/yuguang · 可打开 GitHub 仓库查看源码、到 Releases 手动下载完整包",
                               alignment: .top) {
                        HStack(spacing: 6) {
                            Button("打开开源仓库") { model.openRepository() }
                                .controlSize(.small)
                                .help("在浏览器打开 https://github.com/woshijxh/yuguang")
                            Button("Releases 下载") { model.openReleases() }
                                .controlSize(.small)
                                .help("在浏览器打开发布页手动下载最新完整包")
                        }
                    }
                    Divider()
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(updateManager.statusMessage)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(updateManager.phase == .error ? Color.orange : Color.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("检查更新") { model.checkForUpdates() }
                                .controlSize(.small)
                                .disabled(updateManager.isBusy)
                        }
                        if updateManager.phase == .available, let release = updateManager.latestRelease {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text("新版本 \(release.version)（build \(release.build)）")
                                        .font(.system(size: 12, weight: .semibold))
                                    if updateManager.matchedDelta != nil {
                                        Text("增量更新")
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    }
                                }
                                if let notes = release.notes, !notes.isEmpty {
                                    Text(notes)
                                        .font(.system(size: 11))
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Button(updateManager.matchedDelta != nil ? "下载增量更新" : "下载完整更新包") {
                                    model.downloadUpdate()
                                }
                                .controlSize(.small)
                                .disabled(updateManager.isBusy)
                            }
                        }
                        if updateManager.phase == .ready, let release = updateManager.stagedRelease {
                            HStack(spacing: 8) {
                                Text("新版本 \(release.version) 已准备就绪，点击后应用退出并自动替换、重启")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 8)
                                Button("重启并更新") { model.installUpdate() }
                                    .controlSize(.small)
                            }
                        }
                        if updateManager.phase == .downloading {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func pillOptionButton(selected: Bool, title: String, systemImage: String? = nil,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 11))
                }
                Text(title)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .frame(height: 26)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(NSColor.labelColor).opacity(0.05))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.55) : Color(NSColor.separatorColor).opacity(0.45),
                            lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func iconOptionButton(value: String, label: String) -> some View {
        let selected = cfg.barIcon == value
        let previewImg = value == "none" ? nil : BarIcon.image(value, size: value == "dot" ? 6 : 13)
        return Button {
            model.setIcon(value)
        } label: {
            HStack(spacing: 5) {
                if let previewImg {
                    Image(nsImage: previewImg)
                        .renderingMode(.template)
                }
                Text(label)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(NSColor.labelColor).opacity(0.05))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.55) : Color(NSColor.separatorColor).opacity(0.45),
                            lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    private func quietIconOptionButton(value: String, label: String) -> some View {
        let selected = cfg.quietIcon == value
        let previewImg = value == "text" ? nil : BarIcon.image(value, size: value == "dot" ? 6 : 13)
        return Button {
            model.setQuietIcon(value)
        } label: {
            HStack(spacing: 4) {
                if let previewImg {
                    Image(nsImage: previewImg)
                        .renderingMode(.template)
                }
                Text(label)
                    .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .background(selected ? Color.accentColor.opacity(0.18) : Color(NSColor.labelColor).opacity(0.05))
            .foregroundStyle(selected ? Color.accentColor : Color.primary)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(selected ? Color.accentColor.opacity(0.55) : Color(NSColor.separatorColor).opacity(0.45),
                            lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: 通用组件

    private func sectionHeader(_ title: String, trailing: AnyView? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 8)
            if let trailing { trailing }
        }
    }

    private func panel<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        let opacity = min(max(appearanceState.bgOpacity, 0), 1)
        let smooth = AppAppearanceState.smoothTintAlpha(for: opacity)
        let cardAlpha = 0.03 + smooth * 0.72
        let strokeAlpha = 0.28 + smooth * 0.34
        return VStack(alignment: .leading, spacing: 12) {
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(NSColor.labelColor).opacity(cardAlpha * 0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color(NSColor.separatorColor).opacity(strokeAlpha), lineWidth: 1)
        )
    }

    private func settingRow<Content: View>(
        _ title: String,
        subtitle: String? = nil,
        alignment: VerticalAlignment = .center,
        help: String? = nil,
        @ViewBuilder control: () -> Content
    ) -> some View {
        HStack(alignment: alignment, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, alignment == .top ? 4 : 0)
            .help(help ?? title)
            Spacer(minLength: 12)
            control()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 绑定

    private var cfg: Config { model.cfg }

    private var templateSelectionBinding: Binding<TextSelection?> {
        Binding(
            get: {
                let text = model.templateText
                guard let cursor = model.templateCursor,
                      cursor.location >= 0, cursor.length >= 0 else { return nil }
                let nsText = text as NSString
                guard cursor.location <= nsText.length,
                      cursor.length <= nsText.length - cursor.location,
                      let range = Range(NSRange(location: cursor.location, length: cursor.length), in: text)
                else { return nil }
                return range.isEmpty
                    ? TextSelection(insertionPoint: range.lowerBound)
                    : TextSelection(range: range)
            },
            set: { selection in
                // 点插入按钮时输入框会先失焦；忽略 nil 才能记住最后的光标/选区。
                guard let selection else { return }
                let text = model.templateText
                switch selection.indices {
                case .selection(let range):
                    model.templateCursor = NSRange(range, in: text)
                case .multiSelection(let ranges):
                    if let first = ranges.ranges.first {
                        model.templateCursor = NSRange(first, in: text)
                    }
                @unknown default:
                    break
                }
            }
        )
    }
    private var fontBinding: Binding<Double> {
        Binding(get: { model.cfg.barFontSize }, set: { model.setFontSize($0) })
    }
    private var rowsBinding: Binding<Int> {
        Binding(get: { model.cfg.barRows }, set: { model.setRows($0) })
    }
    private var spacingBinding: Binding<Double> {
        Binding(get: { model.cfg.barSpacing }, set: { model.setSpacing($0) })
    }
    private var rotateBinding: Binding<Double> {
        Binding(get: { model.cfg.barRotate }, set: { model.setRotate($0) })
    }
    private var colorfulBinding: Binding<Bool> {
        Binding(get: { model.cfg.barColorful }, set: { model.setColorful($0) })
    }
    private var upIsRedBinding: Binding<Bool> {
        Binding(get: { model.cfg.upIsRed }, set: { model.setUpIsRed($0) })
    }
    private var monoColorBinding: Binding<Color> {
        Binding(get: {
            Color(model.appDelegate?.settingsMonoColor(darkOverride: model.previewDarkOverride) ?? .labelColor)
        }, set: { model.setMonoColor($0) })
    }
    private var bgOpacityBinding: Binding<Double> {
        Binding(
            get: { appearanceState.bgOpacity },
            set: { model.setBgOpacity($0, persist: false) }
        )
    }
    private var isSeparatorPreset: Bool {
        SettingsWindowController.separators.contains { $0.value == cfg.barSeparator }
    }

    private var fieldColumns: [GridItem] {
        Array(repeating: GridItem(.flexible(), spacing: 12, alignment: .leading), count: 5)
    }

    private func label(for token: String) -> String {
        SettingsWindowController.allFields.first { $0.token == token }?.label ?? token
    }
}

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    /// 22 个可渲染字段（顺序即「添加字段」5 列网格的逻辑分组顺序）
    static let templateFields: [(token: String, label: String)] = [
        ("name", "名称"), ("price", "现价"), ("chg", "涨跌额"), ("pct", "涨跌幅"),
        ("arrow", "涨跌箭头"), ("code", "代码"),
        ("open", "今开"), ("high", "最高"), ("low", "最低"), ("prev", "昨收"),
        ("avg", "均价"), ("limitup", "涨停价"), ("limitdown", "跌停价"),
        ("vol", "成交量"), ("amount", "成交额"), ("turnover", "换手率"),
        ("ratio", "量比"), ("amp", "振幅"),
        ("pe", "市盈率"), ("pb", "市净率"), ("cap", "总市值"), ("floatcap", "流通市值"),
    ]

    static let allFields: [(token: String, label: String)] = templateFields

    static let templateSeparators: [(value: String, label: String)] = [
        (" ", "空格"), ("  ", "两空格"), (" · ", "圆点"), (" | ", "竖线"),
        (" / ", "斜杠"), ("(", "("), (")", ")"), ("：", "冒号"), ("，", "逗号"),
    ]

    static let separators: [(value: String, label: String)] = [
        ("  ", "两空格"), (" ", "空格"), (" | ", "竖线 |"), (" · ", "圆点 ·"),
        (" / ", "斜杠 /"), ("", "无"),
    ]

    static let icons: [(value: String, label: String)] = [
        ("none", "无"), ("glimpse", "余光"), ("chart", "K 线"), ("trend", "趋势"),
        ("fish", "摸鱼"), ("wave", "微澜"), ("dot", "圆点"),
    ]

    static let quietIcons: [(value: String, label: String)] = [
        ("fish", "摸鱼"), ("glimpse", "余光"), ("wave", "微澜"), ("dot", "圆点"), ("text", "文字"),
    ]

    private let model: SettingsPageModel
    private let hostingView: NSHostingView<SettingsPageView>
    private var keyMonitor: Any?

    init(appDelegate: AppDelegate) {
        model = SettingsPageModel(appDelegate: appDelegate)
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width = min(760, max(720, visible.width - 80))
        let height = min(640, max(560, visible.height - 100))
        // 与个股/板块详情一致的液态玻璃无边框浮窗（标题条改由 SwiftUI 自绘）
        let (win, content) = FloatingPanel.make(title: "余光 · 偏好设置", width: width, height: height,
                                                showsTitle: false, liquidGlass: true)
        win.styleMask.insert(.resizable)
        win.level = .normal          // 大型设置窗不强制置顶，避免切去别的应用时遮挡
        win.contentMinSize = NSSize(width: 720, height: 520)
        hostingView = NSHostingView(rootView: SettingsPageView(model: model))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        super.init(window: win)
        win.delegate = self
        model.controller = self
        content.addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: content.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        installKeyMonitor()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    /// 自绘关闭按钮用（无边框窗无原生红绿灯）；ESC 仍走 keyMonitor。
    func closeSettings() { window?.orderOut(nil) }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, event.keyCode == 53 else { return event }
            self.window?.orderOut(nil)      // ESC 关窗
            return nil
        }
    }

    override func showWindow(_ sender: Any?) {
        model.appDelegate?.settingsNormalizeNameField()
        model.refreshFields()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func reloadFromConfig() {
        model.refreshFields()
    }
    func refreshPreview() {
        model.refreshPreview()
    }
}
