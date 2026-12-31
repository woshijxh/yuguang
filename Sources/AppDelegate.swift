import AppKit
import Carbon.HIToolbox
import Darwin
import SwiftUI

// MARK: - 菜单栏应用

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let quotePopover = NSPopover()
    private var styleMenuOpen = false
    private var cfg = Config.load()
    private var quotes: [String: Quote] = [:]
    private var lastUpdate: Date?
    private var fetching = false
    private var failureStreak = 0            // 连续失败次数（指数退避重试用）
    private var lastFetchStart: Date?        // 请求防抖
    private var lastCacheWrite: Date?        // 行情缓存落盘节流
    private var nextRetryInterval: Double = 0
    private var quotesFromCache = false      // 当前显示的是磁盘缓存（还没刷新成功）
    private var missingCodes = Set<String>()              // 本次未返回的代码（补取用）
    private var missingStreak: [String: Int] = [:]        // 每个代码连续未返回次数
    private var pendingPanelReload = false   // 分组菜单关闭后需要重建下拉面板
    private var outsideClickMonitor: Any?    // 点击面板以外的位置 → 自动收起面板
    /// 行业板块数据缓存，主要服务全市场涨跌家数与已打开的板块详情
    private var boardLists: [BoardKind: [BoardQuote]] = [:]
    private var boardLoadedAt: [BoardKind: Date] = [:]
    private var sparklineCache: [String: (at: Date, prices: [Double], prevClose: Double)] = [:]
    private var sparklineInFlight = Set<String>()
    private var sparklineRebuildItem: DispatchWorkItem?
    private var boardDetailWC: BoardDetailWindowController?
    /// 下拉列表排序：none=原始顺序；点表头一列 → 降序 → 升序 → 回原始顺序
    private var sortKey = UserDefaults.standard.string(forKey: "menuSortKey") ?? "none"
    private var sortAsc = UserDefaults.standard.bool(forKey: "menuSortAsc")
    /// 各分组股票列表距顶部的滚动偏移（0 = 最顶部），关窗重开后仍保留上次位置
    private var savedListScrollFromTop: [String: CGFloat] = [:]
    private var listScrollObserver: NSObjectProtocol?
    private var timer: Timer?
    private var manageWC: ManageWindowController?
    private var settingsWC: SettingsWindowController?
    private var detailWC: DetailWindowController?
    private var hudWCs: [String: DesktopHUDController] = [:]   // 代码 -> 钉窗（可多只）
    private var hotKeyRef: EventHotKeyRef?
    private var panelHotKeyRef: EventHotKeyRef?
    private var hotKeyHandlerInstalled = false
    private var detailsHiddenByBoss = false
    private var detailWasVisibleBeforeHide = false
    private var boardDetailWasVisibleBeforeHide = false
    private let pnlHistory = PnLHistoryStore()
    private var pnlWC: PnLHistoryWindowController?
    private var alertedUp: [String: Bool] = [:]
    private var alertedDown: [String: Bool] = [:]
    /// 到价提醒当前所处的方向：true=阈值上方，false=阈值下方；没有穿越前不重复提醒
    private var activePriceSides: [String: Bool] = [:]
    private var lastPrices: [String: Double] = [:]   // 到价/涨跌幅提醒的穿越检测基准
    private var priceHistory5m: [String: [(at: Date, price: Double)]] = [:]   // 急拉急跌 5 分钟滚动窗口
    private var volRatioAlertedDay: [String: String] = [:]                    // 放量异动当日去重
    private var sessionBellSentKey = ""                                       // 开盘/午休/收盘提示去重
    private var lastAlertAt: [String: Date] = [:]    // every 模式的冷却基准（key: pct:code / price:code）
    private var alertedOnce = Set<String>()          // once 模式已提醒过的 key
    private var summaryTimer: Timer?                 // 收盘汇总检查（每分钟看一眼）
    private var rotateTimer: Timer?
    private var rotateIndex = 0
    private var commandHotkeyMonitor: Any?
    /// 监听配置目录（原子写会替换文件 inode，所以监听目录而不是文件本身）
    private var configWatchSource: DispatchSourceFileSystemObject?
    /// 兜底轮询：有些编辑器（vim 等）是原地覆盖文件内容，目录不会有事件
    private var configPollTimer: Timer?
    private var lastConfigFingerprint: Data?     // 上次读到的 config.json 原始字节
    private var configReloadDebounce: Timer?
    private var barColumnSpacing: CGFloat { CGFloat(cfg.barSpacing) }
    private var barCols: (stack: NSStackView, labels: [NSTextField], widths: [NSLayoutConstraint],
                          separators: [NSTextField], separatorWidths: [NSLayoutConstraint],
                          separatorSize: NSSize, icon: String, fontSize: CGFloat, iconExtra: CGFloat,
                          spacing: CGFloat, separator: String)?
    private var quiet = false {
        didSet {
            UserDefaults.standard.set(quiet, forKey: "quiet")
            renderTitle()
            for hud in hudWCs.values { hud.setHidden(quiet) }   // 老板模式连带隐藏全部钉窗
        }
    }

    private let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss"
        return f
    }()

    /// 行情磁盘缓存（重启后先显示上次价格，再等首次刷新）
    static var cacheURL: URL { Config.baseDir.appendingPathComponent("cache.json") }

    override init() {
        super.init()
        quiet = (UserDefaults.standard.object(forKey: "quiet") as? Bool) ?? cfg.startQuiet
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        quotePopover.behavior = .semitransient
        quotePopover.animates = false
        statusItem.button?.target = self
        statusItem.button?.action = #selector(toggleQuotePanel(_:))
        statusItem.button?.wantsLayer = true   // 轮播动画需要 layer
        installOutsideClickDismiss()
        installCommandHotkeys()
        NotificationCenter.default.addObserver(self, selector: #selector(appResignedActive),
                                               name: NSApplication.didResignActiveNotification, object: nil)
        DoNotDisturb.update(from: cfg)
        AppAppearanceState.shared.bgOpacity = cfg.bgOpacity
        AppAppearanceState.shared.monoMode = cfg.monoMode
        applyAppearance()      // 启动就按配置定下浅色/深色
        // 「跟随系统」时监听系统深浅色切换，实时重新下发外观
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(systemThemeChanged),
            name: NSNotification.Name("AppleInterfaceThemeChangedNotification"), object: nil)
        registerBossHotkey()
        ensureNotificationPermission()
        rebuildRotateTimer()
        loadQuoteCache()          // 先拿上次的价格顶上，首次刷新成功后自然覆盖
        renderTitle()
        refresh()
        restorePinnedIfNeeded()
        rebuildSummaryTimer()   // 放在缓存载入/首刷之后：启动瞬间没行情时不会发出空的汇总
        installConfigWatcher()  // 外部编辑器保存 config.json 后自动生效，不用再点「重新加载配置」
        // 在线更新：默认使用内置的 GitHub Releases 更新源，启动后静默检查一次
        let feed = UpdateManager.effectiveFeedURL(override: cfg.updateFeedURL)
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            UpdateManager.shared.check(feedURL: feed)
        }
        if getenv("GUPIAO_DEBUG") != nil {
            if let f = statusItem.button?.window?.frame {
                NSLog("gupiao: 状态栏窗口 frame \(f)")
            } else {
                NSLog("gupiao: 状态栏窗口尚未创建")
            }
        }
        NSLog("gupiao: 余光 (Glimpse) 运行中，配置文件 \(Config.url.path)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        DistributedNotificationCenter.default().removeObserver(self)
        configReloadDebounce?.invalidate()
        configPollTimer?.invalidate()
        configWatchSource?.cancel()   // cancelHandler 里 close(fd)
        configWatchSource = nil
    }

    // MARK: 配置文件外部修改热重载

    /// 两条路一起用，覆盖编辑器的各种保存方式：
    /// 1) 监听配置「目录」——VSCode / Config.write 这类原子替换会改目录项，立刻触发；
    /// 2) 2 秒轮询兜底——vim 等原地覆盖文件内容时目录没有事件，靠字节比对发现。
    /// cache.json 写入也会触发目录事件，所以最后还要做一层内容/语义比对。
    private func installConfigWatcher() {
        lastConfigFingerprint = try? Data(contentsOf: Config.url)
        if configWatchSource == nil {
            let dir = Config.baseDir
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let fd = open(dir.path, O_EVTONLY)
            if fd >= 0 {
                let source = DispatchSource.makeFileSystemObjectSource(
                    fileDescriptor: fd, eventMask: [.write, .rename, .delete],
                    queue: DispatchQueue.global(qos: .utility))
                source.setEventHandler { [weak self] in
                    // 编辑器保存往往连发好几个事件，0.5 秒防抖后再读一次文件
                    DispatchQueue.main.async { self?.scheduleConfigReload() }
                }
                source.setCancelHandler { close(fd) }
                configWatchSource = source
                source.resume()
            } else {
                NSLog("gupiao: 配置目录监听失败 \(dir.path)，改用轮询")
            }
        }
        configPollTimer?.invalidate()
        configPollTimer = makeCommonTimer(interval: 2, repeats: true) { [weak self] in
            self?.checkConfigChangedExternally()
        }
    }

    private func scheduleConfigReload() {
        configReloadDebounce?.invalidate()
        configReloadDebounce = makeCommonTimer(interval: 0.5, repeats: false) { [weak self] in
            self?.configReloadDebounce = nil
            self?.checkConfigChangedExternally()
        }
    }

    private func checkConfigChangedExternally() {
        // 读失败（原子替换的中间态 / 编辑器写了一半）就跳过，下一轮会再来
        guard let data = try? Data(contentsOf: Config.url), data != lastConfigFingerprint else { return }
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return   // 解析失败时不更新指纹，保证下次还会重试
        }
        lastConfigFingerprint = data
        var fresh = Config()
        fresh.apply(obj)
        fresh.normalizeGroups()
        // 应用自己写配置（设置页、菜单切换）同样会改文件字节；比对语义内容，避免自触发重载循环
        guard !sameConfig(fresh, cfg) else { return }
        NSLog("gupiao: 检测到配置文件被外部修改，自动重载 \(Config.url.path)")
        // 直接用刚解析成功的结果，避免再读一次盘时正好撞上编辑器写了一半
        reloadConfigFromDisk(fresh)
    }

    private func sameConfig(_ a: Config, _ b: Config) -> Bool {
        let d1 = try? JSONSerialization.data(withJSONObject: a.jsonObject(), options: [.sortedKeys])
        let d2 = try? JSONSerialization.data(withJSONObject: b.jsonObject(), options: [.sortedKeys])
        guard let d1, let d2 else { return false }
        return d1 == d2
    }

    // MARK: 状态栏标题

    private func renderTitle(animated: Bool = false) {
        guard let button = statusItem.button else {
            NSLog("gupiao: 无法创建状态栏控件（是否在图形会话中运行？）")
            return
        }
        func resetToText(_ text: NSAttributedString, tip: String) {
            removeBarLinesLabel()
            button.attributedTitle = text
            statusItem.length = NSStatusItem.variableLength
            button.toolTip = tip
        }

        // 老板/摸鱼模式：优先使用纯矢量 template 图标（无 Emoji），或用户自定义文字
        if quiet {
            removeBarLinesLabel()
            statusItem.length = NSStatusItem.variableLength
            if cfg.quietIcon != "text" && (cfg.quietTitle.isEmpty || cfg.quietTitle == "🐟") {
                button.attributedTitle = NSAttributedString()
                let iconName = cfg.quietIcon.isEmpty ? "fish" : cfg.quietIcon
                button.image = BarIcon.image(iconName, size: iconName == "dot" ? 6 : 15)
            } else {
                button.image = nil
                let title = cfg.quietTitle.isEmpty ? "—" : cfg.quietTitle
                button.attributedTitle = NSAttributedString(string: title,
                                                            attributes: [.font: NSFont.systemFont(ofSize: 13)])
            }
            button.toolTip = "余光 · 摸鱼模式（⌥H 恢复）"
            return
        }
        // 仅图标：矢量图标，无任何数字
        if cfg.barFormat == "icon" {
            removeBarLinesLabel()
            button.attributedTitle = NSAttributedString()
            statusItem.length = NSStatusItem.variableLength
            let iconName = cfg.barIcon == "none" ? "glimpse" : cfg.barIcon
            button.image = BarIcon.image(iconName, size: iconName == "dot" ? 6 : 15)
            button.toolTip = tooltipText()
            return
        }
        button.image = nil
        if cfg.stocks.isEmpty {
            removeBarLinesLabel()
            button.attributedTitle = NSAttributedString()
            statusItem.length = NSStatusItem.variableLength
            button.image = BarIcon.image("glimpse", size: 15)
            button.toolTip = "余光 · 自选股为空，点击搜索添加"
            return
        }

        let shown = cfg.bar.compactMap { key in cfg.stocks.first { $0.code == key || $0.alias == key } }
        let full = shown.isEmpty ? Array(cfg.stocks.prefix(cfg.barRows)) : shown
        // 轮播：勾选股票多于行数时按页轮换
        let pageCount = max(1, Int(ceil(Double(full.count) / Double(cfg.barRows))))
        let rotating = full.count > 2 && pageCount > 1 && cfg.barRotate > 0
        let pageIdx = rotating ? rotateIndex % pageCount : 0
        let pageStart = pageIdx * cfg.barRows
        // 1 行且关闭轮播时，将所有勾选的股票用分隔符横向并排显示；2 行或开启轮播时按页取 barRows 只。
        let list = (cfg.barRows == 1 && !rotating)
            ? full
            : Array(full[pageStart..<min(pageStart + cfg.barRows, full.count)])
        var pageInfo = ""
        if rotating {
            pageInfo = "（轮播 \(pageIdx + 1)/\(pageCount)，每 \(Int(cfg.barRotate)) 秒）"
        }

        let fontSize = barFontSize()
        let template = activeTemplate()
        let style = barStyle(fontSize: fontSize)
        let title = NSMutableAttributedString()
        for (i, s) in list.enumerated() {
            if i > 0 {
                title.append(cfg.barRows > 1
                    ? NSAttributedString(string: "\n")
                    : separatorText(fontSize))
            }
            title.append(lineAttributed(for: s, fontSize: fontSize, template: template, style: style))
        }
        let profitAttr = barProfitAttributed(fontSize: fontSize, style: style)
        if let profitAttr, cfg.barRows == 1, !rotating {
            title.append(separatorText(fontSize))
            title.append(profitAttr)
        }

        // 轮播时单行也走共享列宽：每页列位置与状态栏长度都不变，推入才是纯上下；
        // 不轮播的单行保持自适应宽度（长度随内容收紧）。
        if cfg.barRows > 1 || rotating {
            button.attributedTitle = NSAttributedString()
            button.image = nil          // 图标改由列内绘制，避免残留在按钮上与列重叠
            // 只有真正轮播时才按全部页共享列宽（翻页不横向抖动）；不轮播只按当前可见页算宽度，
            // 免得被永远不显示的隐藏页面（如更长的名称）撑宽。
            let allColumns = (rotating ? full : list).map {
                barColumnParts(for: $0, fontSize: fontSize, template: template, style: style)
            }
            let baseColumnCount = max(1, allColumns.map(\.count).max() ?? 1)
            let columnCount = baseColumnCount + (profitAttr != nil ? 1 : 0)
            // 单行轮播每页只有一只股票，字段之间不再插分隔列：分隔符只负责分隔同一行的
            // 两只股票。原来会在「名称 / 最高 / 今开」之间画两列「 / 」，既没有语义，
            // 又让状态栏凭空宽出约 30pt（这正是“菜单栏很宽”的主要来源之一）。
            let separator = cfg.barRows > 1 ? barSeparatorColumn() : nil
            let cols = ensureBarCols(button, fontSize: fontSize, count: columnCount, separator: separator)
            let rowStart = pageStart
            let rowEnd = min(pageStart + cfg.barRows, full.count)
            // 除最左列外，各列共用所有页里的最大宽度，翻页时数字列的位置和宽度保持稳定。
            var widths = Array(repeating: CGFloat(0), count: columnCount)
            for columns in allColumns {
                for index in columns.indices where index < columnCount {
                    // 2pt 是相邻列的最小呼吸空间；原来 +4 会在 3 列上白多占 6pt。
                    widths[index] = max(widths[index], ceil(columns[index].size().width) + 2)
                }
            }
            // 轮播时所有列（包括最左的名称列）都共享全部页的最大宽度：
            // 若按当前页收紧 widths[0]，每次翻页都会改变 statusItem.length，
            // 导致菜单栏按钮宽度跳变，进而带动挂载其上的浮窗（NSPopover）左右移动。
            for index in 0..<baseColumnCount {
                let value = NSMutableAttributedString()
                for row in rowStart..<rowEnd {
                    if row > rowStart { value.append(NSAttributedString(string: "\n")) }
                    // 模板可能让某些行字段更少（如缺行情时），用空串补齐，列不错位
                    value.append(allColumns[row].indices.contains(index)
                        ? allColumns[row][index]
                        : NSAttributedString(string: ""))
                }
                let paragraph = NSMutableParagraphStyle()
                // 名称也靠右：短名称的剩余列宽留在左侧，不扩大名称与行情之间的空白，
                // 且所有页列宽一致，翻页时数字列不会左右移动。
                paragraph.alignment = .right
                value.addAttribute(.paragraphStyle, value: paragraph,
                                   range: NSRange(location: 0, length: value.length))
                cols.labels[index].attributedStringValue = value
                cols.widths[index].constant = widths[index]
            }
            if let profitAttr {
                let pIndex = baseColumnCount
                let pWidth = ceil(profitAttr.size().width) + 2
                let value = NSMutableAttributedString(attributedString: profitAttr)
                if rowEnd - rowStart > 1 {
                    value.append(NSAttributedString(string: "\n"))
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .right
                value.addAttribute(.paragraphStyle, value: paragraph,
                                   range: NSRange(location: 0, length: value.length))
                cols.labels[pIndex].attributedStringValue = value
                cols.widths[pIndex].constant = pWidth
                widths.append(pWidth)
            }
            for (i, label) in cols.separators.enumerated() {
                let value = NSMutableAttributedString()
                for row in rowStart..<rowEnd {
                    if row > rowStart { value.append(NSAttributedString(string: "\n")) }
                    value.append(NSAttributedString(string: separator ?? "", attributes: lineAttrs(fontSize)))
                }
                let paragraph = NSMutableParagraphStyle()
                paragraph.alignment = .center
                value.addAttribute(.paragraphStyle, value: paragraph,
                                   range: NSRange(location: 0, length: value.length))
                label.attributedStringValue = value
                cols.separatorWidths[i].constant = cols.separatorSize.width
            }
            let viewCount = columnCount + cols.separators.count
            statusItem.length = widths.reduce(0, +) + cols.separatorSize.width * CGFloat(cols.separators.count)
                + CGFloat(viewCount - 1) * barColumnSpacing + 8 + cols.iconExtra
            if animated { animateBarTransition(cols.stack) }
        } else {
            removeBarLinesLabel()
            button.attributedTitle = title
            statusItem.length = NSStatusItem.variableLength
            // 前置矢量图标；barIcon 为 none 时也要清掉上一状态遗留的图标
            button.image = cfg.barIcon == "none" ? nil : barIconImage(named: cfg.barIcon,
                                                                      fontSize: fontSize)
            if animated { animateBarTransition(button) }
        }
        button.toolTip = tooltipText() + pageInfo
    }

    private func ensureBarCols(_ button: NSStatusBarButton, fontSize: CGFloat, count: Int,
                               separator: String?)
        -> (stack: NSStackView, labels: [NSTextField], widths: [NSLayoutConstraint],
            separators: [NSTextField], separatorWidths: [NSLayoutConstraint],
            separatorSize: NSSize, icon: String, fontSize: CGFloat, iconExtra: CGFloat,
            spacing: CGFloat, separator: String) {
        // 字体大小/间距/分隔符同样进缓存键：切换 1/2 行时字号会变（12pt ↔ 9.5pt），
        // 只比列数会沿用旧字号旧间距
        if let columns = barCols, columns.labels.count == count,
           columns.icon == cfg.barIcon, columns.fontSize == fontSize,
           columns.spacing == barColumnSpacing, columns.separator == (separator ?? "") {
            return columns
        }
        removeBarLinesLabel()
        let labels = (0..<count).map { _ -> NSTextField in
            let label = NSTextField(labelWithString: "")
            label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
            label.maximumNumberOfLines = 2
            label.translatesAutoresizingMaskIntoConstraints = false
            return label
        }
        // 分隔符列（如「|」）：多行时逐行画成一道竖线，缩进/对齐与列宽一起共享
        var separators: [NSTextField] = []
        var separatorSize = NSSize(width: 0, height: 0)
        if let separator, !separator.isEmpty {
            separatorSize = NSSize(width: ceil((separator + " " as NSString)
                .size(withAttributes: lineAttrs(fontSize)).width), height: 0)
            for _ in 0..<max(0, count - 1) {
                let label = NSTextField(labelWithString: separator)
                label.font = .monospacedDigitSystemFont(ofSize: fontSize, weight: .regular)
                label.maximumNumberOfLines = 2
                label.alignment = .center
                label.translatesAutoresizingMaskIntoConstraints = false
                separators.append(label)
            }
        }
        // 前置矢量图标也放进这一排：多行/轮播时状态栏用的是自绘列，图标不能只挂在按钮上（会和列重叠）
        var views: [NSView] = []
        var iconExtra: CGFloat = 0
        if cfg.barIcon != "none", let icon = barIconImage(named: cfg.barIcon, fontSize: fontSize) {
            let imageView = NSImageView()
            imageView.image = icon
            imageView.imageScaling = .scaleProportionallyDown
            imageView.translatesAutoresizingMaskIntoConstraints = false
            imageView.widthAnchor.constraint(equalToConstant: icon.size.width + 3).isActive = true
            views.append(imageView)
            iconExtra = icon.size.width + 3 + barColumnSpacing
        }
        for (index, label) in labels.enumerated() {
            if index > 0, separators.indices.contains(index - 1) { views.append(separators[index - 1]) }
            views.append(label)
        }
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = barColumnSpacing
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.wantsLayer = true
        button.addSubview(stack)
        let widths = labels.map { $0.widthAnchor.constraint(equalToConstant: 0) }
        let separatorWidths = separators.map { $0.widthAnchor.constraint(equalToConstant: separatorSize.width) }
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: button.centerYAnchor),
        ] + widths + separatorWidths)
        let columns = (stack: stack, labels: labels, widths: widths,
                       separators: separators, separatorWidths: separatorWidths,
                       separatorSize: separatorSize,
                       icon: cfg.barIcon, fontSize: fontSize, iconExtra: iconExtra,
                       spacing: barColumnSpacing, separator: separator ?? "")
        barCols = columns
        return columns
    }

    private func removeBarLinesLabel() {
        barCols?.stack.removeFromSuperview()
        barCols = nil
    }

    /// 轮播翻页时的转场动画（垂直滚动）
    private func animateBarTransition(_ view: NSView) {
        guard let layer = view.layer else { return }
        let t = CATransition()
        t.type = .push
        t.subtype = .fromBottom   // 新页从下方推入，纯上下滚动
        t.duration = 0.3
        t.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(t, forKey: "barRotate")
    }

    /// 单色模式：优先用用户自定义色；未设置时按状态栏实际深浅自动选黑 / 白。
    private func barTextColor() -> NSColor {
        settingsMonoColor()
    }

    /// 状态栏前置矢量图标。圆点本身只有 4pt，继续按 15pt 画布会平白多占约 10pt。
    private func barIconImage(named name: String, fontSize: CGFloat) -> NSImage? {
        BarIcon.image(name, size: name == "dot" ? 6 : max(11, fontSize + 2))
    }

    private func lineAttrs(_ size: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular),
         .foregroundColor: barTextColor()]
    }

    /// 状态栏字号：配置优先，0 = 自动（1 行 12pt / 2 行 9.5pt）
    private func barFontSize() -> CGFloat {
        cfg.barFontSize > 0 ? CGFloat(cfg.barFontSize) : (cfg.barRows > 1 ? 9.5 : 12)
    }

    /// 生效中的模板串（仅图标模式或模板不含占位符时为空，退回 barFormat）
    private func activeTemplate() -> String {
        guard cfg.barFormat != "icon", !cfg.barTemplate.isEmpty,
              BarTemplate.hasPlaceholder(cfg.barTemplate) else { return "" }
        return cfg.barTemplate
    }

    private func barStyle(fontSize: CGFloat) -> BarTemplate.Style {
        BarTemplate.Style(fontSize: fontSize,
                          colorful: cfg.monoMode ? false : cfg.barColorful,
                          up: upColorPublic(),
                          down: downColorPublic(),
                          flat: settingsMonoColor(),
                          monoColor: settingsMonoColor())
    }

    /// 多行模式下画成竖线列的分隔符；纯空白分隔符不画列（保持原来的紧凑间距）
    /// 多行/轮播（分列）模式下画成竖线列的分隔符。
    /// 注意：模板模式下也要生效——之前这里提前 return，导致「用了模板后分隔符没反应」
    private func barSeparatorColumn() -> String? {
        let separator = cfg.barSeparator
        let trimmed = separator.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : separator
    }

    /// 单行模式下两只股票之间的分隔符
    private func separatorText(_ fontSize: CGFloat) -> NSAttributedString {
        NSAttributedString(string: cfg.barSeparator, attributes: lineAttrs(fontSize))
    }

    /// 状态栏单行内容：模板优先，其次按 barFormat / barShowName 组合
    private func lineAttributed(for s: Stock, fontSize: CGFloat, template: String = "",
                               style: BarTemplate.Style? = nil) -> NSAttributedString {
        let style = style ?? barStyle(fontSize: fontSize)
        if !template.isEmpty {
            let fields = BarTemplate.fields(template: template, stock: s, quote: quotes[s.code], style: style)
            let ms = NSMutableAttributedString()
            for field in fields { ms.append(field) }
            return ms
        }
        let ms = NSMutableAttributedString()
        func seg(_ text: String, _ color: NSColor) {
            ms.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: color,
            ]))
        }
        guard let q = quotes[s.code] else {
            if cfg.barShowName { seg(s.alias, style.label) }
            seg(" …", NSColor.labelColor.withAlphaComponent(0.60))
            return ms
        }
        if cfg.barShowName { seg("\(s.alias) ", style.label) }
        switch cfg.barFormat {
        case "price":
            seg(fmtN(q.price, code: s.code), style.label)
        case "full":
            seg("\(fmtN(q.price, code: s.code)) ", style.label)
            let c = style.trend(q.changePct)
            seg("\(chgText(q)) ", c)
            seg(pctText(q), c)
        default:  // pct
            seg(pctText(q), style.trend(q.changePct))
        }
        return ms
    }

    /// 双行状态栏的独立字段；隐藏名称时不保留空列。模板模式下每个占位符一列。
    private func barColumnParts(for stock: Stock, fontSize: CGFloat, template: String = "",
                                style: BarTemplate.Style? = nil) -> [NSAttributedString] {
        let style = style ?? barStyle(fontSize: fontSize)
        if !template.isEmpty {
            return BarTemplate.fields(template: template, stock: stock,
                                      quote: quotes[stock.code], style: style)
        }
        func text(_ value: String, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: color,
            ])
        }
        var columns: [NSAttributedString] = []
        if cfg.barShowName { columns.append(text(stock.alias, style.label)) }
        guard let quote = quotes[stock.code] else {
            columns += Array(repeating: text("…", NSColor.labelColor.withAlphaComponent(0.60)),
                             count: cfg.barFormat == "full" ? 3 : 1)
            return columns
        }
        let color = style.trend(quote.changePct)
        switch cfg.barFormat {
        case "price":
            columns.append(text(fmtN(quote.price, code: stock.code), style.label))
        case "full":
            columns += [text(fmtN(quote.price, code: stock.code), style.label),
                        text(chgText(quote), color), text(pctText(quote), color)]
        default:
            columns.append(text(pctText(quote), color))
        }
        return columns
    }

    /// 涨跌额（带正负号）
    private func chgText(_ q: Quote) -> String { chgTextOf(q) }

    /// 计算当前持仓的今日盈亏 / 总盈亏（无有效持仓或无行情时返回 nil）
    private func currentProfitSummary() -> (today: Double, todayPct: Double, total: Double?, totalPct: Double?)? {
        let held = cfg.holdings.filter { $0.value > 0 }
        guard !held.isEmpty else { return nil }
        var today = 0.0, base = 0.0, invested = 0.0, posValue = 0.0, hasCost = false
        for (code, shares) in held {
            guard let q = quotes[code], q.prevClose > 0 else { continue }
            today += (q.price - q.prevClose) * shares
            base += q.prevClose * shares
            posValue += q.price * shares
            if let cost = cfg.costs[code], cost > 0 {
                invested += cost * shares
                hasCost = true
            }
        }
        guard base > 0 else { return nil }
        let total: Double? = (hasCost && invested > 0) ? (posValue - invested) : nil
        let totalPct: Double? = (hasCost && invested > 0) ? ((posValue - invested) / invested * 100) : nil
        return (today, today / base * 100, total, totalPct)
    }

    /// 状态栏持仓盈余展示文本（由 cfg.barProfitMode 控制）
    private func barProfitAttributed(fontSize: CGFloat, style: BarTemplate.Style) -> NSAttributedString? {
        guard cfg.barProfitMode != "none", let p = currentProfitSummary() else { return nil }
        let ms = NSMutableAttributedString()
        func seg(_ text: String, _ color: NSColor) {
            ms.append(NSAttributedString(string: text, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
                .foregroundColor: color,
            ]))
        }
        func fmtAmt(_ v: Double) -> String {
            abs(v) >= 1000 ? String(format: "%+.0f", v) : String(format: "%+.2f", v)
        }
        let showToday = cfg.barProfitMode == "today" || cfg.barProfitMode == "both"
        let showTotal = (cfg.barProfitMode == "total" || cfg.barProfitMode == "both") && p.total != nil
        if !showToday && !showTotal { return nil }
        if showToday {
            seg(cfg.barProfitMode == "both" ? "日" : "盈", style.label)
            seg(fmtAmt(p.today), style.trend(p.today))
        }
        if showTotal, let tot = p.total {
            if showToday { seg(" ", style.label) }
            seg(cfg.barProfitMode == "both" ? "总" : "盈", style.label)
            seg(fmtAmt(tot), style.trend(tot))
        }
        return ms
    }

    @objc private func toggleQuotePanel(_ sender: Any) {
        if quotePopover.isShown {
            closeMenu()
            return
        }
        guard let button = statusItem.button else { return }
        // NSPopover 的背景由 AppKit 按「应用是否活动」渲染：不激活应用时，面板第一帧是偏灰暗的
        // 非活动版本，点一下面板内部才变亮。这里先激活应用再展开，第一帧就是正常亮度；
        // 关掉面板时若没有其它窗口在屏幕上，再把前台还给上一个应用（见 closeMenu）。
        NSApp.activate(ignoringOtherApps: true)
        rebuildQuotePanel()
        quotePopover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        pinPanelAppearance()
        quotePopover.contentViewController?.view.window?.makeKey()
    }

    /// NSPopover 的背景是私有的 NSPopoverFrame（NSVisualEffectView 子类），
    /// 默认 state = .followsWindowActiveState：面板刚弹出时应用还没被激活，背景是偏灰暗的
    /// 「非活动」版本，点一下面板里面才变亮。这里在展开后把它（及内容里的材质层）钉成 .active，
    /// 让面板从第一帧起就是正常亮度，也不会因为点一下而跳色——不需要抢占焦点。
    private func pinPanelAppearance() {
        var view: NSView? = quotePopover.contentViewController?.view
        while let current = view {
            (current as? NSVisualEffectView)?.state = .active
            view = current.superview
        }
        func pinSubtree(_ root: NSView?) {
            guard let root else { return }
            (root as? NSVisualEffectView)?.state = .active
            root.subviews.forEach(pinSubtree)
        }
        pinSubtree(quotePopover.contentViewController?.view)
        applyPopoverOpacity()
    }

    /// 同步下拉面板的背景不透明度（只调底色层，行文字/图表保持 100% 锐利）
    private func applyPopoverOpacity() {
        guard let scroll = quotePopover.contentViewController?.view as? NSScrollView else { return }
        let opacity = min(max(cfg.bgOpacity, 0), 1)
        let isDark = configuredAppearance().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let solidBase: NSColor = isDark
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
        let isFullSolid = opacity >= 0.98
        let tintAlpha = CGFloat(isFullSolid ? 1.0 : AppAppearanceState.smoothTintAlpha(for: opacity))
        let blurWeight = CGFloat(AppAppearanceState.smoothBlurWeight(for: opacity))

        // macOS 26+ 下 NSPopoverFrame 内自带一个 NSGlassEffectView，默认 style 为 .regular。
        // 保持底层为 .clear，并通过独立覆盖层按 blurWeight 平滑淡入 .regular 模糊与 solidBase 底色，
        // 与 WindowGlassSurfaceModifier / HUDGlassBackground 完全一致（避免硬切材质或 tintColor 着色偏差）。
        var foundGlass = false
        if #available(macOS 26.0, *), let frameView = scroll.superview {
            func updateGlass(in view: NSView) {
                if let glass = view as? NSGlassEffectView, view.identifier?.rawValue != "popoverBlurGlass" {
                    foundGlass = true
                    glass.style = .clear
                    glass.tintColor = nil
                    glass.alphaValue = isFullSolid ? 0.0 : 1.0
                }
                for sub in view.subviews where sub !== scroll {
                    updateGlass(in: sub)
                }
            }
            updateGlass(in: frameView)

            if foundGlass {
                let blurID = NSUserInterfaceItemIdentifier("popoverBlurGlass")
                let tintID = NSUserInterfaceItemIdentifier("popoverTintOverlay")
                let blurView: NSGlassEffectView
                if let existing = frameView.subviews.first(where: { $0.identifier == blurID }) as? NSGlassEffectView {
                    blurView = existing
                } else {
                    let v = NSGlassEffectView(frame: scroll.frame)
                    v.identifier = blurID
                    v.style = .regular
                    v.cornerRadius = 14
                    v.autoresizingMask = [.width, .height]
                    frameView.addSubview(v, positioned: .below, relativeTo: scroll)
                    blurView = v
                }
                blurView.frame = scroll.frame
                blurView.isHidden = isFullSolid || blurWeight <= 0.005
                blurView.alphaValue = blurWeight

                let tintView: NSView
                if let existing = frameView.subviews.first(where: { $0.identifier == tintID }) {
                    tintView = existing
                } else {
                    let v = NSView(frame: scroll.frame)
                    v.identifier = tintID
                    v.wantsLayer = true
                    v.layer?.cornerRadius = 14
                    v.layer?.cornerCurve = .continuous
                    v.layer?.masksToBounds = true
                    v.autoresizingMask = [.width, .height]
                    frameView.addSubview(v, positioned: .below, relativeTo: scroll)
                    tintView = v
                }
                tintView.frame = scroll.frame
                tintView.isHidden = tintAlpha <= 0.005
                tintView.layer?.backgroundColor = solidBase.withAlphaComponent(tintAlpha).cgColor
            }
        }

        if !foundGlass && tintAlpha > 0.005 {
            scroll.drawsBackground = true
            scroll.backgroundColor = solidBase.withAlphaComponent(tintAlpha)
        } else {
            scroll.drawsBackground = false
            scroll.backgroundColor = .clear
        }
        scroll.needsDisplay = true
    }

    private func rebuildQuotePanel() {
        guard !styleMenuOpen else { return }
        defer { quotePopover.contentViewController?.view.appearance = configuredAppearance() }
        // 3 秒一刷会整棵重建视图树：先记住用户滚到哪了，建完恢复，别每次都弹回顶部
        var keepScrollY: CGFloat?
        if quotePopover.isShown,
           let oldScroll = quotePopover.contentViewController?.view as? NSScrollView {
            keepScrollY = oldScroll.contentView.documentVisibleRect.origin.y
            if let doc = oldScroll.documentView,
               let oldListScroll = doc.subviews.first(where: { $0.identifier?.rawValue == "quoteListScroll" }) as? NSScrollView {
                let maxOldY = max(0, (oldListScroll.documentView?.frame.height ?? 0) - oldListScroll.contentView.bounds.height)
                savedListScrollFromTop[cfg.activeGroup.name] = min(max(0, maxOldY - oldListScroll.contentView.documentVisibleRect.origin.y), maxOldY)
            }
        }
        if let obs = listScrollObserver {
            NotificationCenter.default.removeObserver(obs)
            listScrollObserver = nil
        }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menuNeedsUpdate(menu)
        var content: [(NSView, CGFloat)] = []
        var width: CGFloat = 344
        var pendingStockRows: [MenuQuoteRowView] = []
        func flushStockRows() {
            guard !pendingStockRows.isEmpty else { return }
            let rows = pendingStockRows
            pendingStockRows.removeAll()
            let rowH: CGFloat = 30
            let totalListH = rows.reduce(CGFloat(0)) { $0 + max($1.frame.height, rowH) }
            let maxVisibleRows = 15
            if rows.count > maxVisibleRows {
                let maxListH = rows.prefix(maxVisibleRows).reduce(CGFloat(0)) { $0 + max($1.frame.height, rowH) }
                let listDoc = NSView(frame: NSRect(x: 0, y: 0, width: width, height: totalListH))
                listDoc.autoresizingMask = [.width]
                var ly = totalListH
                for row in rows {
                    let h = max(row.frame.height, rowH)
                    ly -= h
                    row.frame = NSRect(x: 0, y: ly, width: width, height: h)
                    row.autoresizingMask = [.width]
                    row.needsLayout = true
                    listDoc.addSubview(row)
                }
                let listScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: maxListH))
                listScroll.identifier = NSUserInterfaceItemIdentifier("quoteListScroll")
                listScroll.drawsBackground = false
                listScroll.backgroundColor = .clear
                listScroll.borderType = .noBorder
                listScroll.automaticallyAdjustsContentInsets = false
                listScroll.contentInsets = NSEdgeInsetsZero
                listScroll.hasHorizontalScroller = false
                listScroll.hasVerticalScroller = true
                listScroll.scrollerStyle = .overlay
                listScroll.documentView = listDoc
                listDoc.setFrameSize(NSSize(width: width, height: totalListH))
                // AppKit 默认非翻转坐标系：y = maxScrollY 才是列表最顶部，y = 0 在最底部
                let maxScrollY = max(0, totalListH - maxListH)
                let groupKey = cfg.activeGroup.name
                let fromTop = min(max(0, savedListScrollFromTop[groupKey] ?? 0), maxScrollY)
                listDoc.scroll(NSPoint(x: 0, y: maxScrollY - fromTop))
                let clipView = listScroll.contentView
                clipView.postsBoundsChangedNotifications = true
                listScrollObserver = NotificationCenter.default.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: clipView,
                    queue: .main
                ) { [weak self, weak clipView] _ in
                    guard let self, let clipView else { return }
                    let maxY = max(0, totalListH - clipView.bounds.height)
                    self.savedListScrollFromTop[groupKey] = min(max(0, maxY - clipView.bounds.origin.y), maxY)
                }
                content.append((listScroll, maxListH))
            } else {
                for row in rows {
                    content.append((row, row.frame.height))
                }
            }
        }
        for item in menu.items {
            if let view = item.view {
                // 转移前解除菜单项关联，否则临时菜单释放时会将视图从面板移除。
                item.view = nil
                // 大盘条不参与决定面板宽度：它的卡片宽度随行情文本浮动（数字位数一变就 332↔363），
                // 跟着它走面板会忽宽忽窄。面板宽度固定，它的 layout() 会把卡片压回/拉伸到面板宽。
                if !(view is MenuMarketBarView) { width = max(width, view.frame.width) }
                if let row = view as? MenuQuoteRowView, row.onOpen != nil {
                    pendingStockRows.append(row)
                } else {
                    flushStockRows()
                    content.append((view, view.frame.height))
                }
            } else if item.isSeparatorItem {
                flushStockRows()
                let separator = NSBox()
                separator.boxType = .separator
                content.append((separator, 9))
            } else {
                flushStockRows()
                let label = NSTextField(labelWithString: item.title)
                label.font = .systemFont(ofSize: 11)
                label.textColor = .secondaryLabelColor
                label.maximumNumberOfLines = 1
                label.lineBreakMode = .byTruncatingTail
                label.cell?.wraps = false
                label.cell?.isScrollable = false
                // 提示文字不参与撑宽面板：过长的说明文字
                // 会把固定宽度面板顶开；超出基准宽度一律截尾。
                // 面板宽度只由自定义视图决定。
                content.append((label, 28))
            }
        }
        flushStockRows()
        let height = content.reduce(CGFloat(16)) { $0 + $1.1 }
        let document = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        // 弹出面板调整实际宽度时，内容和各行同步拉伸，避免仅右侧留下空白。
        document.autoresizingMask = [.width]
        var y = height - 8
        for (view, rowHeight) in content {
            y -= rowHeight
            if view is NSBox {
                view.frame = NSRect(x: 12, y: y + 4, width: width - 24, height: 1)
            } else if view is NSTextField {
                view.frame = NSRect(x: 12, y: y + 6, width: width - 24, height: 16)
            } else {
                view.frame = NSRect(x: 0, y: y, width: width, height: rowHeight)
                view.needsLayout = true
            }
            view.autoresizingMask = [.width]
            document.addSubview(view)
        }
        let availableHeight = (statusItem.button?.window?.screen?.visibleFrame.height ?? 800) - 60
        let panelHeight = min(height, availableHeight)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: width, height: panelHeight))
        scroll.drawsBackground = false
        scroll.backgroundColor = .clear
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsetsZero
        scroll.hasHorizontalScroller = false
        scroll.hasVerticalScroller = height > availableHeight
        scroll.scrollerStyle = .overlay
        scroll.documentView = document
        // NSClipView 挂上文档时，带竖直滚动条的 scroll 会把文档横向撑出一条滚动条的宽度
        // （+17pt），右侧内容跟着被顶出可视区。这里按面板宽度钉回去。
        document.setFrameSize(NSSize(width: width, height: height))
        let controller = NSViewController()
        controller.view = scroll
        quotePopover.contentViewController = controller
        // contentSize 用自己算的宽高：contentViewController 赋值时 popover 可能按旧尺寸
        // 把 scroll 夹过一遍，再读 scroll.frame 就拿到夹窄后的值，文档会比可视区宽
        quotePopover.contentSize = NSMakeSize(width, panelHeight)
        document.scroll(NSPoint(x: 0, y: keepScrollY ?? height))   // 恢复滚动位置（首次仍回顶部）
        applyPopoverOpacity()
        if quotePopover.isShown { pinPanelAppearance() }   // 刷新行情重算内容后保持固定外观
    }

    // MARK: 下拉菜单

    func menuNeedsUpdate(_ menu: NSMenu) {
        // 数据过期（如收盘期间低频刷新后打开菜单）则立即补一刷
        if !fetching, let t = lastUpdate, Date().timeIntervalSince(t) > max(cfg.interval, 60) { refresh(force: true) }
        menu.removeAllItems()

        // 最顶部：三大主板卡片（名称 / 现价 / 涨跌额+涨跌幅 / 成交额）
        syncSharedColors()
        let marketItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let marketBar = MenuMarketBarView(quotes: quotes, colorful: cfg.barColorful && !cfg.monoMode)
        marketBar.onSelect = { [weak self] code in
            guard let self else { return }
            self.closeMenu()
            let name = SectorCatalog.entries.first { $0.code == code }?.name ?? code
            self.openDetail(Stock(code: code, alias: name))
        }
        marketItem.view = marketBar
        menu.addItem(marketItem)

        // 大盘条下面一行：A 股总家数 + 涨跌家数
        ensureMarketBreadth()
        menu.addItem(marketBreadthItem())

        // 分组条：左边是自选分组，右边 ＋ / ⋯ 处理分组操作
        let groupItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let groupBar = MenuGroupBarView(groups: cfg.groups, active: cfg.activeGroup.name)
        groupBar.onSelect = { [weak self] name in self?.selectGroupFromPanel(name) }
        groupBar.onAdd = { [weak self] _ in self?.newGroup(NSMenuItem()) }
        groupBar.onMore = { [weak self] button in self?.showGroupMenu(button) }
        groupItem.view = groupBar
        menu.addItem(groupItem)

        var stateNote = ""
        if failureStreak > 0 {
            stateNote = " · 获取失败，\(Int(nextRetryInterval)) 秒后重试"
        } else if quotesFromCache {
            stateNote = " · 本地缓存，刷新中…"
        }
        if !missingCodes.isEmpty {
            stateNote += " · \(missingCodes.count) 只未更新"
        }
        // 长时间没成功刷新时把「数据是旧的」说清楚（缓存可能已经是几小时前的价）
        if let t = lastUpdate, Date().timeIntervalSince(t) > 1800 {
            let minutes = Int(Date().timeIntervalSince(t) / 60)
            stateNote += " · ⚠️ 行情已停更 \(minutes) 分钟"
        }
        // 市场状态已合并到上方「更新于」行，仅在有异常提示或尚未获取到行情时单独显示
        if !stateNote.isEmpty || lastUpdate == nil {
            let text = lastUpdate == nil ? "获取行情中…\(stateNote)" : String(stateNote.dropFirst(3))
            let header = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            header.isEnabled = false
            menu.addItem(header)
            menu.addItem(.separator())
        }

        let listedStocks = sortedForMenu(cfg.stocks)
        let menuRowPartsList = listedStocks.map { ($0, menuRowParts(for: $0)) }
        let sparklineWidth: CGFloat = cfg.showSparkline ? 44 : 0
        if cfg.showSparkline {
            refreshSparklinesIfNeeded(for: listedStocks)
        }
        let titles = sortableColumnTitles().map {
            NSAttributedString(string: $0, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ])
        }
        // 整张列表共用列宽，数字列按最长内容计算，名称列限制最大宽度。
        var columnWidths: [CGFloat] = cfg.showSparkline ? [64, 58, 52, 54] : [80, 68, 68, 68]
        let maxNameWidth: CGFloat = cfg.showSparkline ? 110 : 140
        for columns in [titles] + menuRowPartsList.map({ $0.1 }) {
            for index in columns.indices {
                let measured = ceil(columns[index].size().width) + 4
                columnWidths[index] = max(columnWidths[index], index == 0 ? min(measured, maxNameWidth) : measured)
            }
        }
        let columnHeader = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        columnHeader.isEnabled = false
        let headerView = MenuQuoteRowView(columns: titles, widths: columnWidths,
                                          tip: "点列名排序：名称 / 现价 / 涨跌额 / 涨跌幅（再点反向，第三下恢复原顺序）",
                                          isHeader: true,
                                          sparklineWidth: sparklineWidth)
        headerView.onColumnClick = { [weak self] index in self?.toggleMenuSort(column: index) }
        columnHeader.view = headerView
        menu.addItem(columnHeader)

        for (s, parts) in menuRowPartsList {
            let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
            let noteText = cfg.notes[s.code] ?? ""
            let noteLine = noteText.isEmpty ? "" : "\n备注：\(noteText)"
            let tip: String
            if let q = quotes[s.code] {
                let extra = extraStatsText(q)
                tip = "\(s.alias)  \(fmtN(q.price, code: s.code))  \(chgText(q)) \(pctText(q))\n最高 \(fmtN(q.high, code: s.code))  最低 \(fmtN(q.low, code: s.code))  昨收 \(fmtN(q.prevClose, code: s.code))"
                    + (extra.isEmpty ? "" : "\n\(extra)")
                    + noteLine
                    + "\n点击查看详情"
            } else {
                tip = "点击查看 \(s.alias) 详情" + noteLine
            }
            let sparkData: MiniSparklineData? = {
                guard cfg.showSparkline, !s.code.hasPrefix("jj"),
                      let entry = sparklineCache[s.code], entry.prices.count >= 2 else { return nil }
                let prev = quotes[s.code]?.prevClose ?? entry.prevClose
                let up = upColorPublic()
                let down = downColorPublic()
                let lastPrice = quotes[s.code]?.price ?? entry.prices.last ?? 0
                let color: NSColor = prev > 0 ? (lastPrice >= prev ? up : down) : .secondaryLabelColor
                return MiniSparklineData(prices: entry.prices, prevClose: prev, color: color)
            }()
            let row = MenuQuoteRowView(columns: parts, widths: columnWidths, tip: tip,
                                       sparklineWidth: sparklineWidth, sparkline: sparkData)
            row.onOpen = { [weak self] in
                self?.closeMenu()
                self?.openDetail(s)
            }
            row.editNoteTitle = noteText.isEmpty ? "添加备注…" : "编辑备注…"
            row.onEditNote = { [weak self] in self?.promptEditNote(for: s) }
            if cfg.pinnedStocks.contains(s.code) {
                row.onUnpin = { [weak self] in self?.unpin(s.code) }
            } else {
                row.onPin = { [weak self] in self?.togglePin(s) }
            }
            item.view = row
            menu.addItem(item)
        }

        // 本组涨跌统计条（放在股票列表下方）
        if !listedStocks.isEmpty {
            var upCount = 0, downCount = 0, flatCount = 0
            var pctSum = 0.0, pctCount = 0
            for s in listedStocks {
                if let q = quotes[s.code] {
                    if q.changePct > 0.005 { upCount += 1 }
                    else if q.changePct < -0.005 { downCount += 1 }
                    else { flatCount += 1 }
                    pctSum += q.changePct
                    pctCount += 1
                }
            }
            if pctCount > 0 {
                let statsItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                statsItem.isEnabled = false
                statsItem.view = MenuGroupStatsView(
                    up: upCount, down: downCount, flat: flatCount,
                    avgPct: pctSum / Double(pctCount),
                    upColor: upColorPublic(), downColor: downColorPublic(),
                    width: BoardRank.panelWidth)
                menu.addItem(statsItem)
            }
        }

        // 持仓今日盈亏 / 总盈亏汇总行
        let held = cfg.holdings.filter { $0.value > 0 }
        if !held.isEmpty {
            var total = 0.0, base = 0.0
            var invested = 0.0, posValue = 0.0, hasCost = false
            for (code, shares) in held {
                if let q = quotes[code] {
                    total += (q.price - q.prevClose) * shares
                    base += q.prevClose * shares
                    posValue += q.price * shares
                    if let cost = cfg.costs[code], cost > 0 {
                        invested += cost * shares
                        hasCost = true
                    }
                }
            }
            if base > 0 {
                let pct = total / base * 100
                let probe = Quote(price: total > 0 ? 2 : 0, prevClose: 1, changePct: pct, high: 0, low: 0)
                var summaries: [(title: String, amount: Double, pct: Double, color: NSColor)] = [
                    ("今日盈亏", total, pct, total == 0 ? .secondaryLabelColor : pctColor(probe)),
                ]
                // 总盈亏（需成本价）：Σ(现价-成本)×股数
                if hasCost, invested > 0 {
                    let posPL = posValue - invested
                    let posPct = posPL / invested * 100
                    let probe2 = Quote(price: posPL > 0 ? 2 : 0, prevClose: 1, changePct: posPct, high: 0, low: 0)
                    summaries.append(("总盈亏", posPL, posPct,
                                      posPL == 0 ? .secondaryLabelColor : pctColor(probe2)))
                }
                menu.addItem(.separator())
                let summaryItem = NSMenuItem(title: "", action: nil, keyEquivalent: "")
                summaryItem.isEnabled = false
                let summaryView = MenuProfitSummaryView(
                    summaries: summaries,
                    minimumWidth: columnWidths.reduce(0, +) + 60,
                    note: nil)
                summaryView.toolTip = "点击查看每日盈亏曲线"
                summaryView.onTap = { [weak self] in
                    self?.closeMenu()
                    self?.openPnLHistory()
                }
                summaryItem.view = summaryView
                menu.addItem(summaryItem)
            }
        }
        menu.addItem(.separator())

        // 底部工具栏（操作与状态栏样式入口放在同一排）
        let toolbarHolder = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        toolbarHolder.view = iconToolbarView()
        menu.addItem(toolbarHolder)
    }

    // MARK: A 股涨跌家数（首页大盘条下方那行）

    private var marketBreadth: (at: Date, total: Int, up: Int)?
    private var breadthFetching = false

    /// A 股总家数和涨跌家数：行业板块的「涨 X / 共 Y」求和（每只 A 股恰好属于一个申万一级行业）。
    /// 已有新鲜的行业榜单就直接复用，否则单独拉一页（行业只有 31 个，一个请求）。
    private func ensureMarketBreadth() {
        if let breadth = marketBreadth, Date().timeIntervalSince(breadth.at) < 15 { return }
        if let list = boardLists[.industry], let at = boardLoadedAt[.industry],
           Date().timeIntervalSince(at) < 90, !list.isEmpty {
            marketBreadth = (at, list.reduce(0) { $0 + $1.stockCount }, list.reduce(0) { $0 + $1.upCount })
            return
        }
        guard !breadthFetching else { return }
        breadthFetching = true
        BoardRank.fetch(kind: .industry, count: 50) { [weak self] boards, _ in
            guard let self else { return }
            self.breadthFetching = false
            guard !boards.isEmpty else { return }
            self.boardLists[.industry] = boards
            self.boardLoadedAt[.industry] = Date()
            self.marketBreadth = (Date(), boards.reduce(0) { $0 + $1.stockCount }, boards.reduce(0) { $0 + $1.upCount })
            if self.quotePopover.isShown { self.rebuildQuotePanel() }
        }
    }

    /// 首页大盘条下面那行：与「本组涨跌」样式一致，左侧涨跌家数，右侧市场状态与更新时间
    private func marketBreadthItem() -> NSMenuItem {
        let item = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        let status = Self.marketStatus()
        let statusText = lastUpdate.map { "\(status) · 更新于 \(timeFormatter.string(from: $0))" } ?? "\(status) · 更新中…"
        let up = marketBreadth?.up
        let down = marketBreadth.map { max(0, $0.total - $0.up) }
        item.view = MenuMarketBreadthView(
            up: up,
            down: down,
            statusText: statusText,
            upColor: upColorPublic(),
            downColor: downColorPublic(),
            width: BoardRank.panelWidth
        )
        return item
    }

    /// 打开板块详情浮窗
    private func openBoardDetail(_ board: BoardQuote) {
        if boardDetailWC == nil { boardDetailWC = BoardDetailWindowController(appDelegate: self, board: board) }
        boardDetailWC?.show(board: board)
    }

    /// 个股详情「所属板块」点进去：现拉一次该板块的行情，包装成 BoardQuote 打开板块详情。
    /// 板块代码（pt…）行情接口认，分时 / 成分股接口也都认，进来就是一块正常的板块详情。
    func openBoardByCode(_ code: String, name: String, kind: BoardKind) {
        if let cached = boardLists.values.lazy.compactMap({ list in list.first { $0.code == code } }).first {
            var b = cached
            b.kind = kind
            b.name = name
            openBoardDetail(b)
            return
        }
        // 直接从缓存排行里找不到（比如概念/二级行业还没拉过榜单）：先用行情占位展示，
        // 随后让已打开的详情页按板块分类去排行接口补全主力资金与成分股。
        Market.fetchQuotes([code]) { [weak self] parsed in
            guard let self else { return }
            let q = parsed[code]
            var b = boardFromIndex(entry: SectorCatalog.Entry(group: "", name: name, code: code), quote: q)
            if let q {
                b.price = q.price
                b.change = q.price - q.prevClose
                b.changePct = q.changePct
                if q.amount > 0 { b.turnover = q.amount / 1e4 }
            }
            b.kind = kind
            b.name = name
            self.openBoardDetail(b)
            self.boardDetailWC?.hydrateFromRanking(code: code, kind: kind, name: name)
        }
    }

    /// 行情刷新后把最新的板块指标推给已打开的板块详情窗
    private func refreshBoardDetail() {
        guard let wc = boardDetailWC, wc.window?.isVisible == true else { return }
        let code = wc.currentCode
        let fresh = boardLists.values.lazy.compactMap { list in list.first { $0.code == code } }.first
        wc.refresh(board: fresh)
    }

    func cacheBoardQuote(_ b: BoardQuote) {
        var list = boardLists[b.kind] ?? []
        if let idx = list.firstIndex(where: { $0.code == b.code }) {
            list[idx] = b
        } else {
            list.append(b)
        }
        boardLists[b.kind] = list
    }

    /// 板块在它那个分类榜里的排名（涨幅榜 / 主力榜），板块详情窗的指标网格用。
    /// 榜单还没拉过（比如直接从详情窗触发的刷新）就给「—」。
    func boardRankStrings(_ b: BoardQuote) -> (pct: String, main: String) {
        guard b.kind.isRanked, let list = boardLists[b.kind], !list.isEmpty,
              list.contains(where: { $0.code == b.code }) else { return ("—", "—") }
        let pctRank = (list.sorted { $0.changePct > $1.changePct }
            .firstIndex { $0.code == b.code }).map { $0 + 1 } ?? 0
        let mainRank = (list.sorted { $0.mainNetIn > $1.mainNetIn }
            .firstIndex { $0.code == b.code }).map { $0 + 1 } ?? 0
        func fmt(_ r: Int) -> String { r > 0 ? "第\(r)/\(list.count)" : "—" }
        return (fmt(pctRank), fmt(mainRank))
    }

    /// 菜单列表的排序键：与表头四列一一对应
    private static let sortKeys = ["alias", "price", "chg", "pct"]

    private func sortedForMenu(_ stocks: [Stock]) -> [Stock] {
        guard sortKey != "none", Self.sortKeys.contains(sortKey) else { return stocks }
        func value(_ stock: Stock) -> Double? {
            guard let q = quotes[stock.code] else { return nil }
            switch sortKey {
            case "price": return q.price
            case "chg": return q.price - q.prevClose
            case "pct": return q.changePct
            default: return nil
            }
        }
        let asc = sortAsc
        return stocks.enumerated().sorted { lhs, rhs in
            let l = lhs.element, r = rhs.element
            if sortKey == "alias" {
                let result = l.alias.localizedStandardCompare(r.alias)
                if result != .orderedSame { return asc ? result == .orderedAscending : result == .orderedDescending }
                return lhs.offset < rhs.offset
            }
            // 没有行情的排到最后（正序倒序都一样），其余按数值比较
            switch (value(l), value(r)) {
            case let (lv?, rv?):
                if lv != rv { return asc ? lv < rv : lv > rv }
                return lhs.offset < rhs.offset
            case (nil, _?): return false
            case (_?, nil): return true
            default: return lhs.offset < rhs.offset
            }
        }.map(\.element)
    }

    /// 表头文字：当前排序列带上 ▲/▼
    private func sortableColumnTitles() -> [String] {
        let base = ["名称", "现价", "涨跌额", "涨跌幅"]
        guard let index = Self.sortKeys.firstIndex(of: sortKey) else { return base }
        return base.enumerated().map { $0.offset == index ? $0.element + (sortAsc ? " ▲" : " ▼") : $0.element }
    }

    /// 点表头：数值列先降序（涨幅最大在前）→ 升序 → 回原始顺序
    private func toggleMenuSort(column: Int) {
        guard Self.sortKeys.indices.contains(column) else { return }
        let key = Self.sortKeys[column]
        if sortKey != key {
            sortKey = key
            sortAsc = false
        } else if !sortAsc {
            sortAsc = true
        } else {
            sortKey = "none"
        }
        UserDefaults.standard.set(sortKey, forKey: "menuSortKey")
        UserDefaults.standard.set(sortAsc, forKey: "menuSortAsc")
        NSLog("gupiao: 列表排序 key=%@ asc=%d", sortKey, sortAsc ? 1 : 0)
        if quotePopover.isShown {
            DispatchQueue.main.async { [weak self] in self?.rebuildQuotePanel() }
        }
    }

    /// ⚙ 状态栏样式菜单。
    /// 排版原则：最高频的「显示内容」直接摆在顶层（一次点击），其余细调全部收进「样式」子菜单，
    /// 顶层再给一行「当前状态」摘要，不用逐个子菜单翻也能知道现在是什么配置。
    private func makeStyleMenu() -> NSMenu {
        let m = NSMenu()
        func optionItem(_ label: String, _ value: String, current: String, action: Selector, icon: String? = nil) -> NSMenuItem {
            let it = NSMenuItem(title: label, action: action, keyEquivalent: "")
            it.target = self
            it.representedObject = value
            it.state = value == current ? .on : .off
            if let icon { it.image = BarIcon.image(icon, size: 14) }
            return it
        }
        func infoItem(_ title: String) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.isEnabled = false
            return it
        }
        func addSub(_ parent: NSMenu, _ title: String, _ child: NSMenu) {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.submenu = child
            parent.addItem(it)
        }

        m.addItem(infoItem("当前：\(barSummaryText())"))
        m.addItem(.separator())

        // ① 显示内容（高频，直接给选项）
        for (k, l) in [("pct", "只显示涨跌幅"), ("price", "只显示价格"),
                       ("full", "价格 + 涨跌额 + 涨跌幅"), ("icon", "只显示图标（矢量 K 线）")] {
            m.addItem(optionItem(l, k, current: cfg.barFormat, action: #selector(setBarFormat(_:))))
        }
        let nameToggle = NSMenuItem(title: "显示名称", action: #selector(setShowName(_:)), keyEquivalent: "")
        nameToggle.target = self
        nameToggle.state = cfg.barShowName ? .on : .off
        m.addItem(nameToggle)
        if !cfg.barTemplate.isEmpty {
            m.addItem(infoItem("提示：自定义模板生效中（\(cfg.barTemplate)）；点上面格式会自动关掉模板，点显示名称会增删模板里的 {name}"))
        }

        // ② 自定义模板（标签勾选式）
        let templateMenu = NSMenu()
        templateMenu.addItem(infoItem(cfg.barTemplate.isEmpty
                                        ? "预览：未使用模板（用上面的显示内容）"
                                        : "预览：\(templatePreviewText(cfg.barTemplate))"))
        if !cfg.barTemplate.isEmpty {
            templateMenu.addItem(infoItem("模板：\(cfg.barTemplate)"))
        }
        templateMenu.addItem(.separator())
        let tokens = templateTokens()
        if !tokens.isEmpty {
            templateMenu.addItem(infoItem("● 已选中：点开可 前移/后移/移除　○ 未选中：点一下加到末尾"))
        }
        func addTagItem(_ tag: (token: String, label: String), into menu: NSMenu) {
            let position = tokens.firstIndex(of: tag.token)
            var title = templateTagTitle(tag)
            if let position { title = "\(position + 1). " + title }
            let it = NSMenuItem(title: title, action: #selector(toggleTemplateTag(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = tag.token
            it.state = position == nil ? .off : .on
            if let position {
                let sub = NSMenu()
                for (label, delta) in [("前移", -1), ("后移", 1)] {
                    let move = NSMenuItem(title: label, action: #selector(moveTemplateTag(_:)), keyEquivalent: "")
                    move.target = self
                    move.representedObject = [tag.token, String(delta)]
                    move.isEnabled = tokens.indices.contains(position + delta)
                    sub.addItem(move)
                }
                sub.addItem(.separator())
                let remove = NSMenuItem(title: "移除", action: #selector(toggleTemplateTag(_:)), keyEquivalent: "")
                remove.target = self
                remove.representedObject = tag.token
                sub.addItem(remove)
                it.submenu = sub
                it.toolTip = "第 \(position + 1) 位（点开可前移/后移/移除）"
            } else {
                it.toolTip = "点击加入模板（加到末尾，顺序就是你点的顺序）"
            }
            menu.addItem(it)
        }
        // 常用标签直接列出来，其余指标收进「更多指标」，免得一屏 17 行
        for tag in BarTemplate.commonTags { addTagItem(tag, into: templateMenu) }
        let moreTagsMenu = NSMenu()
        let commonTokens = Set(BarTemplate.commonTags.map(\.token))
        for tag in BarTemplate.tags where !commonTokens.contains(tag.token) {
            addTagItem(tag, into: moreTagsMenu)
        }
        let moreTagsItem = NSMenuItem(title: "更多指标", action: nil, keyEquivalent: "")
        moreTagsItem.toolTip = "振幅 / 市盈率 / 市值 / 量比 / 今开 / 最高 / 最低 / 昨收 / 代码"
        moreTagsItem.submenu = moreTagsMenu
        templateMenu.addItem(moreTagsItem)
        templateMenu.addItem(.separator())
        let editTemplate = NSMenuItem(title: "编辑模板…（高级，可写任意文字）", action: #selector(editBarTemplate(_:)), keyEquivalent: "")
        editTemplate.target = self
        templateMenu.addItem(editTemplate)
        let clearTemplate = NSMenuItem(title: "不使用模板", action: #selector(clearBarTemplate(_:)), keyEquivalent: "")
        clearTemplate.target = self
        clearTemplate.state = cfg.barTemplate.isEmpty ? .on : .off
        templateMenu.addItem(clearTemplate)
        addSub(m, "自定义模板", templateMenu)

        // ③ 外观：深浅 / 前置图标 / 涨跌配色，三项平铺在一个子菜单里（最多两层，找设置不用翻三层）
        let appearanceMenu = NSMenu()
        for (v, l) in [("auto", "跟随系统"), ("light", "浅色"), ("dark", "深色")] {
            appearanceMenu.addItem(optionItem(l, v, current: cfg.appearance, action: #selector(setAppearance(_:))))
        }
        appearanceMenu.addItem(infoItem("深浅只影响面板/窗口，菜单栏那小块由系统与壁纸决定"))
        appearanceMenu.addItem(.separator())
        for (k, l) in [("none", "无"), ("glimpse", "余光"), ("chart", "K 线"), ("trend", "趋势线"), ("fish", "摸鱼"), ("wave", "微澜"), ("dot", "圆点")] {
            appearanceMenu.addItem(optionItem("图标：\(l)", k, current: cfg.barIcon, action: #selector(setBarIcon(_:)), icon: k))
        }
        appearanceMenu.addItem(.separator())
        appearanceMenu.addItem(optionItem("彩色（红涨绿跌）", "on", current: cfg.barColorful ? "on" : "off", action: #selector(setBarColorful(_:))))
        appearanceMenu.addItem(optionItem("单色（无颜色）", "off", current: cfg.barColorful ? "on" : "off", action: #selector(setBarColorful(_:))))
        addSub(m, "外观", appearanceMenu)

        // ④ 排版：字号 / 行数 / 列间距 / 分隔符 / 轮播，同样平铺
        let layoutMenu = NSMenu()
        for (v, l) in [(0.0, "自动（1 行 12 / 2 行 9.5）"), (10.0, "10 pt"), (11.0, "11 pt"),
                       (12.0, "12 pt"), (13.0, "13 pt"), (14.0, "14 pt")] {
            let it = NSMenuItem(title: "字号：\(l)", action: #selector(setBarFontSize(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = v
            it.state = cfg.barFontSize == v ? .on : .off
            layoutMenu.addItem(it)
        }
        layoutMenu.addItem(.separator())
        for n in 1...2 {
            layoutMenu.addItem(optionItem("行数：\(n) 行", String(n), current: String(cfg.barRows), action: #selector(setBarRows(_:))))
        }
        layoutMenu.addItem(.separator())
        for (v, l) in [(0.0, "紧凑"), (2.0, "标准"), (6.0, "宽松")] {
            let it = NSMenuItem(title: "列间距：\(l)", action: #selector(setBarSpacing(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = v
            it.state = cfg.barSpacing == v ? .on : .off
            layoutMenu.addItem(it)
        }
        layoutMenu.addItem(.separator())
        layoutMenu.addItem(infoItem("分隔符预览：\(separatorPreviewText())"))
        for (v, l) in [("  ", "两空格（默认）"), (" ", "空格"), (" | ", "竖线 ｜"),
                       (" · ", "圆点 ·"), (" / ", "斜杠 /"), ("", "无（紧贴）")] {
            let it = NSMenuItem(title: "分隔符：\(l)", action: #selector(setBarSeparator(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = v
            it.state = cfg.barSeparator == v ? .on : .off
            it.toolTip = v.isEmpty ? "无分隔符" : "「\(v)」"
            layoutMenu.addItem(it)
        }
        let customSeparator = NSMenuItem(title: "分隔符：自定义…", action: #selector(editBarSeparator(_:)), keyEquivalent: "")
        customSeparator.target = self
        layoutMenu.addItem(customSeparator)
        layoutMenu.addItem(infoItem("多行/轮播分列时画成竖线；单行只说一只时用不到"))
        layoutMenu.addItem(.separator())
        for (v, l) in [(0.0, "关闭"), (5.0, "5 秒"), (10.0, "10 秒"), (15.0, "15 秒"), (30.0, "30 秒"), (60.0, "60 秒")] {
            let it = NSMenuItem(title: "轮播：\(l)", action: #selector(setBarRotate(_:)), keyEquivalent: "")
            it.target = self
            it.representedObject = v
            it.state = cfg.barRotate == v ? .on : .off
            layoutMenu.addItem(it)
        }
        addSub(m, "排版", layoutMenu)

        m.addItem(.separator())
        let editItem = NSMenuItem(title: "编辑配置文件…", action: #selector(editConfig(_:)), keyEquivalent: "")
        editItem.target = self
        m.addItem(editItem)
        let reloadItem = NSMenuItem(title: "重新加载配置", action: #selector(reloadConfig(_:)), keyEquivalent: "")
        reloadItem.target = self
        m.addItem(reloadItem)
        return m
    }

    /// ⚙ 菜单顶部的状态摘要
    private func barSummaryText() -> String {
        var parts: [String] = []
        if cfg.barFormat == "icon" {
            parts.append("仅图标")
        } else if !cfg.barTemplate.isEmpty {
            parts.append("模板 \(cfg.barTemplate)")
        } else {
            switch cfg.barFormat {
            case "price": parts.append("价格")
            case "full": parts.append("完整")
            default: parts.append("涨跌幅")
            }
        }
        if cfg.barShowName { parts.append("带名称") }
        parts.append("\(cfg.barRows) 行")
        if cfg.barRotate > 0 { parts.append("\(Int(cfg.barRotate)) 秒轮播") }
        if cfg.monoMode {
            parts.append("黑白")
        } else if !cfg.barColorful {
            parts.append("单色")
        }
        if cfg.barIcon != "none" { parts.append("图标 \(cfg.barIcon)") }
        if cfg.appearance != "auto" { parts.append(appearanceName()) }
        return parts.joined(separator: " · ")
    }

    /// 分隔符子菜单顶部的实样预览：拿状态栏上最靠前的两只票拼一行
    private func separatorPreviewText() -> String {
        let keys: [String] = cfg.bar.isEmpty ? cfg.stocks.prefix(2).map(\.code) : Array(cfg.bar.prefix(2))
        let stocks = keys.compactMap { key in cfg.stocks.first { $0.code == key || $0.alias == key } }
        guard let first = stocks.first else { return "（先在管理窗口勾选上状态栏的股票）" }
        func text(_ stock: Stock) -> String {
            guard let q = quotes[stock.code] else { return stock.alias }
            let format = cfg.barFormat == "price" ? fmtByCode(q.price, code: stock.code) : pctTextOf(q)
            return cfg.barShowName ? "\(stock.alias) \(format)" : format
        }
        if stocks.count >= 2 {
            return text(first) + cfg.barSeparator + text(stocks[1])
        }
        return text(first)
    }

    /// 统一弹窗外观：去掉顶部空图标槽位、重排内容为不透明深/浅底卡片，并保证层级高于浮窗。
    func configureModalAlert(_ alert: NSAlert, hideIcon: Bool = true) {
        let popoverLevel = quotePopover.contentViewController?.view.window?.level.rawValue ?? 0
        let targetLevel = max(NSWindow.Level.modalPanel.rawValue, popoverLevel + 1)
        alert.window.level = NSWindow.Level(rawValue: targetLevel)

        guard hideIcon else { return }
        // NSAlert 即使把 alert.icon 设为空图，系统仍会保留 64pt 图标槽位，在顶部留出一大块空白。
        // 先让系统完成内部布局，再把空的 _NSAlertImageView 从内容视图中移除（连同其约束一起），
        // 并将上方所有内容整体下移一个图标高度、同步收紧窗口高度。
        alert.layout()
        guard let cv = alert.window.contentView else { return }
        let iconName = "_NSAlertImageView"
        if let iconView = cv.subviews.first(where: { NSStringFromClass(type(of: $0)) == iconName }),
           iconView.frame.height > 0 {
            let iconHeight = iconView.frame.height
            iconView.removeFromSuperview()
            for sub in cv.subviews {
                var f = sub.frame
                // 图标在最上方占据 iconHeight；下方的标题/正文/输入框/按钮整体向上等效下移，窗口同步缩短。
                f.origin.y += iconHeight
                sub.frame = f
            }
            var winFrame = alert.window.frame
            winFrame.size.height = max(80, winFrame.size.height - iconHeight)
            alert.window.setFrame(winFrame, display: false)
            // 去除系统给 _NSAlertContentView 留下的居中堆叠约束，避免再次布局时把内容压回中间/互相重叠
            // 逐一重排标题、说明、输入区与按钮区（自上而下），保证稳定不重叠。
            NSLayoutConstraint.deactivate(cv.constraints)
            let fields = cv.subviews.compactMap { $0 as? NSTextField }
            let accView = cv.subviews.first { !($0 is NSTextField) && !($0 is NSStackView) }
            let buttonStack = cv.subviews.first { $0 is NSStackView }
            let padX: CGFloat = 20
            let contentW = max(240, cv.bounds.width - padX * 2)
            var cursorTop = cv.bounds.height - 18
            for field in fields {
                let measured = field.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: contentW, height: 800)) ?? NSSize(width: contentW, height: 18)
                let h = max(field.frame.height, ceil(measured.height))
                cursorTop -= h
                field.frame = NSRect(x: padX, y: cursorTop, width: contentW, height: h)
                cursorTop -= 8
            }
            if let accView {
                let accH = accView.frame.height
                cursorTop -= 6
                cursorTop -= accH
                var f = accView.frame
                f.origin.y = max(16, cursorTop)
                f.size.width = min(f.width, cv.bounds.width - 32)
                f.size.height = accH
                f.origin.x = (cv.bounds.width - f.width) * 0.5
                accView.frame = f
                cursorTop = f.minY - 14
            }
            if let buttonStack {
                let bH = buttonStack.frame.height
                let bY = max(14, cursorTop - bH)
                buttonStack.frame = NSRect(x: buttonStack.frame.minX, y: bY, width: buttonStack.frame.width, height: bH)
            }
        }
        // 弹窗不透明深/浅底卡片，避免和背后玻璃/桌面混在一起看不清字。
        // 系统 _NSAlertContentView 在深色/半透背景下 layer 可能被系统重置，额外垫一层实底视图最稳。
        let isDark = configuredAppearance().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let solidBg: NSColor = isDark
            ? NSColor(srgbRed: 0.14, green: 0.14, blue: 0.16, alpha: 1)
            : NSColor(srgbRed: 0.97, green: 0.97, blue: 0.98, alpha: 1)
        alert.window.isOpaque = true
        alert.window.backgroundColor = solidBg
        if let root = cv.superview {
            root.wantsLayer = true
            root.layer?.backgroundColor = solidBg.cgColor
        }
        cv.wantsLayer = true
        cv.layer?.backgroundColor = solidBg.cgColor
        let backdrop = NSView(frame: cv.bounds)
        backdrop.autoresizingMask = [.width, .height]
        backdrop.wantsLayer = true
        backdrop.layer?.backgroundColor = solidBg.cgColor
        cv.addSubview(backdrop, positioned: .below, relativeTo: nil)
    }

    /// 统一弹窗展示入口：调用方只负责构造 NSAlert 内容，这里统一处理样式、层级、聚焦与下拉面板保护。
    @discardableResult
    func presentModalAlert(_ alert: NSAlert) -> NSApplication.ModalResponse {
        configureModalAlert(alert, hideIcon: true)
        let prevStyleMenuOpen = styleMenuOpen
        styleMenuOpen = true
        defer { styleMenuOpen = prevStyleMenuOpen }
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)
        return alert.runModal()
    }

    private func promptText(title: String, message: String, value: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "确定")
        alert.addButton(withTitle: "取消")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 300, height: 24))
        field.stringValue = value
        field.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard presentModalAlert(alert) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }

    private func infoAlert(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: "好")
        presentModalAlert(alert)
    }

    private func confirmAlert(_ title: String, _ message: String, ok: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: ok)
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        return presentModalAlert(alert) == .alertFirstButtonReturn
    }

    // MARK: 提醒设置菜单

    @objc private func showReminderMenu(_ sender: NSButton) {
        styleMenuOpen = true
        defer { styleMenuOpen = false }
        makeReminderMenu().popUp(positioning: nil,
                                at: NSPoint(x: sender.bounds.minX, y: sender.bounds.minY),
                                in: sender)
    }

    private func makeReminderMenu() -> NSMenu {
        let m = NSMenu()
        func item(_ title: String, _ action: Selector, _ value: Any? = nil, on: Bool = false) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            it.representedObject = value
            it.state = on ? .on : .off
            return it
        }
        func addSub(_ parent: NSMenu, _ title: String, _ child: NSMenu) {
            let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            it.submenu = child
            parent.addItem(it)
        }

        let header = NSMenuItem(title: "提醒", action: nil, keyEquivalent: "")
        header.isEnabled = false
        m.addItem(header)
        let modeText = ["cross": "穿越阈值时提醒一次", "every": "持续超限重复提醒", "once": "本次启动只提醒一次"][cfg.alertMode] ?? cfg.alertMode
        let summary = NSMenuItem(title: "涨跌幅 \(cfg.alertPct > 0 ? String(format: "±%.1f%%", cfg.alertPct) : "关闭") · 到价 \(cfg.alertPrices.count) 只 · \(modeText)",
                                 action: nil, keyEquivalent: "")
        summary.isEnabled = false
        m.addItem(summary)
        m.addItem(.separator())

        let pctMenu = NSMenu()
        for (v, l) in [(0.0, "关闭"), (3.0, "±3%"), (5.0, "±5%"), (8.0, "±8%")] {
            pctMenu.addItem(item(l, #selector(setAlertPct(_:)), v, on: cfg.alertPct == v))
        }
        pctMenu.addItem(.separator())
        pctMenu.addItem(item("自定义…", #selector(editAlertPct(_:))))
        addSub(m, "涨跌幅提醒", pctMenu)

        let modeMenu = NSMenu()
        for (v, l) in [("cross", "穿越阈值时提醒（回落重新武装）"),
                       ("every", "持续超过阈值就重复提醒"),
                       ("once", "本次启动只提醒一次")] {
            modeMenu.addItem(item(l, #selector(setAlertMode(_:)), v, on: cfg.alertMode == v))
        }
        addSub(m, "提醒方式", modeMenu)

        let dndMenu = NSMenu()
        dndMenu.addItem(item("关闭", #selector(setDndPreset(_:)), ["", ""], on: cfg.dndStart.isEmpty))
        dndMenu.addItem(item("22:00 – 08:00", #selector(setDndPreset(_:)), ["22:00", "08:00"],
                             on: cfg.dndStart == "22:00" && cfg.dndEnd == "08:00"))
        dndMenu.addItem(item("自定义…", #selector(editDnd(_:))))
        addSub(m, "免打扰时段", dndMenu)

        let sumMenu = NSMenu()
        sumMenu.addItem(item("关闭", #selector(setDailySummary(_:)), "", on: cfg.dailySummary.isEmpty))
        for t in ["15:05", "15:30", "16:00"] {
            sumMenu.addItem(item("交易日 \(t)（北京时间）", #selector(setDailySummary(_:)), t, on: cfg.dailySummary == t))
        }
        sumMenu.addItem(item("自定义…", #selector(editDailySummary(_:))))
        addSub(m, "收盘汇总通知", sumMenu)

        m.addItem(.separator())
        let hint = NSMenuItem(title: "提醒走系统通知；免打扰期间会被丢弃", action: nil, keyEquivalent: "")
        hint.isEnabled = false
        m.addItem(hint)
        m.addItem(item("打开系统通知设置…", #selector(openNotificationSettings(_:))))
        return m
    }

    @objc private func setAlertPct(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double, v >= 0, v <= 50 else { return }
        cfg.alertPct = v
        cfg.write()
        ensureNotificationPermission()
        remindedStateReset()
    }

    @objc private func editAlertPct(_ sender: NSMenuItem) {
        guard let input = promptText(title: "涨跌幅提醒阈值",
                                     message: "百分比，例如 5 表示任意自选涨或跌超过 ±5% 时提醒；填 0 关闭。",
                                     value: cfg.alertPct > 0 ? String(format: "%.1f", cfg.alertPct) : "") else { return }
        guard let v = Double(input.trimmingCharacters(in: .whitespaces)), v >= 0, v <= 50 else { return }
        cfg.alertPct = v
        cfg.write()
        ensureNotificationPermission()
        remindedStateReset()
    }

    @objc private func setAlertMode(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String, ["cross", "every", "once"].contains(v) else { return }
        cfg.alertMode = v
        cfg.write()
        remindedStateReset()
    }

    @objc private func setDndPreset(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? [String], v.count == 2 else { return }
        cfg.dndStart = v[0]
        cfg.dndEnd = v[1]
        cfg.write()
        DoNotDisturb.update(from: cfg)
    }

    @objc private func editDnd(_ sender: NSMenuItem) {
        guard let input = promptText(title: "免打扰时段",
                                     message: "格式 22:00-08:00（本地时间，支持跨零点）；留空关闭。",
                                     value: cfg.dndStart.isEmpty ? "" : "\(cfg.dndStart)-\(cfg.dndEnd)") else { return }
        let text = input.replacingOccurrences(of: "—", with: "-").replacingOccurrences(of: "–", with: "-")
        let parts = text.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.isEmpty || (parts.count == 1 && parts[0].isEmpty) {
            cfg.dndStart = ""
            cfg.dndEnd = ""
        } else if parts.count == 2, DoNotDisturb.minutes(parts[0]) != nil, DoNotDisturb.minutes(parts[1]) != nil {
            cfg.dndStart = parts[0]
            cfg.dndEnd = parts[1]
        } else {
            infoAlert("格式不对", "请按 22:00-08:00 填写，留空关闭。")
            return
        }
        cfg.write()
        DoNotDisturb.update(from: cfg)
    }

    @objc private func setDailySummary(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        cfg.dailySummary = v
        cfg.write()
        ensureNotificationPermission()
        rebuildSummaryTimer()
    }

    @objc private func editDailySummary(_ sender: NSMenuItem) {
        guard let input = promptText(title: "收盘汇总通知时间",
                                     message: "北京时间 HH:mm，例如 15:05（A 股收盘后）。留空关闭；当天重启且已过时间会补发一次。",
                                     value: cfg.dailySummary) else { return }
        let text = input.trimmingCharacters(in: .whitespaces)
        guard text.isEmpty || DoNotDisturb.minutes(text) != nil else {
            infoAlert("格式不对", "请按 15:05 这样的 HH:mm 格式填写。")
            return
        }
        cfg.dailySummary = text
        cfg.write()
        ensureNotificationPermission()
        rebuildSummaryTimer()
    }

    @objc private func openNotificationSettings(_ sender: NSMenuItem) {
        closeMenu()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.notifications") {
            NSWorkspace.shared.open(url)
        }
    }

    /// 阈值/方式变化后，之前的「已提醒」状态就不适用了
    private func remindedStateReset() {
        alertedUp.removeAll()
        alertedDown.removeAll()
        alertedOnce.removeAll()
        lastAlertAt.removeAll()
        activePriceSides.removeAll()
    }

    // MARK: 自选股分组

    @objc private func showGroupMenu(_ sender: NSButton) {
        styleMenuOpen = true
        defer {
            styleMenuOpen = false
            if pendingPanelReload {
                pendingPanelReload = false
                DispatchQueue.main.async { [weak self] in self?.rebuildQuotePanel() }
            }
        }
        makeGroupMenu().popUp(positioning: nil,
                              at: NSPoint(x: sender.bounds.minX, y: sender.bounds.minY),
                              in: sender)
    }

    private func makeGroupMenu() -> NSMenu {
        let m = NSMenu()
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let it = NSMenuItem(title: title, action: action, keyEquivalent: "")
            it.target = self
            return it
        }
        let header = NSMenuItem(title: "自选股分组", action: nil, keyEquivalent: "")
        header.isEnabled = false
        m.addItem(header)
        for g in cfg.groups {
            let it = item("\(g.name)（\(g.stocks.count) 只）", #selector(setActiveGroup(_:)))
            it.representedObject = g.name
            it.state = g.name == cfg.activeGroup.name ? .on : .off
            m.addItem(it)
        }
        m.addItem(.separator())
        m.addItem(item("新建分组…", #selector(newGroup(_:))))
        m.addItem(item("重命名当前分组…", #selector(renameActiveGroup(_:))))
        let del = item("删除当前分组…", #selector(deleteActiveGroup(_:)))
        del.isEnabled = cfg.groups.count > 1
        m.addItem(del)
        m.addItem(.separator())
        m.addItem(item("导出配置…", #selector(exportConfig(_:))))
        m.addItem(item("导入配置…", #selector(importConfig(_:))))
        m.addItem(.separator())
        m.addItem(item("打开配置文件…", #selector(editConfig(_:))))
        m.addItem(item("重新加载配置", #selector(reloadConfig(_:))))
        return m
    }

    /// 切换分组后：重算轮播、重绘状态栏，并让管理窗口跟上
    private func afterGroupChange() {
        cfg.write()
        rotateIndex = 0
        rebuildRotateTimer()
        renderTitle()
        manageWC?.reloadFromConfig()
        refresh()
        // 下拉面板要跟着换内容：分组菜单还开着时等它关掉再重建，
        // 从面板顶部的切换条点的话（菜单没开）立刻重建
        if styleMenuOpen {
            pendingPanelReload = true
        } else if quotePopover.isShown {
            DispatchQueue.main.async { [weak self] in self?.rebuildQuotePanel() }
        }
    }

    /// 面板顶部分组条点击
    private func selectGroupFromPanel(_ name: String) {
        guard name != cfg.activeGroup.name, cfg.groups.contains(where: { $0.name == name }) else { return }
        cfg.activeGroupName = name
        afterGroupChange()
    }

    @objc private func setActiveGroup(_ sender: NSMenuItem) {
        guard let name = sender.representedObject as? String,
              name != cfg.activeGroup.name,
              cfg.groups.contains(where: { $0.name == name }) else { return }
        cfg.activeGroupName = name
        afterGroupChange()
    }

    @objc private func newGroup(_ sender: NSMenuItem) {
        guard let input = promptText(title: "新建分组",
                                     message: "分组名，例如「持仓」「观察池」。新建后自动切换过去，可各自勾选状态栏股票。",
                                     value: "") else { return }
        guard cfg.addGroup(named: input) else {
            infoAlert("分组名无效", "名字不能为空，也不能和现有分组重复。")
            return
        }
        afterGroupChange()
    }

    @objc private func renameActiveGroup(_ sender: NSMenuItem) {
        let old = cfg.activeGroup.name
        guard let input = promptText(title: "重命名分组", message: "当前分组：\(old)", value: old) else { return }
        guard cfg.renameGroup(from: old, to: input) else {
            infoAlert("分组名无效", "名字不能为空，也不能和现有分组重复。")
            return
        }
        afterGroupChange()
    }

    @objc private func deleteActiveGroup(_ sender: NSMenuItem) {
        let name = cfg.activeGroup.name
        guard cfg.groups.count > 1 else {
            infoAlert("不能删除", "至少保留一个分组。")
            return
        }
        guard confirmAlert("删除分组「\(name)」？",
                           "只删除这个分组和它的状态栏勾选；持仓、成本、到价提醒是按代码保存的，不受影响。",
                           ok: "删除") else { return }
        cfg.removeGroup(named: name)
        afterGroupChange()
    }

    // MARK: 配置导入导出

    @objc private func exportConfig(_ sender: NSMenuItem) {
        closeMenu()
        let panel = NSSavePanel()
        panel.title = "导出 余光 (Glimpse) 配置"
        panel.nameFieldStringValue = "glimpse-config.json"
        panel.allowedContentTypes = [.json]
        panel.canCreateDirectories = true
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard Config.write(cfg.jsonObject(), to: url) else {
            infoAlert("导出失败", "无法写入 \(url.path)")
            return
        }
        NSLog("gupiao: 配置已导出到 \(url.path)")
        infoAlert("已导出", "配置已写入 \(url.lastPathComponent)（共 \(cfg.groups.count) 个分组）。")
    }

    @objc private func importConfig(_ sender: NSMenuItem) {
        closeMenu()
        let panel = NSOpenPanel()
        panel.title = "导入 gupiao 配置"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        NSApp.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            infoAlert("导入失败", "\(url.lastPathComponent) 不是有效的 JSON 文件。")
            return
        }
        guard obj["groups"] != nil || obj["stocks"] != nil else {
            infoAlert("导入失败", "文件里没有 groups / stocks 字段，看起来不是 gupiao 配置文件。")
            return
        }

        var imported = Config()
        imported.apply(obj)
        imported.normalizeGroups()

        let alert = NSAlert()
        alert.messageText = "导入配置"
        alert.informativeText = "来源：\(url.lastPathComponent)\n"
            + "共 \(imported.groups.count) 个分组、"
            + "\(imported.groups.reduce(0) { $0 + $1.stocks.count }) 只股票。\n\n"
            + "「替换全部」会覆盖当前自选、分组、持仓、样式等所有设置；\n"
            + "「作为新分组」只把文件里的分组追加进来，保留当前设置。"
        alert.addButton(withTitle: "替换全部")
        alert.addButton(withTitle: "作为新分组")
        alert.addButton(withTitle: "取消")
        configureModalAlert(alert, hideIcon: true)
        NSApp.activate(ignoringOtherApps: true)
        alert.window.makeKeyAndOrderFront(nil)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            cfg = imported
            cfg.write()
            DoNotDisturb.update(from: cfg)
            quotes.removeAll()
            lastUpdate = nil
            remindedStateReset()
            lastPrices.removeAll()
            ensureNotificationPermission()
            rebuildSummaryTimer()
            afterGroupChange()
            infoAlert("已导入", "配置已替换。若文件里改了老板键，需要重启应用才生效。")
        case .alertSecondButtonReturn:
            let start = cfg.groups.count
            var existing = Set(cfg.groups.map(\.name))
            for g in imported.groups {
                var name = g.name
                var n = 2
                while existing.contains(name) {
                    name = "\(g.name) \(n)"
                    n += 1
                }
                existing.insert(name)
                cfg.groups.append(StockGroup(name: name, stocks: g.stocks, bar: g.bar))
            }
            if cfg.groups.indices.contains(start) { cfg.activeGroupName = cfg.groups[start].name }
            afterGroupChange()
            infoAlert("已导入", "新增 \(imported.groups.count) 个分组，当前已切到「\(cfg.activeGroup.name)」。")
        default:
            break
        }
    }

    // MARK: 菜单图标工具栏（高频操作图标化）

    private func iconToolbarView() -> NSView {
        let defs: [(String, String, Selector)] = [
            ("search", "搜索添加股票：打开同一管理窗口并聚焦搜索（⌘F）", #selector(showSearch(_:))),
            ("list", "管理自选股：同一窗口内排序/删除/分组（⌘E）", #selector(showManage(_:))),
            ("folder", "自选股分组：当前「\(cfg.activeGroup.name)」（点击切换/新建/导入导出）",
             #selector(showGroupMenu(_:))),
            ("bell", "提醒设置：涨跌幅阈值 / 到价 / 免打扰 / 收盘汇总", #selector(showReminderMenu(_:))),
            (appearanceIconName(), "点击切换外观：\(appearanceName())（跟随系统 → 浅色 → 深色）", #selector(cycleAppearance(_:))),
            ("refresh", "立即刷新（⌘R）", #selector(refreshNow(_:))),
            ("fish", quiet ? "摸鱼模式开启中，点击恢复显示（⌥H）" : "摸鱼模式：隐藏数值（⌥H）", #selector(toggleQuietFromMenu(_:))),
            ("power", "退出（⌘Q）", #selector(quitApp(_:))),
            ("sliders", "偏好设置", #selector(showStyleMenu(_:))),
        ]
        let slot: CGFloat = defs.count > 8 ? 37 : 41   // 9 个按钮时收一点格宽，面板不用变宽
        let container = MenuToolbarView(frame: NSRect(x: 0, y: 0, width: 13 + CGFloat(defs.count) * slot, height: 30))
        for (i, def) in defs.enumerated() {
            let frame = NSRect(x: 8 + CGFloat(i) * slot, y: 3, width: 32, height: 24)
            let btn = HoverButton(frame: frame)
            btn.image = BarIcon.image(def.0, size: 16)
            btn.target = self
            btn.action = def.2
            btn.toolTip = def.1
            container.addSubview(btn)
        }
        return container
    }

    @objc private func showStyleMenu(_ sender: NSButton) {
        closeMenu()
        if settingsWC == nil { settingsWC = SettingsWindowController(appDelegate: self) }
        settingsWC?.showWindow(nil)
    }

    private func closeMenu() {
        quotePopover.performClose(nil)
        // 面板靠「激活应用」换取正常亮度，关掉后若我们自己没有窗口留在屏幕上，
        // 就把前台还给上一个应用，免得用户回到编辑器打字没有反应。
        // 注意清单要包含所有会弹出的窗口——漏了谁，谁刚打开就会被 NSApp.hide 一起藏掉
        // （板块详情窗曾漏在这里，点开就消失）。
        DispatchQueue.main.async { [weak self] in
            guard let self, NSApp.isActive else { return }
            let ours = [self.manageWC?.window, self.settingsWC?.window, self.detailWC?.window,
                        self.boardDetailWC?.window, self.pnlWC?.window]
                + self.hudWCs.values.map { $0.window }
            guard ours.allSatisfy({ $0?.isVisible != true }) else { return }
            NSApp.hide(nil)      // 比 deactivate() 可靠：会把这个 accessory 应用收起并把前台还给上一个应用
        }
    }

    @objc private func toggleQuietFromMenu(_ sender: Any) {
        closeMenu()
        quiet.toggle()
    }

    @objc private func quitApp(_ sender: Any) {
        closeMenu()
        NSApp.terminate(nil)
    }

    /// 每项数据单独成列，避免名称长度和数字位数影响其他列的位置。
    private func menuRowParts(for s: Stock) -> [NSAttributedString] {
        let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        func text(_ value: String, _ color: NSColor, _ font: NSFont) -> NSAttributedString {
            NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color])
        }
        let name = text(s.alias, .labelColor, nameFont)
        guard let q = quotes[s.code] else {
            return [name,
                    text(lastUpdate == nil ? "获取中…" : "暂无行情", .secondaryLabelColor, numFont),
                    text("—", .tertiaryLabelColor, numFont),
                    text("—", .tertiaryLabelColor, numFont)]
        }
        let color = pctColor(q)
        return [name, text(fmtN(q.price, code: s.code), .labelColor, numFont),
                text(chgText(q), color, numFont), text(pctText(q), color, numFont)]
    }

    // MARK: 动作

    @objc private func toggleQuiet(_ sender: NSMenuItem) { quiet.toggle() }
    // MARK: 可视化设置页接口

    func settingsConfig() -> Config { cfg }

    func settingsSetFormat(_ value: String) {
        guard ["pct", "price", "full", "icon"].contains(value) else { return }
        cfg.barFormat = value
        cfg.barTemplate = ""
        cfg.barShowName = false
        cfg.write()
        renderTitle()
        settingsWC?.reloadFromConfig()
    }

    /// 设置页不再提供独立「显示名称」开关：名称就是普通字段，由字段顺序决定。
    func settingsNormalizeNameField() {
        let shouldShow = !cfg.barTemplate.isEmpty && cfg.barTemplate.contains("{name}")
        guard cfg.barShowName != shouldShow else { return }
        cfg.barShowName = shouldShow
        cfg.write()
        renderTitle()
    }

    func settingsSetShowName(_ value: Bool) {
        cfg.barShowName = value
        if !cfg.barTemplate.isEmpty {
            var tokens = templateTokens()
            if value {
                if !tokens.contains("{name}") { tokens.insert("{name}", at: 0) }
            } else {
                tokens.removeAll { $0 == "{name}" }
            }
            cfg.barTemplate = tokens.joined(separator: " ")
        }
        cfg.write()
        renderTitle()
    }

    @discardableResult
    func settingsSetTemplate(_ value: String) -> (message: String, isError: Bool)? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || BarTemplate.hasPlaceholder(trimmed) else {
            return ("模板里没有占位符，未保存；示例：{name} {price} ({pct})", true)
        }
        if !trimmed.isEmpty { cfg.barFormat = cfg.barFormat == "icon" ? "pct" : cfg.barFormat }
        // 只把纯空白当成清空；中间/两端的空格都原样保留（高级模板要在光标处插空格）。
        cfg.barTemplate = trimmed.isEmpty ? "" : value
        cfg.barShowName = cfg.barTemplate.contains("{name}")
        cfg.write()
        renderTitle()
        return trimmed.isEmpty ? ("已清空模板，回到基础格式。", false) : nil
    }

    func settingsSetRows(_ value: Int) {
        guard (1...2).contains(value) else { return }
        cfg.barRows = value
        cfg.write()
        rotateIndex = 0
        renderTitle()
    }

    func settingsSetFontSize(_ value: Double) {
        guard value == 0 || (8...20).contains(value) else { return }
        cfg.barFontSize = value
        cfg.write()
        removeBarLinesLabel()
        renderTitle()
    }

    func settingsSetSpacing(_ value: Double) {
        guard (0...20).contains(value) else { return }
        cfg.barSpacing = value
        cfg.write()
        renderTitle()
    }

    func settingsSetRotate(_ value: Double) {
        guard value >= 0, value <= 3600 else { return }
        cfg.barRotate = value
        cfg.write()
        rotateIndex = 0
        rebuildRotateTimer()
        renderTitle()
    }

    func settingsSetSeparator(_ value: String) {
        guard value.count <= 8 else { return }
        cfg.barSeparator = value
        cfg.write()
        renderTitle()
    }

    func settingsSetIcon(_ value: String) {
        guard ["none", "glimpse", "chart", "trend", "fish", "wave", "dot"].contains(value) else { return }
        cfg.barIcon = value
        cfg.write()
        renderTitle()
    }

    func settingsSetColorful(_ value: Bool) {
        cfg.barColorful = value
        cfg.write()
        renderTitle()
    }

    func settingsSetUpIsRed(_ value: Bool) {
        cfg.upIsRed = value
        cfg.write()
        renderTitle()
        if quotePopover.isShown { rebuildQuotePanel() }
    }

    func settingsSetShowSparkline(_ value: Bool) {
        cfg.showSparkline = value
        cfg.write()
        if quotePopover.isShown { rebuildQuotePanel() }
    }

    func settingsSetBarProfitMode(_ value: String) {
        guard ["none", "today", "total", "both"].contains(value) else { return }
        cfg.barProfitMode = value
        cfg.write()
        renderTitle()
    }

    /// 菜单栏当前是深色还是浅色（单色文字颜色、设置页预览背景都按这个走）。
    func settingsMenuBarIsDark() -> Bool {
        let appearance = statusItem.button?.window?.effectiveAppearance
        let name = appearance?.bestMatch(from: [.aqua, .darkAqua, .vibrantLight, .vibrantDark])
        return name == .darkAqua || name == .vibrantDark
    }

    func settingsMonoColor(darkOverride: Bool? = nil) -> NSColor {
        if let color = Config.color(fromHex: cfg.barMonoColor) { return color }
        let dark = darkOverride ?? settingsMenuBarIsDark()
        return dark
            ? NSColor.white.withAlphaComponent(0.92)
            : NSColor.black.withAlphaComponent(0.72)
    }

    /// 设置页顶部预览用的前置矢量图标，尺寸跟真实状态栏一致。
    func settingsPreviewIcon() -> NSImage? {
        guard cfg.barIcon != "none" || cfg.barFormat == "icon" else { return nil }
        let name = cfg.barIcon == "none" ? "glimpse" : cfg.barIcon
        let fontSize: CGFloat = cfg.barFontSize > 0
            ? CGFloat(cfg.barFontSize)
            : (cfg.barRows > 1 ? 9.5 : 12)
        let size: CGFloat = name == "dot" ? 6 : (cfg.barFormat == "icon" ? 15 : max(11, fontSize + 2))
        return BarIcon.image(name, size: size)
    }

    func settingsSetMonoColor(_ hex: String?) {
        let value = hex?.uppercased() ?? ""
        cfg.barMonoColor = value.isEmpty || Config.isValidColorHex(value) ? value : cfg.barMonoColor
        cfg.write()
        renderTitle()
    }

    func settingsSetAppearance(_ value: String) {
        guard ["auto", "light", "dark"].contains(value) else { return }
        cfg.appearance = value
        cfg.write()
        applyAppearance()
    }

    /// 实时调整所有玻璃浮窗、设置页、管理窗、钉窗与下拉面板的背景不透明度
    func settingsSetBgOpacity(_ value: Double, persist: Bool = true) {
        let clamped = min(max(value, 0), 1)
        cfg.bgOpacity = clamped
        AppAppearanceState.shared.bgOpacity = clamped
        applyPopoverOpacity()
        if persist { cfg.write() }
    }

    /// 保存在线更新源地址（清空表示禁用自动检查；更新源需托管 update.json）
    func settingsSetUpdateFeedURL(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 500 else { return }
        cfg.updateFeedURL = trimmed
        cfg.write()
    }

    func settingsSetQuietIcon(_ value: String) {
        guard ["fish", "glimpse", "wave", "dot", "text"].contains(value) else { return }
        cfg.quietIcon = value
        if value != "text" { cfg.quietTitle = "" }
        cfg.write()
        renderTitle()
    }

    func settingsSetMonoMode(_ value: Bool) {
        cfg.monoMode = value
        AppAppearanceState.shared.monoMode = value
        cfg.write()
        syncSharedColors()
        applyAppearance()
        for hud in hudWCs.values { hud.refresh(quotes: quotes) }
        manageWC?.reloadFromConfig()
    }

    /// 设置页顶部预览：复用与真实状态栏相同的分列、间距、分隔符与图标逻辑。
    func settingsPreviewData(page: Int = 0, darkOverride: Bool? = nil) -> SettingsPreviewData {
        let mono = settingsMonoColor(darkOverride: darkOverride)
        let fontSize = barFontSize()
        if cfg.barFormat == "icon" {
            return SettingsPreviewData(
                icon: settingsPreviewIcon(),
                spacing: barColumnSpacing,
                fontSize: fontSize,
                accessibilityText: "仅图标"
            )
        }
        if cfg.stocks.isEmpty {
            let fallback = NSAttributedString(string: "先加一只自选股", attributes: [
                .font: NSFont.systemFont(ofSize: 12),
                .foregroundColor: mono.withAlphaComponent(0.72),
            ])
            return SettingsPreviewData(
                icon: settingsPreviewIcon(),
                spacing: barColumnSpacing,
                fontSize: fontSize,
                fallbackText: fallback,
                accessibilityText: "先加一只自选股"
            )
        }

        let shown = cfg.bar.compactMap { key in cfg.stocks.first { $0.code == key || $0.alias == key } }
        let full = shown.isEmpty ? Array(cfg.stocks.prefix(cfg.barRows)) : shown
        let pageCount = max(1, Int(ceil(Double(full.count) / Double(cfg.barRows))))
        let rotating = full.count > 2 && pageCount > 1 && cfg.barRotate > 0
        let template = activeTemplate()
        let style = BarTemplate.Style(fontSize: fontSize,
                                      colorful: cfg.monoMode ? false : cfg.barColorful,
                                      up: upColorPublic(),
                                      down: downColorPublic(),
                                      flat: mono,
                                      monoColor: mono)
        if cfg.barRows == 1 && !rotating {
            let line = NSMutableAttributedString()
            for (index, stock) in full.enumerated() {
                if index > 0 {
                    line.append(NSAttributedString(string: cfg.barSeparator, attributes: [
                        .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
                        .foregroundColor: mono,
                    ]))
                }
                line.append(lineAttributed(for: stock, fontSize: fontSize, template: template, style: style))
            }
            if let profitAttr = barProfitAttributed(fontSize: fontSize, style: style) {
                line.append(NSAttributedString(string: cfg.barSeparator, attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: fontSize, weight: .regular),
                    .foregroundColor: mono,
                ]))
                line.append(profitAttr)
            }
            return SettingsPreviewData(
                icon: settingsPreviewIcon(),
                columns: [[line]],
                separator: nil,
                spacing: barColumnSpacing,
                fontSize: fontSize,
                isRotating: false,
                accessibilityText: line.string,
                pageIndex: 0,
                pageCount: 1
            )
        }
        let pageIndex = max(0, min(page, pageCount - 1))
        let start = pageIndex * cfg.barRows
        let list = Array(full[start..<min(start + cfg.barRows, full.count)])
        var columns = list.map { barColumnParts(for: $0, fontSize: fontSize, template: template, style: style) }
        if let profitAttr = barProfitAttributed(fontSize: fontSize, style: style), !columns.isEmpty {
            columns[0].append(profitAttr)
        }
        let accessibility = columns.map { $0.map(\.string).joined(separator: " ") }.joined(separator: "；")
        return SettingsPreviewData(
            icon: settingsPreviewIcon(),
            columns: columns,
            separator: cfg.barRows > 1 ? barSeparatorColumn() : nil,
            spacing: barColumnSpacing,
            fontSize: fontSize,
            isRotating: rotating,
            accessibilityText: accessibility,
            pageIndex: pageIndex,
            pageCount: pageCount
        )
    }

    @objc private func refreshNow(_ sender: NSMenuItem) { refresh(force: true) }

    @objc private func setBarFormat(_ sender: NSMenuItem) {
        guard let key = sender.representedObject as? String else { return }
        cfg.barFormat = key
        // 模板优先于「显示内容」：点了具体格式就把模板关掉，否则点了完全没反应
        if !cfg.barTemplate.isEmpty { cfg.barTemplate = "" }
        cfg.write()
        renderTitle()
    }

    @objc private func setShowName(_ sender: NSMenuItem) {
        cfg.barShowName.toggle()
        // 有模板时名称由模板里的 {name} 决定，这里直接把标签加上/去掉，保证开关真的有效
        if !cfg.barTemplate.isEmpty {
            var tokens = templateTokens()
            if cfg.barShowName {
                if !tokens.contains("{name}") { tokens.insert("{name}", at: 0) }
            } else {
                tokens.removeAll { $0 == "{name}" }
            }
            cfg.barTemplate = tokens.joined(separator: " ")
        }
        cfg.write()
        renderTitle()
    }

    @objc private func setBarRows(_ sender: NSMenuItem) {
        guard let v = Int(sender.representedObject as? String ?? ""), (1...2).contains(v) else { return }
        cfg.barRows = v
        cfg.write()
        rotateIndex = 0
        renderTitle()
    }

    @objc private func setBarIcon(_ sender: NSMenuItem) {
        cfg.barIcon = sender.representedObject as? String ?? "none"
        cfg.write()
        renderTitle()
    }

    @objc private func setBarRotate(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double, v >= 0 else { return }
        cfg.barRotate = v
        cfg.write()
        rotateIndex = 0
        rebuildRotateTimer()
        renderTitle()
    }

    @objc private func setBarColorful(_ sender: NSMenuItem) {
        cfg.barColorful = (sender.representedObject as? String) == "on"
        cfg.write()
        renderTitle()
    }

    // MARK: 应用外观

    @objc private func setAppearance(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String, ["auto", "light", "dark"].contains(v) else { return }
        cfg.appearance = v
        cfg.write()
        applyAppearance()
    }

    private func appearanceName() -> String {
        switch cfg.appearance {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    private func appearanceIconName() -> String {
        switch cfg.appearance {
        case "light": return "theme-light"
        case "dark": return "theme-dark"
        default: return "theme-auto"
        }
    }

    /// 工具栏那个太阳/月亮：点一次按 跟随系统 → 浅色 → 深色 → 跟随系统 循环
    @objc private func cycleAppearance(_ sender: NSButton) {
        switch cfg.appearance {
        case "auto": cfg.appearance = "light"
        case "light": cfg.appearance = "dark"
        default: cfg.appearance = "auto"
        }
        cfg.write()
        applyAppearance()
        sender.image = BarIcon.image(appearanceIconName(), size: 16)
        sender.toolTip = "点击切换外观：\(appearanceName())（跟随系统 → 浅色 → 深色）"
    }

    /// 配置对应的外观对象。auto 也解析成系统当前的标准外观（aqua/darkAqua），不再返回 nil：
    /// nil 会让 popover/浮窗继承菜单栏那套 vibrant 外观，导致「跟随系统」与「浅色/深色」看起来不一样。
    private func configuredAppearance() -> NSAppearance {
        let name: NSAppearance.Name
        switch cfg.appearance {
        case "light": name = .aqua
        case "dark": name = .darkAqua
        default: name = systemIsDark() ? .darkAqua : .aqua
        }
        return NSAppearance(named: name) ?? NSAppearance(named: .aqua)!
    }

    /// 系统当前是否深色：读全局设置 AppleInterfaceStyle，不依赖任何窗口是否已创建，
    /// 也不受应用自身外观覆写影响（启动瞬间状态栏窗口可能还没建好，不能靠它判断）。
    private func systemIsDark() -> Bool {
        let style = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleInterfaceStyle"] as? String
        return style == "Dark"
    }

    /// 系统深浅色切换：仅「跟随系统」需要重新解析下发（浅色/深色是固定的，不受系统影响）。
    @objc private func systemThemeChanged() {
        guard cfg.appearance == "auto" else { return }
        // 略等系统外观就位再读，避免读到切换前的旧值
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            self?.applyAppearance()
        }
    }

    /// 应用级外观。
    /// 两个坑：
    /// 1) 只设 NSApp.appearance 改不动下拉面板——popover 挂在状态栏按钮上，默认继承的是菜单栏那套
    ///    vibrant 外观，必须显式给 popover 和它的内容视图下发外观（之前「切了没效果」就是这个原因）；
    /// 2) 状态栏按钮自己的窗口不能碰，那一小块的深浅归系统/壁纸管，改了会让数字变黑看不清。
    private func applyAppearance() {
        let appearance = configuredAppearance()
        AppAppearanceState.shared.bgOpacity = cfg.bgOpacity
        AppAppearanceState.shared.monoMode = cfg.monoMode
        syncSharedColors()
        NSApp.appearance = appearance
        quotePopover.appearance = appearance
        for window in NSApp.windows where window !== statusItem.button?.window {
            window.appearance = appearance
        }
        for controller in [manageWC, settingsWC, detailWC] {
            controller?.window?.appearance = appearance
        }
        boardDetailWC?.window?.appearance = appearance
        for hud in hudWCs.values { hud.window?.appearance = appearance }
        if quotePopover.isShown { rebuildQuotePanel() }   // 面板内容重建后再下发一次
        quotePopover.contentViewController?.view.appearance = appearance
        if quotePopover.isShown { pinPanelAppearance() }
        applyPopoverOpacity()
        for window in NSApp.windows where window !== statusItem.button?.window { window.displayIfNeeded() }
        settingsWC?.refreshPreview()
        detailWC?.updateIfVisible()
        boardDetailWC?.refresh(board: nil)
        renderTitle()
    }

    // MARK: 状态栏模板 / 字号 / 间距 / 分隔符

    /// 当前模板里已选中的标签序列。顺序就是你勾选的顺序；非标签的自定义文字不在这里
    /// （要写任意文字例如 "{price} ({pct})" 请用「编辑模板…（高级）」）
    private func templateTokens() -> [String] {
        let known = Set(BarTemplate.tags.map(\.token))
        return cfg.barTemplate.split(separator: " ").map(String.init).filter { known.contains($0) }
    }

    private func setTemplateTokens(_ tokens: [String]) {
        cfg.barTemplate = tokens.joined(separator: " ")
        cfg.write()
        renderTitle()
    }

    /// 标签勾选：没选中的加到末尾（顺序=点击顺序），已选中的移除
    @objc private func toggleTemplateTag(_ sender: NSMenuItem) {
        guard let token = sender.representedObject as? String else { return }
        var tokens = templateTokens()
        if let index = tokens.firstIndex(of: token) {
            tokens.remove(at: index)
        } else {
            tokens.append(token)
        }
        setTemplateTokens(tokens)
    }

    /// 前移 / 后移一位（representedObject = [token, "-1"/"1"]）
    @objc private func moveTemplateTag(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? [String], payload.count == 2,
              let delta = Int(payload[1]) else { return }
        var tokens = templateTokens()
        guard let index = tokens.firstIndex(of: payload[0]) else { return }
        let target = index + delta
        guard tokens.indices.contains(target) else { return }
        tokens.swapAt(index, target)
        setTemplateTokens(tokens)
    }

    /// 菜单里每个标签后面跟上当前值，勾选前就知道会显示成什么样
    private func templateTagTitle(_ tag: (token: String, label: String)) -> String {
        guard let stock = cfg.stocks.first(where: { quotes[$0.code] != nil }) ?? cfg.stocks.first else {
            return tag.label
        }
        // 标签存的是带花括号的模板片段（"{name}"），取值时要还原成占位符名
        let key = String(tag.token.dropFirst().dropLast()).lowercased()
        guard let q = quotes[stock.code],
              let value = BarTemplate.placeholderValue(key, stock: stock, quote: q,
                                                       style: barStyle(fontSize: 11),
                                                       code: stock.code)?.string,
              !value.isEmpty else {
            return "\(tag.label)    …"
        }
        return "\(tag.label)    \(value)"
    }

    /// 用真实行情渲染一遍模板，作为菜单顶部的预览
    private func templatePreviewText(_ template: String) -> String {
        guard let stock = cfg.stocks.first(where: { quotes[$0.code] != nil }) ?? cfg.stocks.first else {
            return "先加一只自选股"
        }
        let fields = BarTemplate.fields(template: template, stock: stock,
                                        quote: quotes[stock.code], style: barStyle(fontSize: 11))
        let text = fields.map(\.string).joined()
        return text.isEmpty ? "（空）" : text
    }

    @objc private func setBarTemplate(_ sender: NSMenuItem) {
        guard let value = sender.representedObject as? String else { return }
        cfg.barTemplate = value
        cfg.write()
        renderTitle()
    }

    @objc private func clearBarTemplate(_ sender: NSMenuItem) {
        cfg.barTemplate = ""
        cfg.write()
        renderTitle()
    }

    @objc private func editBarTemplate(_ sender: NSMenuItem) {
        guard let input = promptText(title: "自定义状态栏模板（高级）",
                                     message: "平时用「自定义模板」里的标签勾选就够了；这里可以手写任意文字，比如「{name} {price} ({pct})」。\n" + BarTemplate.help,
                                     value: cfg.barTemplate) else { return }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || BarTemplate.hasPlaceholder(trimmed) else {
            let alert = NSAlert()
            alert.messageText = "模板里没有占位符"
            alert.informativeText = BarTemplate.help
            alert.addButton(withTitle: "好")
            configureModalAlert(alert, hideIcon: true)
            alert.window.makeKeyAndOrderFront(nil)
            alert.runModal()
            return
        }
        cfg.barTemplate = trimmed.isEmpty ? "" : input
        cfg.write()
        renderTitle()
    }

    @objc private func setBarFontSize(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double, v == 0 || (8...20).contains(v) else { return }
        cfg.barFontSize = v
        cfg.write()
        removeBarLinesLabel()   // 字号进列缓存，先清掉再重建
        renderTitle()
    }

    @objc private func setBarSpacing(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? Double, (0...20).contains(v) else { return }
        cfg.barSpacing = v
        cfg.write()
        renderTitle()
    }

    @objc private func setBarSeparator(_ sender: NSMenuItem) {
        guard let v = sender.representedObject as? String else { return }
        cfg.barSeparator = v
        cfg.write()
        renderTitle()
    }

    @objc private func editBarSeparator(_ sender: NSMenuItem) {
        guard let input = promptText(title: "自定义分隔符",
                                     message: "状态栏里各只股票之间的分隔符，例如「 | 」「 · 」，留空则紧贴。多行模式里非空白分隔符会画成竖线列。",
                                     value: cfg.barSeparator) else { return }
        guard input.count <= 8 else { return }
        cfg.barSeparator = input
        cfg.write()
        renderTitle()
    }

    // MARK: 状态栏轮播

    private func rebuildRotateTimer() {
        rotateTimer?.invalidate()
        rotateTimer = nil
        guard cfg.barRotate > 0 else { return }
        rotateTimer = makeCommonTimer(interval: cfg.barRotate, repeats: true) { [weak self] in
            guard let self else { return }
            self.rotateIndex += 1
            self.renderTitle(animated: true)
        }
    }

    @objc private func reloadConfig(_ sender: NSMenuItem) {
        reloadConfigFromDisk(nil)
    }

    /// 重新读盘并让所有已打开的窗口同步到新配置（菜单项与文件热重载共用）
    /// - Parameter parsed: 文件监听已解析好的配置；nil 表示菜单手动触发，走 Config.load()
    private func reloadConfigFromDisk(_ parsed: Config?) {
        cfg = parsed ?? Config.load()
        DoNotDisturb.update(from: cfg)
        AppAppearanceState.shared.bgOpacity = cfg.bgOpacity
        AppAppearanceState.shared.monoMode = cfg.monoMode
        applyAppearance()
        quotes.removeAll()
        lastUpdate = nil
        failureStreak = 0
        quotesFromCache = false
        clearQuoteCache()
        remindedStateReset()
        lastPrices.removeAll()
        rebuildSummaryTimer()
        rotateIndex = 0
        rebuildRotateTimer()
        ensureNotificationPermission()
        settingsWC?.reloadFromConfig()
        manageWC?.reloadFromConfig()
        detailWC?.updateIfVisible()
        boardDetailWC?.refreshActionState()
        restorePinnedIfNeeded()   // 外部改 pinnedStocks 也立刻增删钉窗
        renderTitle()
        if quotePopover.isShown { rebuildQuotePanel() }
        refresh(force: true)
    }

    // MARK: 点击别处自动收起面板

    /// 面板是 semitransient 的，点自己其它窗口（管理窗口、详情浮窗、钉窗）不会关。
    /// 这里补两层兜底：
    /// 1) 本地事件监听——点进去的窗口不是面板自己（也不是状态栏按钮、不是弹出菜单）就收起；
    /// 2) 应用失活（点到别的 App / 桌面 / 其它菜单栏图标）时也收起。
    private func installOutsideClickDismiss() {
        guard outsideClickMonitor == nil else { return }
        outsideClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, self.quotePopover.isShown, !self.styleMenuOpen else { return event }
            guard let window = event.window else { return event }
            if window === self.quotePopover.contentViewController?.view.window { return event }   // 面板内部
            if window === self.statusItem.button?.window { return event }                        // 状态栏按钮
            let className = NSStringFromClass(type(of: window))
            if className.contains("Menu") || className.contains("Popover") { return event }       // 各种弹出菜单
            self.closeMenu()      // 我们自己的其它窗口（管理/详情/钉窗等）
            return event
        }
    }

    @objc private func appResignedActive() {
        guard quotePopover.isShown, !styleMenuOpen else { return }
        closeMenu()
    }

    /// 应用处于前台（状态栏面板 / 管理窗口打开）时提供 ⌘F / ⌘E 入口。
    /// 这里不是全局热键，不抢占浏览器等其它 App 的快捷键。
    private func installCommandHotkeys() {
        guard commandHotkeyMonitor == nil else { return }
        commandHotkeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let modifiers = event.modifierFlags.intersection([.command, .option, .shift, .control])
            guard modifiers == .command else { return event }
            switch event.keyCode {
            case UInt16(kVK_ANSI_F):
                self.showSearch(event)
                return nil
            case UInt16(kVK_ANSI_E):
                self.showManage(event)
                return nil
            default:
                return event
            }
        }
    }

    /// 统一打开管理窗口：☰ 聚焦右侧自选列表，🔍 聚焦左侧搜索添加区。
    private func openManageWindow(focusingSearch: Bool) {
        closeMenu()
        if manageWC == nil { manageWC = ManageWindowController(appDelegate: self) }
        if focusingSearch {
            manageWC?.showSearchPane()
        } else {
            manageWC?.showWindow(nil)
        }
    }

    @objc private func showManage(_ sender: Any) {
        openManageWindow(focusingSearch: false)
    }

    @objc func showSearch(_ sender: Any) {
        openManageWindow(focusingSearch: true)
    }

    // MARK: 管理窗口数据接口

    func manageStocks() -> [Stock] { cfg.stocks }

    func manageAddStock(_ stock: Stock) {
        cfg.stocks.append(stock)
        cfg.write()
        refresh()
    }

    func manageBarSet() -> Set<String> { Set(cfg.bar) }

    // 管理窗口的分组操作（窗口里的下拉与按钮调用）
    func manageGroupNames() -> [String] { cfg.groups.map(\.name) }

    func manageActiveGroupName() -> String { cfg.activeGroup.name }

    func manageSelectGroup(_ name: String) {
        guard name != cfg.activeGroup.name,
              cfg.groups.contains(where: { $0.name == name }) else { return }
        cfg.activeGroupName = name
        afterGroupChange()
    }

    func manageNewGroup() { newGroup(NSMenuItem()) }
    func manageRenameGroup() { renameActiveGroup(NSMenuItem()) }
    func manageDeleteGroup() { deleteActiveGroup(NSMenuItem()) }

    func manageApply(stocks: [Stock], bar: Set<String>) {
        cfg.stocks = stocks
        cfg.bar = stocks.map(\.code).filter { bar.contains($0) }   // bar 里存代码，别名重名不会串台
        cfg.write()
        renderTitle()
    }

    /// 管理窗口的实时行情富文本：价格 + 涨跌额 + 涨跌幅（着色）
    func manageQuoteText(_ code: String) -> NSAttributedString? {
        guard let q = quotes[code] else { return nil }
        let s = NSMutableAttributedString()
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular),
        ]
        s.append(NSAttributedString(string: fmtN(q.price, code: code), attributes: numAttrs))
        s.append(NSAttributedString(string: "  \(chgText(q)) \(pctText(q))", attributes:
            numAttrs.merging([.foregroundColor: pctColor(q)]) { _, new in new }))
        return s
    }

    // MARK: 详情浮窗/格式化公开接口

    func currentQuote(_ code: String) -> Quote? { quotes[code] }
    func fmtPublic(_ v: Double) -> String { fmt(v) }
    func fmtPublic(_ v: Double, code: String) -> String { fmtN(v, code: code) }
    func pctTextPublic(_ q: Quote) -> String { pctText(q) }
    func chgTextPublic(_ q: Quote) -> String { chgText(q) }
    func pctColorPublic(_ q: Quote) -> NSColor { pctColor(q) }
    func upColorPublic() -> NSColor {
        if cfg.monoMode { return .labelColor }
        return cfg.upIsRed ? .systemRed : .systemGreen
    }
    func downColorPublic() -> NSColor {
        if cfg.monoMode { return .secondaryLabelColor }
        return cfg.upIsRed ? .systemGreen : .systemRed
    }
    func openXueqiuPage(_ code: String) { openURL(quotePageURL(code)) }

    func stockHoldingDetailPublic(_ code: String) -> (shares: Double, cost: Double?, alertPrice: Double?)? {
        let shares = cfg.holdings[code] ?? 0
        let cost = cfg.costs[code]
        let alertPrice = cfg.alertPrices[code]
        guard shares > 0 || (alertPrice ?? 0) > 0 else { return nil }
        return (shares, cost, alertPrice)
    }

    func openDetail(_ stock: Stock) {
        if detailWC == nil { detailWC = DetailWindowController(appDelegate: self) }
        detailWC?.show(stock: stock)
    }

    /// 详情页上下只切换顺序（与下拉面板当前排序一致）
    func detailNavStocks() -> [Stock] { sortedForMenu(cfg.stocks) }

    /// 记录/更新下拉列表迷你分时曲线缓存（详情页拉到分时后也可直接复用）
    func recordSparkline(code: String, points: [MinutePoint], prevClose: Double) {
        guard !code.hasPrefix("jj"), points.count >= 2 else { return }
        let prices = downsamplePrices(points.map(\.price), maxCount: 48)
        sparklineCache[code] = (Date(), prices, prevClose)
    }

    private func downsamplePrices(_ raw: [Double], maxCount: Int) -> [Double] {
        guard raw.count > maxCount, maxCount >= 2 else { return raw }
        let step = Double(raw.count - 1) / Double(maxCount - 1)
        return (0..<maxCount).map { i in
            let idx = min(raw.count - 1, max(0, Int(round(Double(i) * step))))
            return raw[idx]
        }
    }

    private func refreshSparklinesIfNeeded(for stocks: [Stock]) {
        let ttl: TimeInterval = Self.isTradingTime() ? 60 : 600
        let now = Date()
        for s in stocks where !s.code.hasPrefix("jj") {
            if sparklineInFlight.contains(s.code) { continue }
            if let cached = sparklineCache[s.code], now.timeIntervalSince(cached.at) < ttl { continue }
            sparklineInFlight.insert(s.code)
            let code = s.code
            MinuteChart.fetch(code: code) { [weak self] pts in
                guard let self else { return }
                self.sparklineInFlight.remove(code)
                guard pts.count >= 2 else { return }
                let prev = self.quotes[code]?.prevClose ?? 0
                self.sparklineCache[code] = (Date(), self.downsamplePrices(pts.map(\.price), maxCount: 48), prev)
                guard self.quotePopover.isShown, self.cfg.showSparkline, !self.styleMenuOpen else { return }
                self.sparklineRebuildItem?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.quotePopover.isShown, self.cfg.showSparkline, !self.styleMenuOpen else { return }
                    self.rebuildQuotePanel()
                }
                self.sparklineRebuildItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
            }
        }
    }

    // MARK: 桌面钉窗

    /// 看板/搜索窗口用：当前分组名、是否已钉、直接把标的加进当前分组
    func currentGroupName() -> String { cfg.activeGroup.name }

    func isPinned(_ code: String) -> Bool { cfg.pinnedStocks.contains(code) }

    /// 当前分组里是不是已经有这只（板块详情窗的「加入自选」按钮要据此置灰）
    func isStockAdded(_ code: String) -> Bool { cfg.stocks.contains { $0.code == code } }

    func addStockFromBoard(_ stock: Stock) {
        guard !cfg.stocks.contains(where: { $0.code == stock.code }) else {
            NSLog("gupiao: %@ 已在当前分组里", stock.alias)
            return
        }
        cfg.stocks.append(stock)
        cfg.write()
        refresh(force: true)
        manageWC?.reloadFromConfig()
        detailWC?.updateIfVisible()
        boardDetailWC?.refreshActionState()
        NSLog("gupiao: 已加入 %@（%@）到分组「%@」", stock.alias, stock.code, cfg.activeGroup.name)
    }

    /// 顶部大盘条等独立视图取涨跌配色用（Config 是值类型，视图拿不到实例）
    static var sharedUpDownColors: (NSColor, NSColor) = (.systemRed, .systemGreen)

    private func syncSharedColors() {
        Self.sharedUpDownColors = (upColorPublic(), downColorPublic())
    }

    /// 钉在桌面（可以钉多只；再点一次同一只是取消）
    func togglePin(_ stock: Stock) {
        if cfg.pinnedStocks.contains(stock.code) {
            unpin(stock.code)
            return
        }
        cfg.pinnedStocks.append(stock.code)
        cfg.write()
        showHUD(for: stock, cascadeIndex: hudWCs.count)
        detailWC?.updateIfVisible()
        boardDetailWC?.refreshActionState()
    }

    func unpin(_ code: String) {
        cfg.pinnedStocks.removeAll { $0 == code }
        cfg.write()
        if let hud = hudWCs.removeValue(forKey: code) {
            hud.setHidden(true)
            hud.close()
        }
        detailWC?.updateIfVisible()
        boardDetailWC?.refreshActionState()
    }

    private func showHUD(for stock: Stock, cascadeIndex: Int) {
        let hud = hudWCs[stock.code] ?? DesktopHUDController(appDelegate: self)
        hudWCs[stock.code] = hud
        hud.show(stock: stock, quote: quotes[stock.code], cascadeIndex: cascadeIndex)
        hud.setHidden(quiet)
    }

    /// 让钉窗与 cfg.pinnedStocks 一致：启动时恢复，配置热重载时同步增删
    /// （钉住的票即使不在任何自选分组里也照常更新）
    func restorePinnedIfNeeded() {
        for code in Array(hudWCs.keys) where !cfg.pinnedStocks.contains(code) {
            if let hud = hudWCs.removeValue(forKey: code) {
                hud.setHidden(true)
                hud.close()
            }
        }
        for (index, code) in cfg.pinnedStocks.enumerated() {
            let stock = cfg.anyStock(code: code) ?? aliasOnly(code)
            showHUD(for: stock, cascadeIndex: index)
        }
    }

    /// 代码不在任何自选分组里时的兜底（用代码当别名）
    private func aliasOnly(_ code: String) -> Stock {
        Stock(code: code, alias: code.count > 2 ? String(code.dropFirst(2)) : code)
    }

    // MARK: 持仓/到价提醒管理接口（管理窗口调用）

    func manageSetHolding(code: String, shares: Double) {
        if shares > 0 { cfg.holdings[code] = shares } else { cfg.holdings.removeValue(forKey: code) }
        cfg.write()
    }

    func manageSetCost(code: String, cost: Double) {
        if cost > 0 { cfg.costs[code] = cost } else { cfg.costs.removeValue(forKey: code) }
        cfg.write()
    }

    func manageSetAlertPrice(code: String, price: Double) {
        if price > 0 { cfg.alertPrices[code] = price } else { cfg.alertPrices.removeValue(forKey: code) }
        cfg.write()
        ensureNotificationPermission()
        remindedStateReset()
    }

    func manageSetAlertPriceLow(code: String, price: Double) {
        if price > 0 { cfg.alertPriceLows[code] = price } else { cfg.alertPriceLows.removeValue(forKey: code) }
        cfg.write()
        ensureNotificationPermission()
        remindedStateReset()
    }

    /// 只要用到通知（涨跌幅提醒 / 到价提醒 / 收盘汇总）就申请授权；以前只看 alertPct，
    /// 只用「提醒价」的用户从没申请过权限，通知全被系统静默丢弃
    func ensureNotificationPermission() {
        guard cfg.alertPct > 0 || !cfg.alertPrices.isEmpty || !cfg.alertPriceLows.isEmpty
                || cfg.alertSpeedPct > 0 || cfg.alertVolRatio > 0 || cfg.alertSessionBell
                || !cfg.dailySummary.isEmpty else { return }
        AlertCenter.shared.requestAndSetDelegate()
    }

    func manageHolding(code: String) -> Double { cfg.holdings[code] ?? 0 }
    func manageCost(code: String) -> Double { cfg.costs[code] ?? 0 }
    func manageAlertPrice(code: String) -> Double { cfg.alertPrices[code] ?? 0 }
    func manageAlertPriceLow(code: String) -> Double { cfg.alertPriceLows[code] ?? 0 }
    func manageNote(code: String) -> String { cfg.notes[code] ?? "" }

    func manageSetNote(code: String, note: String) {
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            cfg.notes.removeValue(forKey: code)
        } else {
            cfg.notes[code] = trimmed
        }
        cfg.write()
        detailWC?.updateIfVisible()
        if let hud = hudWCs[code] { hud.refresh(quotes: quotes) }
        manageWC?.refreshQuotes()
        if quotePopover.isShown { rebuildQuotePanel() }
    }

    /// 浮窗/列表右键菜单共用的备注编辑弹窗（留空确定即清除备注）
    func promptEditNote(for stock: Stock) {
        let current = manageNote(code: stock.code)
        let prev = styleMenuOpen
        styleMenuOpen = true
        let result = promptText(
            title: current.isEmpty ? "添加备注 · \(stock.alias)" : "编辑备注 · \(stock.alias)",
            message: "记录交易计划或提醒（如：跌破 1280 止损）；留空点确定可清除备注。",
            value: current
        )
        styleMenuOpen = prev
        guard let input = result else { return }
        manageSetNote(code: stock.code, note: input)
    }

    /// 批量粘贴代码添加弹窗（支持空格/逗号/分号/换行分隔）
    func promptBatchCodes() -> String? {
        let alert = NSAlert()
        alert.messageText = "批量添加自选股"
        alert.informativeText = "粘贴股票代码（支持空格、逗号或换行分隔，如：600519 00700 AAPL）："
        alert.addButton(withTitle: "验证并添加")
        alert.addButton(withTitle: "取消")
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 320, height: 84))
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 320, height: 84))
        textView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        textView.isRichText = false
        scroll.documentView = textView
        alert.accessoryView = scroll
        alert.window.initialFirstResponder = textView
        guard presentModalAlert(alert) == .alertFirstButtonReturn else { return nil }
        return textView.string
    }

    /// 跨分组移动股票
    func manageMoveStock(_ stock: Stock, toGroup targetName: String) {
        guard targetName != cfg.activeGroup.name,
              let targetIdx = cfg.groups.firstIndex(where: { $0.name == targetName }) else { return }
        let wasInBar = cfg.bar.contains(stock.code)
        cfg.stocks.removeAll { $0.code == stock.code }
        cfg.bar.removeAll { $0 == stock.code }
        if !cfg.groups[targetIdx].stocks.contains(where: { $0.code == stock.code }) {
            cfg.groups[targetIdx].stocks.append(stock)
            if wasInBar && !cfg.groups[targetIdx].bar.contains(stock.code) {
                cfg.groups[targetIdx].bar.append(stock.code)
            }
        }
        cfg.write()
        renderTitle()
        if quotePopover.isShown { rebuildQuotePanel() }
    }

    /// 跨分组复制股票（返回是否实际添加）
    @discardableResult
    func manageCopyStock(_ stock: Stock, toGroup targetName: String) -> Bool {
        guard let targetIdx = cfg.groups.firstIndex(where: { $0.name == targetName }),
              !cfg.groups[targetIdx].stocks.contains(where: { $0.code == stock.code }) else { return false }
        cfg.groups[targetIdx].stocks.append(stock)
        cfg.write()
        return true
    }

    // MARK: 设置页：老板模式文字 / 热键 / 详情窗显隐

    func settingsSetQuietTitle(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "🐟" {
            cfg.quietTitle = ""
            if cfg.quietIcon == "text" { cfg.quietIcon = "fish" }
        } else {
            cfg.quietTitle = trimmed
            cfg.quietIcon = "text"
        }
        cfg.write()
        renderTitle()
    }

    func settingsSetBossHotkey(_ value: String) {
        guard ["⌥H", "⌥G", "none"].contains(value) else { return }
        cfg.bossHotkey = value
        cfg.write()
        registerBossHotkey()
    }

    func settingsSetPanelHotkey(_ value: String) {
        guard ["⌥S", "⌥D", "⌥Q", "none"].contains(value) else { return }
        cfg.panelHotkey = value
        cfg.write()
        registerBossHotkey()
    }

    func settingsSetAlertPct(_ value: Double) {
        guard value >= 0, value <= 50 else { return }
        cfg.alertPct = value
        cfg.write()
        ensureNotificationPermission()
        remindedStateReset()
    }

    func settingsSetAlertMode(_ value: String) {
        guard ["cross", "every", "once"].contains(value) else { return }
        cfg.alertMode = value
        cfg.write()
        remindedStateReset()
    }

    func settingsSetAlertCooldown(_ value: Double) {
        guard value >= 30, value <= 86400 else { return }
        cfg.alertCooldown = value
        cfg.write()
    }

    func settingsSetAlertSpeedPct(_ value: Double) {
        guard value >= 0, value <= 30 else { return }
        cfg.alertSpeedPct = value
        cfg.write()
        ensureNotificationPermission()
    }

    func settingsSetAlertVolRatio(_ value: Double) {
        guard value >= 0, value <= 50 else { return }
        cfg.alertVolRatio = value
        cfg.write()
        ensureNotificationPermission()
    }

    func settingsSetAlertSessionBell(_ enabled: Bool) {
        cfg.alertSessionBell = enabled
        cfg.write()
        ensureNotificationPermission()
    }

    func settingsSetDnd(start: String, end: String) {
        cfg.dndStart = start
        cfg.dndEnd = end
        cfg.write()
        DoNotDisturb.update(from: cfg)
    }

    func settingsSetDailySummary(_ value: String) {
        cfg.dailySummary = value
        cfg.write()
        ensureNotificationPermission()
        rebuildSummaryTimer()
    }

    func areDetailsHiddenByBoss() -> Bool { detailsHiddenByBoss }

    func toggleDetailWindowsHidden() {
        if !detailsHiddenByBoss {
            detailWasVisibleBeforeHide = detailWC?.window?.isVisible == true
            boardDetailWasVisibleBeforeHide = boardDetailWC?.window?.isVisible == true
            if detailWasVisibleBeforeHide { detailWC?.window?.orderOut(nil) }
            if boardDetailWasVisibleBeforeHide { boardDetailWC?.window?.orderOut(nil) }
            detailsHiddenByBoss = true
        } else {
            if detailWasVisibleBeforeHide { detailWC?.window?.makeKeyAndOrderFront(nil) }
            if boardDetailWasVisibleBeforeHide { boardDetailWC?.window?.makeKeyAndOrderFront(nil) }
            detailWasVisibleBeforeHide = false
            boardDetailWasVisibleBeforeHide = false
            detailsHiddenByBoss = false
        }
    }

    // MARK: 桌面小胶囊一键对齐排列

    func alignAllHUDs(mode: HUDAlignMode) {
        let ordered = cfg.pinnedStocks.compactMap { hudWCs[$0] }
        let list = ordered.isEmpty ? Array(hudWCs.values) : ordered
        guard let vf = NSScreen.main?.visibleFrame, !list.isEmpty else { return }
        let margin: CGFloat = 12
        let gap: CGFloat = 8
        switch mode {
        case .rightColumn:
            var y = vf.minY + margin
            for hud in list {
                guard let win = hud.window else { continue }
                let sz = win.frame.size
                win.setFrameOrigin(NSPoint(x: vf.maxX - margin - sz.width, y: y))
                y += sz.height + gap
            }
        case .leftColumn:
            var y = vf.minY + margin
            for hud in list {
                guard let win = hud.window else { continue }
                let sz = win.frame.size
                win.setFrameOrigin(NSPoint(x: vf.minX + margin, y: y))
                y += sz.height + gap
            }
        case .topRow:
            var x = vf.maxX - margin
            for hud in list {
                guard let win = hud.window else { continue }
                let sz = win.frame.size
                x -= sz.width
                win.setFrameOrigin(NSPoint(x: x, y: vf.maxY - margin - sz.height))
                x -= gap
            }
        case .bottomRow:
            var x = vf.maxX - margin
            for hud in list {
                guard let win = hud.window else { continue }
                let sz = win.frame.size
                x -= sz.width
                win.setFrameOrigin(NSPoint(x: x, y: vf.minY + margin))
                x -= gap
            }
        }
    }

    // MARK: 每日盈亏曲线窗口与快照

    func openPnLHistory() {
        if pnlWC == nil { pnlWC = PnLHistoryWindowController(appDelegate: self) }
        recordPnLSnapshotIfNeeded()
        pnlWC?.show(items: pnlHistory.items, holdings: buildHoldingContributions())
    }

    private func buildHoldingContributions() -> [HoldingContribution] {
        let held = cfg.holdings.filter { $0.value > 0 }
        guard !held.isEmpty else { return [] }
        var totalMarketValue = 0.0
        var rows: [HoldingContribution] = []
        for (code, shares) in held {
            guard let q = quotes[code], q.price > 0 else { continue }
            let marketValue = q.price * shares
            totalMarketValue += marketValue
            let todayPL = q.prevClose > 0 ? (q.price - q.prevClose) * shares : 0
            let todayPct = q.prevClose > 0 ? (q.price / q.prevClose - 1) * 100 : 0
            let cost = cfg.costs[code]
            let totalPL: Double? = (cost != nil && cost! > 0) ? (q.price - cost!) * shares : nil
            let totalPct: Double? = (cost != nil && cost! > 0) ? (q.price / cost! - 1) * 100 : nil
            let stock = cfg.anyStock(code: code) ?? aliasOnly(code)
            rows.append(HoldingContribution(
                code: code,
                alias: stock.alias,
                shares: shares,
                marketValue: marketValue,
                weightPct: 0,
                todayPL: todayPL,
                todayPct: todayPct,
                totalPL: totalPL,
                totalPct: totalPct
            ))
        }
        if totalMarketValue > 0 {
            for i in rows.indices {
                rows[i].weightPct = rows[i].marketValue / totalMarketValue * 100
            }
        }
        return rows.sorted { $0.marketValue > $1.marketValue }
    }

    private func recordPnLSnapshotIfNeeded() {
        let held = cfg.holdings.filter { $0.value > 0 }
        guard !held.isEmpty else { return }
        var total = 0.0, base = 0.0, invested = 0.0, posValue = 0.0, hasCost = false
        for (code, shares) in held {
            guard let q = quotes[code], q.prevClose > 0 else { continue }
            total += (q.price - q.prevClose) * shares
            base += q.prevClose * shares
            posValue += q.price * shares
            if let cost = cfg.costs[code], cost > 0 {
                invested += cost * shares
                hasCost = true
            }
        }
        guard base > 0 else { return }
        let totalPL: Double? = (hasCost && invested > 0) ? (posValue - invested) : nil
        let totalPct: Double? = (hasCost && invested > 0) ? ((posValue - invested) / invested * 100) : nil
        pnlHistory.record(todayPL: total, todayPct: total / base * 100, totalPL: totalPL, totalPct: totalPct)
        pnlWC?.refreshIfVisible(items: pnlHistory.items, holdings: buildHoldingContributions())
    }

    // MARK: 全局老板键 / 唤出面板热键（Carbon 热键，无需辅助功能权限）

    private func registerBossHotkey() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        if let ref = panelHotKeyRef { UnregisterEventHotKey(ref); panelHotKeyRef = nil }
        if !hotKeyHandlerInstalled {
            hotKeyHandlerInstalled = true
            var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
                guard let event else { return noErr }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                                               EventParamType(typeEventHotKeyID), nil,
                                               MemoryLayout<EventHotKeyID>.size, nil, &hotKeyID)
                guard status == noErr else { return noErr }
                DispatchQueue.main.async {
                    guard let ad = NSApp.delegate as? AppDelegate else { return }
                    if hotKeyID.id == 1 { ad.toggleQuietFromHotkey() }
                    else if hotKeyID.id == 2 { ad.toggleQuotePanelFromHotkey() }
                }
                return noErr
            }, 1, &eventType, nil, nil)
        }
        if cfg.bossHotkey != "none" {
            let key = cfg.bossHotkey == "⌥G" ? kVK_ANSI_G : kVK_ANSI_H
            let hotKeyID = EventHotKeyID(signature: OSType(0x4750_4B49), id: 1)   // 'GPKI'
            RegisterEventHotKey(UInt32(key), UInt32(optionKey), hotKeyID, GetApplicationEventTarget(), 0, &hotKeyRef)
        }
        if cfg.panelHotkey != "none" {
            let key: Int
            switch cfg.panelHotkey {
            case "⌥D": key = kVK_ANSI_D
            case "⌥Q": key = kVK_ANSI_Q
            default: key = kVK_ANSI_S
            }
            let panelID = EventHotKeyID(signature: OSType(0x4750_4B49), id: 2)
            RegisterEventHotKey(UInt32(key), UInt32(optionKey), panelID, GetApplicationEventTarget(), 0, &panelHotKeyRef)
        }
    }

    @objc private func toggleQuietFromHotkey() { quiet.toggle() }
    @objc private func toggleQuotePanelFromHotkey() { toggleQuotePanel(self) }

    // MARK: 提醒（涨跌幅 / 到价 / 收盘汇总）

    /// 统一入口：三种提醒方式（cross 穿越一次 / every 持续重复 / once 每次启动仅一次）+ 免打扰
    private func checkAlerts() {
        let now = Date()
        checkPriceAlerts(now: now)
        checkPctAlerts(now: now)
        checkAnomalyAlerts(now: now)
        checkSessionBells(now: now)
    }

    private func checkPriceAlerts(now: Date) {
        let targets: [(code: String, threshold: Double, keyPrefix: String, label: String)] =
            cfg.alertPrices.filter { $0.value > 0 }.map { ($0.key, $0.value, "price", "止盈") }
            + cfg.alertPriceLows.filter { $0.value > 0 }.map { ($0.key, $0.value, "priceLow", "止损") }
        for target in targets {
            let code = target.code
            let threshold = target.threshold
            guard let q = quotes[code] else { continue }
            guard let last = lastPrices[code] else {
                // 仅钉桌面、不在自选分组的标的也需要记录首次基准价
                lastPrices[code] = q.price
                continue
            }
            let crossedUp = last < threshold && q.price >= threshold
            let crossedDown = last > threshold && q.price <= threshold
            let key = "\(target.keyPrefix):\(code)"
            if crossedUp { activePriceSides[key] = true }
            if crossedDown { activePriceSides[key] = false }
            switch cfg.alertMode {
            case "every":
                guard let isAbove = activePriceSides[key],
                      isAbove ? q.price >= threshold : q.price <= threshold,
                      alertAllowed(key, now: now) else { continue }
                postPriceAlert(code: code, q: q, threshold: threshold, up: isAbove, tag: target.label)
            case "once":
                guard (crossedUp || crossedDown), !alertedOnce.contains(key) else { continue }
                alertedOnce.insert(key)
                postPriceAlert(code: code, q: q, threshold: threshold, up: crossedUp, tag: target.label)
            default:   // cross
                guard crossedUp || crossedDown else { continue }
                postPriceAlert(code: code, q: q, threshold: threshold, up: crossedUp, tag: target.label)
            }
        }
        for target in targets {
            if let q = quotes[target.code] { lastPrices[target.code] = q.price }
        }
    }

    private func checkAnomalyAlerts(now: Date) {
        guard Self.isTradingTime(now), (cfg.alertSpeedPct > 0 || cfg.alertVolRatio > 0) else { return }
        let dayKey = DoNotDisturb.beijingDayKey(now)
        var seen = Set<String>()
        var allStocks: [Stock] = []
        for g in cfg.groups {
            for s in g.stocks where seen.insert(s.code).inserted { allStocks.append(s) }
        }
        for s in allStocks {
            guard let q = quotes[s.code], q.price > 0 else { continue }
            let note = cfg.notes[s.code] ?? ""
            let noteSuffix = note.isEmpty ? "" : " · 备注：\(note)"
            if cfg.alertSpeedPct > 0 {
                var hist = priceHistory5m[s.code] ?? []
                hist.append((now, q.price))
                hist = hist.filter { now.timeIntervalSince($0.at) <= 300 }
                priceHistory5m[s.code] = hist
                if let base = hist.first, base.price > 0, now.timeIntervalSince(base.at) >= 30 {
                    let deltaPct = (q.price / base.price - 1) * 100
                    if abs(deltaPct) >= cfg.alertSpeedPct, alertAllowed("speed:\(s.code)", now: now) {
                        let dir = deltaPct > 0 ? "急拉" : "急跌"
                        AlertCenter.post(
                            title: "\(deltaPct > 0 ? "🚀" : "⚡️") \(s.alias) \(dir) \(String(format: "%+.2f%%", deltaPct))",
                            body: "5 分钟内从 \(fmt(base.price)) 至 \(fmt(q.price))\(noteSuffix)",
                            id: "speed-\(s.code)-\(Int(now.timeIntervalSince1970))"
                        )
                    }
                }
            }
            if cfg.alertVolRatio > 0, let vr = q.volumeRatio, vr >= cfg.alertVolRatio,
               volRatioAlertedDay[s.code] != dayKey {
                volRatioAlertedDay[s.code] = dayKey
                AlertCenter.post(
                    title: "🔥 \(s.alias) 放量异动（量比 \(String(format: "%.2f", vr))）",
                    body: "现价 \(fmt(q.price))（\(pctText(q))）\(noteSuffix)",
                    id: "vol-\(s.code)-\(dayKey)"
                )
            }
        }
    }

    private func checkSessionBells(now: Date) {
        guard cfg.alertSessionBell, AShareCalendar.isTradingDay(now) else { return }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let c = cal.dateComponents([.hour, .minute], from: now)
        guard let h = c.hour, let m = c.minute else { return }
        let t = h * 60 + m
        let dayKey = DoNotDisturb.beijingDayKey(now)
        let event: (id: String, title: String, body: String)?
        if t == 9 * 60 + 30 {
            event = ("open", "🔔 A 股已开盘", "早盘交易开始（09:30–11:30）")
        } else if t == 11 * 60 + 30 {
            event = ("lunch", "🍱 A 股午间休市", "早盘结束，13:00 恢复交易")
        } else if t == 15 * 60 {
            event = ("close", "🔕 A 股已收盘", "今日交易结束（15:00）")
        } else {
            event = nil
        }
        guard let event else { return }
        let key = "\(dayKey)-\(event.id)"
        guard sessionBellSentKey != key else { return }
        sessionBellSentKey = key
        AlertCenter.post(title: event.title, body: event.body, id: "bell-\(key)")
    }

    private func checkPctAlerts(now: Date) {
        var allStocks: [Stock] = []
        var seenCodes = Set<String>()
        for g in cfg.groups {
            for s in g.stocks where seenCodes.insert(s.code).inserted { allStocks.append(s) }
        }
        for s in allStocks {
            guard let q = quotes[s.code] else { continue }
            lastPrices[s.code] = q.price
            guard cfg.alertPct > 0 else { continue }
            let key = s.code
            switch cfg.alertMode {
            case "every":
                guard abs(q.changePct) >= cfg.alertPct, alertAllowed("pct:\(key)", now: now) else { continue }
                postPctAlert(s, q)
            case "once":
                guard abs(q.changePct) >= cfg.alertPct, !alertedOnce.contains("pct:\(key)") else { continue }
                alertedOnce.insert("pct:\(key)")
                postPctAlert(s, q)
            default:   // cross：越过阈值提醒一次，回落到阈值内重新武装
                if q.changePct >= cfg.alertPct {
                    if alertedUp[key] != true {
                        alertedUp[key] = true
                        alertedDown[key] = false
                        postPctAlert(s, q)
                    }
                } else if q.changePct <= -cfg.alertPct {
                    if alertedDown[key] != true {
                        alertedDown[key] = true
                        alertedUp[key] = false
                        postPctAlert(s, q)
                    }
                } else {
                    alertedUp[key] = false
                    alertedDown[key] = false
                }
            }
        }
    }

    /// every 模式的冷却：同一只票同一类提醒，最短间隔 alertCooldown 秒
    private func alertAllowed(_ key: String, now: Date) -> Bool {
        if let last = lastAlertAt[key], now.timeIntervalSince(last) < max(cfg.alertCooldown, 30) { return false }
        lastAlertAt[key] = now
        return true
    }

    private func postPctAlert(_ s: Stock, _ q: Quote) {
        let modeNote: String
        if cfg.alertMode == "every" {
            let span = cfg.alertCooldown >= 60
                ? "\(Int(cfg.alertCooldown / 60)) 分钟"
                : "\(Int(cfg.alertCooldown)) 秒"
            modeNote = "（持续超过阈值，每 \(span)提醒一次）"
        } else {
            modeNote = ""
        }
        let note = cfg.notes[s.code] ?? ""
        let noteSuffix = note.isEmpty ? "" : " · 备注：\(note)"
        AlertCenter.post(title: "\(q.changePct > 0 ? "📈" : "📉") \(s.alias) \(pctText(q))",
                         body: "现价 \(fmt(q.price))，已达到涨跌幅阈值 ±\(String(format: "%.1f%%", cfg.alertPct))\(modeNote)\(noteSuffix)",
                         id: "alert-\(s.code)-\(Int(Date().timeIntervalSince1970))")
    }

    private func postPriceAlert(code: String, q: Quote, threshold: Double, up: Bool, tag: String = "到价") {
        let s = cfg.anyStock(code: code) ?? aliasOnly(code)
        let note = cfg.notes[code] ?? ""
        let noteSuffix = note.isEmpty ? "" : " · 备注：\(note)"
        AlertCenter.post(title: "⏰ \(s.alias) 已触发\(tag)提醒",
                         body: "\(up ? "↑ 上穿" : "↓ 下穿") \(fmt(threshold))，现价 \(fmt(q.price))\(noteSuffix)",
                         id: "price-\(code)-\(Int(Date().timeIntervalSince1970))")
    }

    // MARK: 每日收盘汇总

    private func rebuildSummaryTimer() {
        summaryTimer?.invalidate()
        summaryTimer = nil
        guard !cfg.dailySummary.isEmpty else { return }
        checkDailySummary()   // 启动时就该补发今天漏掉的（比如 15:05 时没开机）
        summaryTimer = makeCommonTimer(interval: 60, repeats: true) { [weak self] in
            self?.checkDailySummary()
        }
    }

    /// 到达配置的收盘时间（北京时间）且今天还没发过，就推一条汇总
    private func checkDailySummary() {
        guard let target = DoNotDisturb.minutes(cfg.dailySummary) else { return }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let now = Date()
        guard AShareCalendar.isTradingDay(now) else { return }   // 周末及法定节假日不发
        let comps = cal.dateComponents([.hour, .minute, .weekday], from: now)
        let minutesNow = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        guard minutesNow >= target, minutesNow <= target + 60 else { return }             // 只在一个小时窗口内补发
        let dayKey = DoNotDisturb.beijingDayKey(now)
        guard UserDefaults.standard.string(forKey: "lastSummaryDay") != dayKey else { return }
        guard postDailySummary() else { return }   // 没有可用行情（或免打扰），下次检查再试
        UserDefaults.standard.set(dayKey, forKey: "lastSummaryDay")
    }

    @discardableResult
    private func postDailySummary() -> Bool {
        var total = 0.0, base = 0.0, missing = 0
        for (code, shares) in cfg.holdings where shares > 0 {
            if let q = quotes[code] {
                total += (q.price - q.prevClose) * shares
                base += q.prevClose * shares
            } else {
                missing += 1
            }
        }
        var parts: [String] = []
        if base > 0 {
            parts.append("持仓今日 \(String(format: "%+.0f", total)) 元（\(String(format: "%+.2f%%", total / base * 100))）")
        }
        var all: [(stock: Stock, quote: Quote)] = []
        var seen = Set<String>()
        for g in cfg.groups {
            for s in g.stocks where seen.insert(s.code).inserted {
                if let q = quotes[s.code] { all.append((s, q)) }
            }
        }
        if let best = all.max(by: { $0.quote.changePct < $1.quote.changePct }), best.quote.changePct > 0 {
            parts.append("领涨 \(best.stock.alias) \(pctTextOf(best.quote))")
        }
        if let worst = all.min(by: { $0.quote.changePct < $1.quote.changePct }), worst.quote.changePct < 0 {
            parts.append("领跌 \(worst.stock.alias) \(pctTextOf(worst.quote))")
        }
        guard base > 0 || !all.isEmpty else { return false }   // 一条行情都没有就别发通知
        if missing > 0 { parts.append("\(missing) 只行情缺失") }
        guard !parts.isEmpty else { return false }
        return AlertCenter.post(title: "📊 今日收盘汇总",
                                body: parts.joined(separator: " · "),
                                id: "summary-\(DoNotDisturb.beijingDayKey())")
    }

    @objc private func editConfig(_ sender: NSMenuItem) {
        NSWorkspace.shared.open(Config.url)
    }

    @objc private func openQuotePage(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { openURL(url) }
    }

    private func openURL(_ url: URL?) {
        if let url { NSWorkspace.shared.open(url) }
    }

    /// 行情页：A 股 SH600519 / 港股 00700 / 美股 AAPL 雪球，场外基金跳天天基金
    private func quotePageURL(_ code: String) -> URL? {
        var symbol = code
        if code.hasPrefix("jj") {
            return URL(string: "https://fund.eastmoney.com/\(code.dropFirst(2)).html")
        }
        if code.hasPrefix("sh") || code.hasPrefix("sz") {
            symbol = code.prefix(2).uppercased() + code.dropFirst(2)
        } else if code.hasPrefix("hk") || code.hasPrefix("us") {
            symbol = String(code.dropFirst(2))
        }
        return URL(string: "https://xueqiu.com/S/\(symbol)")
    }

    // MARK: 拉取与调度

    /// 拉行情：跨分组的全部代码，按批合并请求；失败按指数退避重试；结果落盘做启动缓存
    func refresh(force: Bool = false) {
        // 网络回调万一没回来（休眠唤醒、系统挂起），别让 fetching 永久卡住轮询链
        if fetching, let start = lastFetchStart, Date().timeIntervalSince(start) > 30 {
            NSLog("gupiao: 上一轮行情请求超过 30 秒未回调，重置后重新拉取")
            fetching = false
        }
        guard !fetching else { return }   // 正在请求：它的回调会负责排下一轮
        let codes = cfg.allCodes
        guard !codes.isEmpty else {
            renderTitle()
            if timer?.isValid != true { scheduleNext() }   // 配置热重载后能自己恢复轮询
            return
        }
        // 防抖只约束自动轮询（菜单反复开合），手动刷新（⌘R / 菜单补刷）一律真的去取
        if !force, let last = lastFetchStart, Date().timeIntervalSince(last) < 1 {
            // 单次定时器早退也要补排程，否则 repeats:false 的轮询链会断在这里；
            // 已有待触发的定时器就不动它，免得把下一次刷新越推越远
            if timer?.isValid != true { scheduleNext() }
            return
        }
        lastFetchStart = Date()
        fetching = true
        fetchQuotes(codes) { [weak self] parsed, success in
            guard let self else { return }
            self.fetching = false
            if getenv("GUPIAO_DEBUG") != nil {
                for (code, q) in parsed.sorted(by: { $0.key < $1.key }) {
                    NSLog("gupiao: %@ %.2f %+.2f%%", code, q.price, q.changePct)
                }
                NSLog("gupiao: 请求 \(codes.count) 只，返回 \(parsed.count) 只，\(success ? "成功" : "失败")")
            }
            let dataChanged: Bool
            if success {
                self.failureStreak = 0
                // 覆盖 self.quotes 之前先逐字段比对：接口返回一模一样时（休市、停牌、
                // 轮询间隔很短）没必要把状态栏与各窗口视图全部重建一遍
                dataChanged = self.quotesFromCache || parsed.contains { entry in
                    guard let old = self.quotes[entry.key] else { return true }
                    return !old.matches(entry.value)
                }
                for (code, q) in parsed {
                    self.quotes[code] = q
                    self.missingStreak[code] = 0
                }
                self.lastUpdate = Date()
                self.quotesFromCache = false
                self.saveQuoteCache()
            } else {
                dataChanged = true    // 失败要刷新菜单头的「获取失败，N 秒后重试」
                self.failureStreak = min(self.failureStreak + 1, 6)
                NSLog("gupiao: 获取行情失败（第 \(self.failureStreak) 次），稍后重试")
            }
            // 部分批次失败（或个别代码接口不认）：记下来短间隔补取，菜单头也能看出「谁没更新」。
            // 连续 3 次都拿不到的代码视为无效代码，不再为它缩短轮询间隔
            var stillMissing: [String] = []
            for code in codes where parsed[code] == nil {
                let streak = (self.missingStreak[code] ?? 0) + 1
                self.missingStreak[code] = streak
                if streak <= 3 { stillMissing.append(code) }
            }
            self.missingCodes = Set(stillMissing)
            if !stillMissing.isEmpty {
                NSLog("gupiao: %d 只行情未返回，稍后补取", stillMissing.count)
            }
            self.checkAlerts()
            self.recordPnLSnapshotIfNeeded()
            if dataChanged {
                self.renderTitle()
                self.manageWC?.refreshQuotes()
                self.detailWC?.updateIfVisible()
                self.settingsWC?.refreshPreview()
                for hud in self.hudWCs.values { hud.refresh(quotes: self.quotes) }
            } else if getenv("GUPIAO_DEBUG") != nil {
                NSLog("gupiao: 行情与上一轮完全相同，跳过重绘")
            }
            if getenv("GUPIAO_DEBUG") != nil {
                // 注意：NSLog 的首参是格式串，带「%」的模板/数值必须走 %@，否则会被当占位符截断
                NSLog("gupiao: 状态栏长度 %.0f · 字号 %.1f · 行数 %d · 模板「%@」· 分隔符「%@」",
                      self.statusItem.length, Double(self.barFontSize()), cfg.barRows,
                      self.cfg.barTemplate, self.cfg.barSeparator)
                if let cols = self.barCols {
                    NSLog("gupiao: 列数 %d · 分隔列 %d · 列宽 %@", cols.labels.count, cols.separators.count,
                          String(describing: cols.widths.map { $0.constant }))
                    NSLog("gupiao: 列内容 %@", String(describing: cols.labels.map {
                        $0.stringValue.replacingOccurrences(of: "\n", with: " ⏎ ")
                    }))
                } else if let button = self.statusItem.button {
                    NSLog("gupiao: 单行内容「%@」",
                          button.attributedTitle.string.replacingOccurrences(of: "\n", with: " ⏎ "))
                }
            }
            // 下拉面板的「更新时间 / 失败重试」始终要保持最新，不跟着 dataChanged 一起省
            if self.quotePopover.isShown { self.rebuildQuotePanel() }
            // 分时 / K 线 / 板块榜是独立数据源，各自有节流，保持原节奏
            self.detailWC?.refreshChartIfVisible()
            self.refreshBoardDetail()
            self.scheduleNext()
        }
    }

    /// 分批发请求（URL 过长会被网关截断，60 只一批），全部返回后合并回调（主线程）
    private func fetchQuotes(_ codes: [String], completion: @escaping ([String: Quote], Bool) -> Void) {
        let batchSize = 60
        let batches = stride(from: 0, to: codes.count, by: batchSize).map {
            Array(codes[$0..<min($0 + batchSize, codes.count)])
        }
        guard !batches.isEmpty else {
            completion([:], false)
            return
        }
        var merged: [String: Quote] = [:]
        var anySuccess = false
        var remaining = batches.count
        for batch in batches {
            guard let url = URL(string: "https://qt.gtimg.cn/q=" + batch.joined(separator: ",")) else {
                DispatchQueue.main.async {
                    remaining -= 1
                    if remaining <= 0 { completion(merged, anySuccess) }
                }
                continue
            }
            var req = URLRequest(url: url)
            req.cachePolicy = .reloadIgnoringLocalCacheData
            req.timeoutInterval = 10
            URLSession.shared.dataTask(with: req) { data, _, error in
                var parsed: [String: Quote] = [:]
                if let data, let text = Market.decode(data) { parsed = Market.parse(text) }
                if let error { NSLog("gupiao: 批次请求失败 \(error.localizedDescription)") }
                DispatchQueue.main.async {
                    if !parsed.isEmpty {
                        anySuccess = true
                        merged.merge(parsed) { _, new in new }
                    }
                    remaining -= 1
                    if remaining <= 0 { completion(merged, anySuccess) }
                }
            }.resume()
        }
    }

    private func scheduleNext() {
        timer?.invalidate()
        let iv: Double
        if failureStreak > 0 {
            // 指数退避：2 / 4 / 8 / 16 / 32 / 60 秒，成功一次即复位
            iv = min(pow(2, Double(failureStreak)), 60)
        } else if !missingCodes.isEmpty {
            // 缺了几只：20 秒内补一次，别等到下一个整轮询间隔
            iv = min(Self.isTradingTime() ? cfg.interval : max(cfg.interval * 5, 300), 20)
        } else {
            iv = Self.isTradingTime() ? cfg.interval : max(cfg.interval * 5, 300)
        }
        nextRetryInterval = iv
        timer = makeCommonTimer(interval: iv, repeats: false) { [weak self] in
            self?.refresh()
        }
    }

    // MARK: 行情磁盘缓存（重启后先把上次价格填上，避免状态栏空白一片）

    private func loadQuoteCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let quotesObj = obj["quotes"] as? [String: [String: Double]] else { return }
        // 太久以前的缓存（隔夜/跨天）不如不显示，免得看着像实时行情；先判过期再解析
        let updatedAt = (obj["updated"] as? Double).map { Date(timeIntervalSince1970: $0) }
        if let updatedAt, Date().timeIntervalSince(updatedAt) > 12 * 3600 {
            NSLog("gupiao: 本地缓存已过期（>12 小时），忽略")
            clearQuoteCache()
            return
        }
        let valid = Set(cfg.allCodes)
        var loaded: [String: Quote] = [:]
        for (code, v) in quotesObj where valid.contains(code) {
            guard let price = v["price"], price > 0, let prev = v["prev"], prev > 0 else { continue }
            loaded[code] = Quote(price: price, prevClose: prev,
                                 changePct: v["pct"] ?? ((price - prev) / prev * 100),
                                 high: v["high"] ?? 0, low: v["low"] ?? 0)
        }
        guard !loaded.isEmpty else { return }
        quotes = loaded
        if let updatedAt { lastUpdate = updatedAt }
        quotesFromCache = true
        NSLog("gupiao: 已从本地缓存载入 \(loaded.count) 只行情，等待刷新")
    }

    private func saveQuoteCache() {
        let now = Date()
        if let last = lastCacheWrite, now.timeIntervalSince(last) < 60 { return }   // 最多每分钟落盘一次
        lastCacheWrite = now
        let valid = Set(cfg.allCodes)
        var out: [String: [String: Double]] = [:]
        for (code, q) in quotes where valid.contains(code) {
            out[code] = ["price": q.price, "prev": q.prevClose, "pct": q.changePct,
                         "high": q.high, "low": q.low]
        }
        let obj: [String: Any] = ["updated": now.timeIntervalSince1970, "quotes": out]
        let url = Self.cacheURL
        guard let data = try? JSONSerialization.data(withJSONObject: obj) else { return }
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            // 和配置一样用原子写：后台写盘时正好退出/断电，不会留下截断的 cache.json
            try? data.write(to: url, options: [.atomic])
        }
    }

    private func clearQuoteCache() {
        try? FileManager.default.removeItem(at: Self.cacheURL)
    }

    /// A 股交易时段（北京时间，含集合竞价与午休边界余量）
    static func isTradingTime(_ date: Date = Date()) -> Bool {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
        guard AShareCalendar.isTradingDay(date), let h = c.hour, let m = c.minute else { return false }
        let t = h * 60 + m
        return (t >= 9 * 60 + 25 && t <= 11 * 60 + 35) || (t >= 12 * 60 + 55 && t <= 15 * 60 + 5)
    }

    /// 市场状态文案（菜单头展示用）
    static func marketStatus(_ date: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai") ?? .current
        if let holiday = AShareCalendar.holidayName(date) { return "休市·\(holiday)" }
        let c = cal.dateComponents([.weekday, .hour, .minute], from: date)
        guard let wd = c.weekday, wd != 1, wd != 7, let h = c.hour, let m = c.minute else { return "休市" }
        let t = h * 60 + m
        if t < 9 * 60 + 20 { return "未开盘" }
        if t < 11 * 60 + 30 { return "交易中" }
        if t < 13 * 60 { return "午间休市" }
        if t <= 15 * 60 { return "交易中" }
        return "已收盘"
    }

    // MARK: 格式化

    private func fmt(_ v: Double) -> String { fmtValue(v) }

    /// 基金净值用 4 位小数（如 2.9620），股票/指数仍 2 位
    private func fmtN(_ v: Double, code: String) -> String { fmtByCode(v, code: code) }

    private func pctText(_ q: Quote) -> String { pctTextOf(q) }

    private func pctColor(_ q: Quote) -> NSColor {
        if q.changePct > 0 { return upColorPublic() }
        if q.changePct < 0 { return downColorPublic() }
        return .secondaryLabelColor
    }

    /// 行情扩展字段一行：成交量/成交额/换手率/振幅/市盈率/市值/量比（接口没给的自动省略）
    func extraStatsText(_ q: Quote) -> String {
        var parts: [String] = []
        if let v = fmtVolumeOf(q) { parts.append("量 \(v)") }
        if let a = fmtAmountOf(q) { parts.append("额 \(a)") }
        if let t = fmtOptPct(q.turnoverPct) { parts.append("换手 \(t)") }
        if let a = fmtOptPct(q.amplitudePct) { parts.append("振幅 \(a)") }
        if let pe = fmtOptNum(q.pe) { parts.append("市盈 \(pe)") }
        if let cap = fmtCapOf(q.marketCap) { parts.append("市值 \(cap)") }
        if let r = fmtOptNum(q.volumeRatio) { parts.append("量比 \(r)") }
        return parts.joined(separator: "  ")
    }

    private func tooltipText() -> String {
        var lines: [String] = []
        for s in cfg.stocks {
            if let q = quotes[s.code] {
                lines.append("\(s.alias)  \(fmtN(q.price, code: s.code))  \(pctText(q))  最高 \(fmtN(q.high, code: s.code)) 最低 \(fmtN(q.low, code: s.code))")
                let extra = extraStatsText(q)
                if !extra.isEmpty { lines.append("    \(extra)") }
            }
        }
        if let t = lastUpdate { lines.append("更新于 \(timeFormatter.string(from: t))") }
        if quotesFromCache { lines.append("当前显示本地缓存，等待首次刷新") }
        if failureStreak > 0 { lines.append("行情获取失败（第 \(failureStreak) 次），\(Int(nextRetryInterval)) 秒后重试") }
        return lines.joined(separator: "\n")
    }
}
