import AppKit
import Carbon.HIToolbox
import SwiftUI

// MARK: - 个股详情浮窗

fileprivate final class DetailPageModel: ObservableObject {
    @Published var stock = Stock(code: "", alias: "")
    @Published var quote: Quote?
    @Published var selectedPeriodIndex = 0
    @Published var maPresetIndex = min(max(UserDefaults.standard.integer(forKey: "maPreset"), 0), DetailWindowController.maPresets.count - 1)
    @Published var minutePoints: [MinutePoint] = []
    @Published var klineBars: [KLine.Bar] = []
    @Published var hoveredMinute: MinutePoint?
    @Published var hoveredBar: KLine.Bar?
    @Published var periodItems: [DetailPeriodItem] = []
    @Published var high52: Double?
    @Published var low52: Double?
    @Published var industryBoards: [StockBoardRef] = []
    @Published var conceptBoards: [StockBoardRef] = []
    @Published var areaName: String?
    @Published var boardPcts: [String: Double] = [:]
    @Published var boardsExpanded = false
    @Published var isAdded = false
    @Published var isPinned = false
    @Published var holdingInfo: (shares: Double, cost: Double?, alertPrice: Double?)?
    @Published var note: String = ""
    @Published var editingNote = false
    @Published var noteDraft = ""
    @Published var navText: String?
    @Published var canStepStock = false
    @Published var upColor: NSColor = .systemRed
    @Published var downColor: NSColor = .systemGreen

    weak var controller: DetailWindowController?
    weak var appDelegate: AppDelegate?

    var isMinuteTab: Bool { selectedPeriodIndex == 0 }
    var currentPeriod: String { DetailWindowController.periods[selectedPeriodIndex] }
    var currentMaPeriods: [Int] {
        DetailWindowController.maPresets[min(max(maPresetIndex, 0), DetailWindowController.maPresets.count - 1)].periods
    }

    var marketTag: String {
        let code = stock.code
        if code.hasPrefix("sh000") || code.hasPrefix("sz399") { return "指数" }
        if code.hasPrefix("sh") { return "沪A" }
        if code.hasPrefix("sz") { return "深A" }
        if code.hasPrefix("hk") { return "港股" }
        if code.hasPrefix("us") { return "美股" }
        if code.hasPrefix("jj") { return "基金" }
        if code.hasPrefix("pt") { return "板块" }
        return "行情"
    }

    var hasOrderBook: Bool {
        guard let q = quote else { return false }
        return !(q.asks.isEmpty || q.bids.isEmpty) && (q.asks.contains { $0.price > 0 } || q.bids.contains { $0.price > 0 })
    }

    func selectPeriod(_ idx: Int) {
        controller?.selectPeriod(idx)
    }

    func selectMaPreset(_ idx: Int) {
        maPresetIndex = idx
        UserDefaults.standard.set(idx, forKey: "maPreset")
    }
}

private struct DetailTopBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct DetailContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
private struct DetailBottomBarHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

private struct DetailPageView: View {
    @ObservedObject var model: DetailPageModel
    @FocusState private var noteFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            topBar
                .background(GeometryReader { g in
                    Color.clear.preference(key: DetailTopBarHeightKey.self, value: g.size.height)
                })
            // 不用 .scrollIndicators(.hidden)：在当前 macOS 上它会把底层 NSScrollView 切到
            // legacy 滚动条样式（17pt 占位），溢出瞬间挤压宽度触发 FlowLayout 换行与高度震荡。
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    heroSection
                    noteSection
                    chartSection
                    metricsSection
                    if !model.periodItems.isEmpty {
                        periodSection
                    }
                    if !model.industryBoards.isEmpty || !model.conceptBoards.isEmpty {
                        boardsSection
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 12)
                .fixedSize(horizontal: false, vertical: true)   // 锁定自然高，避免被 ScrollView 拉伸导致高度自适应震荡
                .background(GeometryReader { g in
                    Color.clear.preference(key: DetailContentHeightKey.self, value: g.size.height)
                })
            }
            if model.canStepStock {
                bottomNavBar
                    .background(GeometryReader { g in
                        Color.clear.preference(key: DetailBottomBarHeightKey.self, value: g.size.height)
                    })
            } else {
                Color.clear
                    .frame(height: 0)
                    .preference(key: DetailBottomBarHeightKey.self, value: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .windowGlassSurface()
        .onPreferenceChange(DetailTopBarHeightKey.self) { h in model.controller?.noteTopBarHeight(h) }
        .onPreferenceChange(DetailContentHeightKey.self) { h in model.controller?.noteContentHeight(h) }
        .onPreferenceChange(DetailBottomBarHeightKey.self) { h in model.controller?.noteBottomBarHeight(h) }
    }

    // MARK: 底部快速切换栏（上一只 / 下一只）

    private var bottomNavBar: some View {
        HStack(spacing: 10) {
            Button {
                model.controller?.stepStock(-1)
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 9, weight: .semibold))
                    Text("上一只")
                        .font(.system(size: 10.5, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("上一只（↑ 或 ⌘[）")

            Spacer(minLength: 4)

            if let navText = model.navText {
                Text(navText)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Button {
                model.controller?.stepStock(1)
            } label: {
                HStack(spacing: 3) {
                    Text("下一只")
                        .font(.system(size: 10.5, weight: .medium))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .frame(height: 20)
                .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("下一只（↓ 或 ⌘]）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color(NSColor.separatorColor).opacity(0.42))
                .frame(height: 1)
        }
    }

    // MARK: 备注 / 交易计划

    private var noteSection: some View {
        Group {
            if model.editingNote {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("写点交易计划，如：跌破 1280 止损", text: $model.noteDraft)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .focused($noteFocused)
                        .onSubmit {
                            model.controller?.saveNote(model.noteDraft)
                            noteFocused = false
                        }
                        .onExitCommand {
                            model.editingNote = false
                            noteFocused = false
                        }
                    Button("保存") {
                        model.controller?.saveNote(model.noteDraft)
                        noteFocused = false
                    }
                    .font(.system(size: 10, weight: .medium))
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .liquidGlassCapsule(tint: Color.accentColor.opacity(0.28), interactive: true)
                    Button {
                        model.editingNote = false
                        noteFocused = false
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .help("取消（ESC）")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentPlate(radius: 10, opacity: 0.065, stroke: 0.14)
                .onAppear {
                    DispatchQueue.main.async { noteFocused = true }
                }
            } else if !model.note.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "note.text")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(model.note)
                        .font(.system(size: 11))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        model.controller?.saveNote("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("清除备注")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentPlate(radius: 10, opacity: 0.055)
                .contentShape(Rectangle())
                .onTapGesture {
                    model.noteDraft = model.note
                    model.editingNote = true
                }
                .help("点击编辑备注 / 交易计划")
            } else {
                Button {
                    model.noteDraft = ""
                    model.editingNote = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 9.5))
                        Text("添加备注 / 交易计划")
                            .font(.system(size: 10.5))
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .contentPlate(radius: 8, opacity: 0.035)
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: 吸顶标题条

    private var topBar: some View {
        HStack(spacing: 8) {
            Button { model.controller?.closeDetail() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("关闭（ESC）")

            Text(model.marketTag)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .liquidGlassCapsule(tint: Color.accentColor.opacity(0.22), interactive: false)
                .fixedSize()

            Spacer(minLength: 4)
            if let alertPrice = model.holdingInfo?.alertPrice, alertPrice > 0 {
                Label("提醒 \(fmtByCode(alertPrice, code: model.stock.code))", systemImage: "bell")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .liquidGlassCapsule(interactive: false)
            }
            HStack(spacing: 6) {
                GlassPillButton(
                    title: model.isAdded ? "已选" : "加自选",
                    systemImage: model.isAdded ? "checkmark" : "plus",
                    active: model.isAdded,
                    disabled: model.isAdded || model.stock.code.isEmpty,
                    iconOnly: true
                ) {
                    model.appDelegate?.addStockFromBoard(model.stock)
                }
                GlassPillButton(
                    title: model.isPinned ? "取消置顶" : "钉住详情页",
                    systemImage: model.isPinned ? "pin.fill" : "pin",
                    active: model.isPinned,
                    disabled: model.stock.code.isEmpty,
                    iconOnly: true
                ) {
                    model.controller?.toggleWindowPin()
                }
                GlassPillButton(title: "雪球", systemImage: "arrow.up.right", iconOnly: true) {
                    model.appDelegate?.openXueqiuPage(model.stock.code)
                }
            }
        }
        .padding(.leading, 10)          // 关闭按钮已是玻璃内的自绘按钮，无需再让位
        .padding(.trailing, 12)
        .padding(.top, 7)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(NSColor.separatorColor).opacity(0.45))
                .frame(height: 1)
        }
        .contentShape(Rectangle())      // 让标题条空白处（含 Spacer）也能命中拖动
        // 无边框窗被 SwiftUI  hosting view 拦截了 isMovableByWindowBackground，
        // 这里用标题条拖动补回：performDrag 走 AppKit 原生拖窗循环。
        // minimumDistance 2 保证普通点按（位移<2pt）仍交给按钮，不会误触拖窗。
        .simultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in
                    guard let win = model.controller?.window,
                          let ev = NSApp.currentEvent else { return }
                    win.performDrag(with: ev)
                }
        )
        .contextMenu { noteContextMenuItems }
    }

    @ViewBuilder
    private var noteContextMenuItems: some View {
        Button(model.note.isEmpty ? "添加备注…" : "编辑备注…") {
            model.noteDraft = model.note
            model.editingNote = true
        }
        if !model.note.isEmpty {
            Button("清除备注", role: .destructive) {
                model.controller?.saveNote("")
            }
        }
    }

    // MARK: 核心报价

    private var heroSection: some View {
        let q = model.quote
        let ad = model.appDelegate
        let trendColor: Color = {
            guard let q else { return .secondary }
            return Color(ad?.pctColorPublic(q) ?? .labelColor)
        }()
        let pctValue = q?.changePct ?? 0
        let badgeBg: Color = {
            guard q != nil, abs(pctValue) >= 0.005 else { return Color(NSColor.labelColor).opacity(0.07) }
            return trendColor.opacity(0.15)
        }()

        // 现价 + 涨跌在左，四项成交指标 2×2 贴在现价右侧（点数后面）
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(model.stock.alias.isEmpty ? "—" : model.stock.alias)
                            .font(.system(size: 20, weight: .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        Text(model.stock.code)
                            .font(.system(size: 9.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .fixedSize()
                        Spacer(minLength: 0)
                    }

                    Text(q.map { ad?.fmtPublic($0.price, code: model.stock.code) ?? fmtByCode($0.price, code: model.stock.code) } ?? "—")
                        .font(.system(size: 26, weight: .bold).monospacedDigit())
                        .foregroundStyle(trendColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.top, 2)

                    if let q {
                        HStack(spacing: 6) {
                            Text(ad?.pctTextPublic(q) ?? pctTextOf(q))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(trendColor)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(badgeBg, in: Capsule())
                            Text(ad?.chgTextPublic(q) ?? chgTextOf(q))
                                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                                .foregroundStyle(trendColor)
                        }
                    } else {
                        Text("获取行情中…")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 128, alignment: .leading)

                // 不用 LazyVGrid：放在 HStack 里会反复重新布局，窗口会画不全
                VStack(spacing: 6) {
                    HStack(spacing: 6) {
                        GlassStatTile(title: "成交额", value: q.flatMap { fmtAmountOf($0) } ?? "—")
                        GlassStatTile(title: "成交量", value: q.flatMap { fmtVolumeOf($0) } ?? "—")
                    }
                    HStack(spacing: 6) {
                        GlassStatTile(title: "换手率", value: q.flatMap { fmtOptPct($0.turnoverPct) } ?? "—")
                        GlassStatTile(title: "量比", value: q.flatMap { fmtOptNum($0.volumeRatio) } ?? "—")
                    }
                }
                .frame(maxWidth: .infinity)
            }

            if let info = model.holdingInfo, info.shares > 0 {
                holdingStrip(info, price: q?.price)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .contextMenu { noteContextMenuItems }
    }

    private func holdingStrip(_ info: (shares: Double, cost: Double?, alertPrice: Double?), price: Double?) -> some View {
        HStack(spacing: 8) {
            if info.shares > 0 {
                let sharesText = info.shares == info.shares.rounded()
                    ? String(format: "%.0f", info.shares)
                    : String(format: "%.2f", info.shares)
                Text("持仓 \(sharesText) 股")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                if let cost = info.cost, cost > 0 {
                    Text("成本 \(fmtByCode(cost, code: model.stock.code))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.tertiary)
                    if let price, price > 0 {
                        let pnl = (price - cost) * info.shares
                        let pct = (price / cost - 1) * 100
                        let pnlColor = pnl > 0 ? Color(model.upColor) : (pnl < 0 ? Color(model.downColor) : Color.secondary)
                        Text(String(format: "盈亏 %+.0f (%+.1f%%)", pnl, pct))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(pnlColor)
                    }
                }
            }
            Spacer(minLength: 4)
        }
    }

    // MARK: 走势

    private var chartSection: some View {
        let minuteOK = KLine.supportsMinute(code: model.stock.code)
        let titles = DetailWindowController.tabTitles
        let enabled = DetailWindowController.periods.map { !KLine.isMinute($0) || minuteOK }
        return VStack(alignment: .leading, spacing: 7) {
            sectionRule
            GlassSegmentPicker(
                titles: titles,
                enabled: enabled,
                selected: model.selectedPeriodIndex,
                onSelect: { model.selectPeriod($0) }
            )

            // 走势图（自适应宽）+ 五档盘口（固定窄列）并排；无盘口时图表占满全宽
            HStack(alignment: .top, spacing: 6) {
                Group {
                    if model.isMinuteTab {
                        DetailMinuteChartRepresentable(
                            points: model.minutePoints,
                            prevClose: model.quote?.prevClose ?? 0,
                            upColor: model.upColor,
                            downColor: model.downColor,
                            emptyTip: model.stock.code.hasPrefix("jj") ? "场外基金按日公布净值，无分时走势" : "暂无分时数据",
                            onHover: { pt in
                                if model.hoveredMinute?.time != pt?.time || model.hoveredMinute?.price != pt?.price {
                                    model.hoveredMinute = pt
                                }
                            }
                        )
                    } else {
                        DetailKLineChartRepresentable(
                            bars: model.klineBars,
                            maPeriods: model.currentMaPeriods,
                            upColor: model.upColor,
                            downColor: model.downColor,
                            emptyTip: klineEmptyTip(),
                            onHover: { bar in
                                if model.hoveredBar?.date != bar?.date || model.hoveredBar?.close != bar?.close {
                                    model.hoveredBar = bar
                                }
                            }
                        )
                    }
                }
                .frame(height: 140)
                .padding(5)
                .contentPlate(radius: 14, opacity: 0.045)
                .frame(maxWidth: .infinity)

                if model.hasOrderBook, let q = model.quote {
                    DetailOrderBookRepresentable(
                        asks: q.asks,
                        bids: q.bids,
                        prevClose: q.prevClose,
                        upColor: model.upColor,
                        downColor: model.downColor,
                        compact: true
                    )
                    .frame(width: 96, height: 150)
                    .contentPlate(radius: 14, opacity: 0.045)
                }
            }

            chartFooterBar
            if model.hasOrderBook, let q = model.quote {
                orderBookRatioStrip(q)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func orderBookRatioStrip(_ q: Quote) -> some View {
        let bidVol = q.bids.reduce(0.0) { $0 + $1.vol }
        let askVol = q.asks.reduce(0.0) { $0 + $1.vol }
        let total = bidVol + askVol
        if total > 0 {
            let diff = bidVol - askVol
            let weibi = diff / total * 100
            let ratioColor: Color = weibi > 0.05 ? Color(model.upColor) : (weibi < -0.05 ? Color(model.downColor) : .secondary)
            let bidFrac = min(max(bidVol / total, 0), 1)
            HStack(spacing: 8) {
                Text("委比")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                Text(String(format: "%+.1f%%", weibi))
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ratioColor)
                Text("委差 \(diff >= 0 ? "+" : "")\(fmtBig(diff))\(q.volumeUnit)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                GeometryReader { geo in
                    HStack(spacing: 1) {
                        Rectangle()
                            .fill(Color(model.upColor).opacity(0.65))
                            .frame(width: max(2, geo.size.width * bidFrac))
                        Rectangle()
                            .fill(Color(model.downColor).opacity(0.65))
                            .frame(maxWidth: .infinity)
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 4)
            }
        }
    }

    private var maMenu: some View {
        Menu {
            ForEach(Array(DetailWindowController.maPresets.enumerated()), id: \.offset) { idx, item in
                Button {
                    model.selectMaPreset(idx)
                } label: {
                    if model.maPresetIndex == idx {
                        Label(item.title, systemImage: "checkmark")
                    } else {
                        Text(item.title)
                    }
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(DetailWindowController.maPresets[min(max(model.maPresetIndex, 0), DetailWindowController.maPresets.count - 1)].title)
                    .font(.system(size: 9.5, weight: .medium))
                Image(systemName: "chevron.down")
                    .font(.system(size: 7.5, weight: .semibold))
            }
            .padding(.horizontal, 7)
            .frame(height: 18)
            .liquidGlassCapsule()
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
    }

    @ViewBuilder
    private var chartFooterBar: some View {
        let code = model.stock.code
        let fmt: (Double) -> String = { v in
            model.appDelegate?.fmtPublic(v, code: code) ?? fmtByCode(v, code: code)
        }
        if model.isMinuteTab {
            if let hp = model.hoveredMinute {
                let t = hp.time.count >= 4 ? "\(hp.time.prefix(2)):\(hp.time.suffix(2))" : hp.time
                let prev = model.quote?.prevClose ?? 0
                let pct = prev > 0 ? (hp.price / prev - 1) * 100 : 0
                let c = pct > 0 ? Color(model.upColor) : (pct < 0 ? Color(model.downColor) : Color.secondary)
                HStack(spacing: 8) {
                    Text(t)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("价 \(fmt(hp.price))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                    Text("均 \(fmt(hp.avg))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                    if prev > 0 {
                        Text(String(format: "%+.2f%%", pct))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(c)
                    }
                    Spacer()
                }
            } else if let q = model.quote {
                HStack(spacing: 8) {
                    Text("今开 \(q.open > 0 ? fmt(q.open) : "—")")
                    Text("最高 \(fmt(q.high))")
                    Text("最低 \(fmt(q.low))")
                    Text("昨收 \(fmt(q.prevClose))")
                    Spacer()
                }
                .font(.system(size: 10.5).monospacedDigit())
                .foregroundStyle(.secondary)
            } else {
                Text("移动鼠标到图表上可查看分时读数")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        } else if let bar = model.hoveredBar ?? model.klineBars.last {
            let pct = bar.open > 0 ? (bar.close / bar.open - 1) * 100 : 0
            let c = bar.close >= bar.open ? Color(model.upColor) : Color(model.downColor)
            // 344pt 窄窗一行放不下 OHLC，拆成「日期 + 涨跌」与「开高低收」两行
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(String(bar.date.suffix(10)))
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text(String(format: "%+.2f%%", pct))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(c)
                    Spacer(minLength: 0)
                    maMenu
                }
                Text("开\(fmt(bar.open))  高\(fmt(bar.high))  低\(fmt(bar.low))  收\(fmt(bar.close))")
                    .font(.system(size: 10.5).monospacedDigit())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        } else {
            HStack(spacing: 8) {
                Text(klineEmptyTip())
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
                maMenu
            }
        }
    }

    private func klineEmptyTip() -> String {
        let p = model.currentPeriod
        if KLine.isMinute(p), !KLine.supportsMinute(code: model.stock.code) {
            return "\(KLine.periodName(p)) K 线仅支持 A 股"
        }
        if model.stock.code.hasPrefix("jj") {
            return "场外基金按日公布净值，无 \(KLine.periodName(p)) K 线"
        }
        return "暂无\(KLine.periodName(p))数据"
    }

    // MARK: 关键指标

    private var metricsSection: some View {
        let q = model.quote
        func opt(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "—" }
        let distUp: String? = {
            guard let q, q.price > 0, let lu = q.limitUp, lu > 0 else { return nil }
            let d = (lu / q.price - 1) * 100
            return abs(d) < 0.005 ? "已涨停" : String(format: "%+.1f%%", d)
        }()
        let distDown: String? = {
            guard let q, q.price > 0, let ld = q.limitDown, ld > 0 else { return nil }
            let d = (ld / q.price - 1) * 100
            return abs(d) < 0.005 ? "已跌停" : String(format: "%+.1f%%", d)
        }()
        return VStack(alignment: .leading, spacing: 6) {
            sectionRule
            GlassSectionTitle(text: "关键指标")
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    GlassStatTile(title: "振幅", value: q.flatMap { fmtOptPct($0.amplitudePct) } ?? "—")
                    GlassStatTile(title: "均价", value: opt(q?.avgPrice))
                    GlassStatTile(title: "市盈率", value: q.flatMap { fmtOptNum($0.pe) } ?? "—")
                    GlassStatTile(title: "市净率", value: q.flatMap { $0.pb.map { String(format: "%.2f", $0) } } ?? "—")
                }
                HStack(spacing: 6) {
                    GlassStatTile(title: "总市值", value: q.flatMap { fmtCapOf($0.marketCap) } ?? "—")
                    GlassStatTile(title: "流通市值", value: q.flatMap { fmtCapOf($0.floatCap) } ?? "—")
                    GlassStatTile(title: "涨停价", value: opt(q?.limitUp), valueColor: Color(model.upColor), subtitle: distUp)
                    GlassStatTile(title: "跌停价", value: opt(q?.limitDown), valueColor: Color(model.downColor), subtitle: distDown)
                }
            }
        }
    }

    // MARK: 区间表现

    private var periodSection: some View {
        let q = model.quote
        let pos: Double? = {
            guard let hi = model.high52, let lo = model.low52, hi > lo,
                  let price = q?.price, price > 0 else { return nil }
            return min(max((price - lo) / (hi - lo), 0), 1)
        }()
        return VStack(alignment: .leading, spacing: 6) {
            sectionRule
            GlassSectionTitle(
                text: "区间表现",
                trailing: pos.map { String(format: "52周区间 %.0f%% 分位", $0 * 100) }
            )
            DetailPeriodStrip(items: model.periodItems, upColor: model.upColor, downColor: model.downColor)

            if let hi = model.high52, let lo = model.low52, hi > lo, let price = q?.price, price > 0 {
                range52Bar(low: lo, high: hi, price: price)
            }
        }
    }

    private func range52Bar(low: Double, high: Double, price: Double) -> some View {
        let ratio = min(max((price - low) / (high - low), 0), 1)
        let code = model.stock.code
        return HStack(spacing: 8) {
            Text("52周低 \(fmtByCode(low, code: code))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color(NSColor.labelColor).opacity(0.10))
                        .frame(height: 4)
                    Capsule()
                        .fill(Color.accentColor.opacity(0.55))
                        .frame(width: max(4, geo.size.width * ratio), height: 4)
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 8, height: 8)
                        .offset(x: max(0, min(geo.size.width - 8, geo.size.width * ratio - 4)))
                }
                .frame(height: geo.size.height)
            }
            .frame(height: 10)
            Text("高 \(fmtByCode(high, code: code))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.tertiary)
        }
        .padding(.top, 2)
    }

    // MARK: 所属板块

    private var boardsSection: some View {
        let limit = 12
        let visibleConcepts = model.boardsExpanded ? model.conceptBoards : Array(model.conceptBoards.prefix(limit))
        let hiddenCount = max(0, model.conceptBoards.count - limit)

        return VStack(alignment: .leading, spacing: 6) {
            sectionRule
            HStack(spacing: 8) {
                Text("所属板块")
                    .font(.system(size: 12, weight: .semibold))
                if let area = model.areaName, !area.isEmpty {
                    Text(area)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .liquidGlassCapsule(interactive: false)
                }
                Spacer(minLength: 4)
                if hiddenCount > 0 {
                    GlassPillButton(title: model.boardsExpanded ? "收起" : "全部 \(model.conceptBoards.count)") {
                        model.boardsExpanded.toggle()
                    }
                }
            }

            DetailFlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(model.industryBoards, id: \.code) { ref in
                    boardChip(ref, isIndustry: true)
                }
                ForEach(visibleConcepts, id: \.code) { ref in
                    boardChip(ref, isIndustry: false)
                }
            }
        }
    }

    private func boardChip(_ ref: StockBoardRef, isIndustry: Bool) -> some View {
        let pct = model.boardPcts[ref.code]
        let pctColor: Color = {
            guard let pct else { return .secondary }
            if pct > 0 { return Color(model.upColor) }
            if pct < 0 { return Color(model.downColor) }
            return .secondary
        }()
        return Button {
            let kind: BoardKind = ref.tag == "二级行业" ? .industry2
                : (ref.code.hasPrefix("pt018") ? .industry : .concept)
            model.appDelegate?.openBoardByCode(ref.code, name: ref.name, kind: kind)
        } label: {
            HStack(spacing: 5) {
                Text(ref.name)
                    .font(.system(size: 10.5, weight: isIndustry ? .semibold : .medium))
                    .foregroundStyle(Color.primary)
                if let pct {
                    Text(String(format: "%+.1f%%", pct))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(pctColor)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 22)
            .liquidGlassCapsule(tint: isIndustry ? Color.accentColor.opacity(0.3) : nil)
        }
        .buttonStyle(.plain)
        .help("\(ref.name)\(ref.tag.isEmpty ? "" : " · \(ref.tag)")（点击查看板块详情）")
    }

    // MARK: 五档盘口（已并入走势右侧的紧凑盘口列，见 chartSection）
}

final class DetailWindowController: NSWindowController {
    private weak var appDelegate: AppDelegate?
    private let model: DetailPageModel
    private let hostingView: NSHostingView<DetailPageView>
    private var titleLabel: NSTextField?
    private var stock = Stock(code: "", alias: "")
    private var klineCache: [String: (at: Date, bars: [KLine.Bar])] = [:]
    private var dayBarCache: [String: (at: Date, bars: [KLine.Bar])] = [:]
    private var boardsCache: [String: (industry: [StockBoardRef], concepts: [StockBoardRef], area: String?)] = [:]
    private var boardPctsCache: [String: (at: Date, pcts: [String: Double])] = [:]
    private var externalQuoteCache: [String: (at: Date, quote: Quote)] = [:]
    private var quoteFetchInFlight = Set<String>()
    private var lastMinuteFetchByCode: [String: Date] = [:]
    private var lastMKlineFetchByKey: [String: Date] = [:]
    private var keyMonitor: Any?
    private static let windowPinKey = "detailWindowPinned"
    private var isWindowPinned: Bool = UserDefaults.standard.object(forKey: "detailWindowPinned") as? Bool ?? true

    static let periods = ["minute", "m15", "m60", "day", "week", "month"]
    static let tabTitles = ["分时", "15分", "60分", "日K", "周K", "月K"]
    static let maPresets: [(title: String, periods: [Int])] = [
        ("MA 5·10·20", [5, 10, 20]),
        ("MA 10·30·60", [10, 30, 60]),
        ("MA 5·20·60", [5, 20, 60]),
        ("MA 关闭", []),
    ]
    private static func klineCacheTTL(_ period: String) -> TimeInterval {
        period == "day" ? 60 : 300
    }

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        self.model = DetailPageModel()
        // 宽 = BoardRank.panelWidth（与下拉面板同宽）；高度先给个初值，随后按内容自适应（fitWindowToContent）
        let width: CGFloat = BoardRank.panelWidth
        let height: CGFloat = 520
        // 标题条改由 SwiftUI 自绘（吸顶的股票名 + 玻璃操作按钮），窗口本身走液态玻璃样式
        let (win, content) = FloatingPanel.make(title: "个股详情", width: width, height: height,
                                                showsTitle: false, liquidGlass: true)
        win.styleMask.insert(.resizable)
        win.level = isWindowPinned ? .floating : .normal
        win.contentMinSize = NSSize(width: 320, height: 300)
        hostingView = NSHostingView(rootView: DetailPageView(model: model))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        super.init(window: win)
        titleLabel = content.subviews.compactMap { $0 as? NSTextField }.first
        model.controller = self
        model.appDelegate = appDelegate
        model.isPinned = isWindowPinned
        content.addSubview(hostingView)
        if let titleLabel {
            content.addSubview(titleLabel, positioned: .above, relativeTo: hostingView)
        }
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: content.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        installKeyMonitor()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    // MARK: 关闭与高度自适应

    func closeDetail() { window?.orderOut(nil) }

    func toggleWindowPin() {
        isWindowPinned.toggle()
        UserDefaults.standard.set(isWindowPinned, forKey: Self.windowPinKey)
        window?.level = isWindowPinned ? .floating : .normal
        model.isPinned = isWindowPinned
    }

    private var measuredTopBar: CGFloat = 47
    private var measuredContent: CGFloat = 0
    private var measuredBottomBar: CGFloat = 0

    func noteTopBarHeight(_ h: CGFloat) {
        guard h > 0, abs(h - measuredTopBar) > 0.5 else { return }
        measuredTopBar = h
        fitWindowToContent()
    }

    func noteContentHeight(_ h: CGFloat) {
        guard h > 0, abs(h - measuredContent) > 0.5 else { return }
        measuredContent = h
        fitWindowToContent()
    }

    func noteBottomBarHeight(_ h: CGFloat) {
        guard h >= 0, abs(h - measuredBottomBar) > 0.5 else { return }
        measuredBottomBar = h
        fitWindowToContent()
    }

    /// 窗口高 = 标题条 + 内容自然高，封顶屏幕可用高；顶边保持不动，避免窗口往下掉。
    /// 关键：长高必须「立即」贴合，变矮才可以防抖。
    /// 1）不能在 SwiftUI 布局回调里同步 setFrame（AppKit 显示周期内改窗口几何会抛
    ///    NSInternalInconsistencyException 直接崩溃），必须推迟到下一个 runloop。
    /// 2）内容一旦长高，若窗口延迟追平（防抖 80ms 或动画 0.22s），这段时间内容自然高 >
    ///    视口高 → ScrollView 溢出 → 闪现滚动条、挤压画面，窗口追平后滚动条又消失 → 抖动。
    ///    故长高走「下一 runloop 立即 setFrame」（无动画、无防抖），视口恒不低于内容，滚动条永不出现；
    ///    变矮时视口只会更宽裕、不会溢出，才用 80ms 防抖 + 6pt 死区抑制悬停/舍入的微小抖动。
    private var fitWorkItem: DispatchWorkItem?

    private func fitWindowToContent() {
        fitWorkItem?.cancel()
        guard let win = window, win.isVisible, measuredContent > 0 else { return }
        let vf = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 860)
        let screenMax = vf.height - 40
        // +2pt 余量：视口恒略大于内容，ScrollView 永不溢出 → 不闪滚动条
        let target = min(max(measuredTopBar + measuredContent + measuredBottomBar + 2, 300), screenMax)
        let delta = target - win.frame.height

        if delta > 1 {
            // 长高：下一 runloop 立即贴合，绝不拖延（拖延 = 溢出 = 闪滚动条）。
            let work = DispatchWorkItem { [weak self] in
                guard let self, let win = self.window, win.isVisible, self.measuredContent > 0 else { return }
                let vf = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 860)
                let sm = vf.height - 40
                let t = min(max(self.measuredTopBar + self.measuredContent + self.measuredBottomBar + 2, 300), sm)
                let d = t - win.frame.height
                guard d > 0.5 else { return }
                var f = win.frame
                f.size.height = t
                f.origin.y -= d
                // 优先保顶边不动；若底边被顶出屏幕/Dock 则整体上移回可见区
                let minY = vf.minY + 8
                if f.origin.y < minY { f.origin.y = minY }
                if f.maxY > vf.maxY - 8 { f.origin.y = vf.maxY - 8 - f.size.height }
                win.setFrame(f, display: true)
            }
            fitWorkItem = work
            DispatchQueue.main.async(execute: work)
            return
        }

        if delta < -6 {
            // 变矮：视口更宽裕、不会溢出，故可防抖 + 死区抑制微小抖动。
            let work = DispatchWorkItem { [weak self] in
                guard let self, let win = self.window, win.isVisible, self.measuredContent > 0 else { return }
                let vf = (win.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 860)
                let sm = vf.height - 40
                let t = min(max(self.measuredTopBar + self.measuredContent + self.measuredBottomBar + 2, 300), sm)
                let cur = win.frame.height
                guard cur - t > 6 else { return }
                var f = win.frame
                let d = t - cur
                f.size.height = t
                f.origin.y -= d
                win.setFrame(f, display: true)
            }
            fitWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08, execute: work)
        }
    }

    func show(stock: Stock, recenter: Bool = true) {
        self.stock = stock
        model.stock = stock
        model.boardsExpanded = false
        model.editingNote = false
        model.noteDraft = ""
        model.hoveredMinute = nil
        model.hoveredBar = nil
        model.minutePoints = []
        model.klineBars = []
        if Self.periods.indices.contains(model.selectedPeriodIndex),
           KLine.isMinute(Self.periods[model.selectedPeriodIndex]),
           !KLine.supportsMinute(code: stock.code) {
            model.selectedPeriodIndex = 0
        }
        update()
        if recenter || window?.isVisible != true {
            window?.center()
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshQuoteIfNeeded(force: true)
        refreshChart()
        refreshPeriods()
        refreshBoards()
    }

    func stepStock(_ delta: Int) {
        guard let ad = appDelegate else { return }
        let list = ad.detailNavStocks()
        guard list.count > 1 else { return }
        let cur = list.firstIndex(where: { $0.code == stock.code }) ?? (delta > 0 ? -1 : 0)
        let nextIdx = (cur + delta + list.count) % list.count
        show(stock: list[nextIdx], recenter: false)
    }

    func saveNote(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        appDelegate?.manageSetNote(code: stock.code, note: trimmed)
        model.note = trimmed
        model.editingNote = false
    }

    func updateIfVisible() {
        guard window?.isVisible == true else { return }
        update()
    }

    func refreshChartIfVisible() {
        guard window?.isVisible == true else { return }
        refreshQuoteIfNeeded(force: false)
        refreshChart()
    }

    func selectPeriod(_ idx: Int) {
        guard Self.periods.indices.contains(idx) else { return }
        model.selectedPeriodIndex = idx
        model.hoveredMinute = nil
        model.hoveredBar = nil
        if idx == 0 {
            if model.minutePoints.isEmpty { refreshChart() }
        } else {
            refreshKline()
        }
    }

    private func update() {
        guard let ad = appDelegate else { return }
        titleLabel?.stringValue = "个股详情"
        model.stock = stock
        if let q = ad.currentQuote(stock.code) {
            model.quote = q
            externalQuoteCache.removeValue(forKey: stock.code)
        } else {
            model.quote = externalQuoteCache[stock.code]?.quote
        }
        model.upColor = ad.upColorPublic()
        model.downColor = ad.downColorPublic()
        model.isAdded = ad.isStockAdded(stock.code)
        model.isPinned = isWindowPinned
        model.holdingInfo = ad.stockHoldingDetailPublic(stock.code)
        model.note = ad.manageNote(code: stock.code)
        let navList = ad.detailNavStocks()
        model.canStepStock = navList.count > 1
        if let idx = navList.firstIndex(where: { $0.code == stock.code }) {
            model.navText = "\(ad.currentGroupName()) · \(idx + 1)/\(navList.count)"
        } else if navList.count > 1 {
            model.navText = "\(ad.currentGroupName()) · \(navList.count) 只"
        } else {
            model.navText = nil
        }
        maybeRefreshBoardPcts()
    }

    /// 从板块成分股榜等入口打开的非自选股票，主轮询 quotes 里没有它；
    /// 这里按需单独拉取一次实时行情并缓存，保证价格、盘口与指标正常显示。
    private func refreshQuoteIfNeeded(force: Bool) {
        let code = stock.code
        guard !code.isEmpty, let ad = appDelegate, ad.currentQuote(code) == nil else { return }
        if !force, let cached = externalQuoteCache[code], Date().timeIntervalSince(cached.at) < 10 { return }
        guard quoteFetchInFlight.insert(code).inserted else { return }
        Market.fetchQuotes([code]) { [weak self] parsed in
            guard let self else { return }
            self.quoteFetchInFlight.remove(code)
            guard let q = parsed[code] else { return }
            self.externalQuoteCache[code] = (Date(), q)
            if self.stock.code == code {
                self.model.quote = q
            }
        }
    }

    private func refreshChart() {
        refreshMinute()
        refreshKline()
    }

    private func refreshMinute() {
        guard model.isMinuteTab else { return }
        let code = stock.code
        if let last = lastMinuteFetchByCode[code], Date().timeIntervalSince(last) < 3,
           !model.minutePoints.isEmpty { return }
        MinuteChart.fetch(code: code) { [weak self] pts in
            guard let self, self.stock.code == code, !pts.isEmpty, self.model.isMinuteTab else { return }
            self.lastMinuteFetchByCode[code] = Date()
            self.model.minutePoints = pts
            self.appDelegate?.recordSparkline(code: code, points: pts, prevClose: self.model.quote?.prevClose ?? 0)
        }
    }

    private func refreshKline() {
        guard !model.isMinuteTab else { return }
        let period = Self.periods[model.selectedPeriodIndex]
        let code = stock.code
        let key = "\(code)-\(period)"
        if KLine.isMinute(period) {
            if let last = lastMKlineFetchByKey[key], Date().timeIntervalSince(last) < 15,
               let cached = klineCache[key], !cached.bars.isEmpty {
                model.klineBars = cached.bars
                return
            }
        } else if let cached = klineCache[key], !cached.bars.isEmpty,
                  Date().timeIntervalSince(cached.at) < Self.klineCacheTTL(period) {
            model.klineBars = cached.bars
            return
        }
        // 先展示该周期旧缓存（若有），否则清空，避免切换周期时残留上一周期的 K 线图
        if let cached = klineCache[key], !cached.bars.isEmpty {
            model.klineBars = cached.bars
        } else {
            model.klineBars = []
        }
        let fetchDays = KLine.isMinute(period) ? 240 : 200
        KLine.fetch(code: code, period: period, days: fetchDays) { [weak self] bars in
            guard let self, self.stock.code == code else { return }
            guard !bars.isEmpty else { return }
            let now = Date()
            self.klineCache[key] = (now, bars)
            if KLine.isMinute(period) { self.lastMKlineFetchByKey[key] = now }
            if !self.model.isMinuteTab && Self.periods[self.model.selectedPeriodIndex] == period {
                self.model.klineBars = bars
            }
        }
    }

    private func refreshPeriods() {
        let code = stock.code
        if let cached = dayBarCache[code], !cached.bars.isEmpty,
           Date().timeIntervalSince(cached.at) < 300 {
            applyPeriods(cached.bars)
            return
        }
        model.periodItems = []
        model.high52 = nil
        model.low52 = nil
        loadDayBars(code) { [weak self] bars in
            guard let self, self.stock.code == code else { return }
            guard !bars.isEmpty else {
                self.model.periodItems = []
                self.model.high52 = nil
                self.model.low52 = nil
                return
            }
            self.dayBarCache[code] = (Date(), bars)
            self.applyPeriods(bars)
        }
    }

    private func loadDayBars(_ code: String, attempt: Int = 0, completion: @escaping ([KLine.Bar]) -> Void) {
        let suffixes = [".OQ", ".N", ".AM", ".PS"]
        var target = code
        if attempt > 0 {
            guard attempt <= suffixes.count else { completion([]); return }
            target = code + suffixes[attempt - 1]
        }
        KLine.fetch(code: target, period: "day", days: 320) { [weak self] bars in
            if bars.count >= 60 || !code.hasPrefix("us") || attempt >= suffixes.count {
                completion(bars)
            } else {
                self?.loadDayBars(code, attempt: attempt + 1, completion: completion)
            }
        }
    }

    private func applyPeriods(_ bars: [KLine.Bar]) {
        let r = KLine.periodReturns(bars)
        let code = stock.code
        let tip52: String = {
            guard let high = r.high52, let low = r.low52 else { return "52周涨幅" }
            return "52周最高 \(fmtByCode(high, code: code)) · 最低 \(fmtByCode(low, code: code))"
        }()
        model.high52 = r.high52
        model.low52 = r.low52
        model.periodItems = [
            DetailPeriodItem(id: "d5", title: "5日", value: r.d5, tip: "5日涨幅（按日K收盘计算）"),
            DetailPeriodItem(id: "d20", title: "20日", value: r.d20, tip: "20日涨幅（按日K收盘计算）"),
            DetailPeriodItem(id: "d60", title: "60日", value: r.d60, tip: "60日涨幅（按日K收盘计算）"),
            DetailPeriodItem(id: "ytd", title: "年初", value: r.ytd, tip: "年初至今涨幅（对上年末收盘）"),
            DetailPeriodItem(id: "w52", title: "52周", value: r.w52, tip: tip52),
        ]
    }

    private func refreshBoards() {
        guard stock.code.hasPrefix("sh") || stock.code.hasPrefix("sz") else {
            model.industryBoards = []
            model.conceptBoards = []
            model.areaName = nil
            model.boardPcts = [:]
            return
        }
        let code = stock.code
        if let cached = boardsCache[code] {
            model.industryBoards = cached.industry
            model.conceptBoards = cached.concepts
            model.areaName = cached.area
            model.boardPcts = boardPctsCache[code]?.pcts ?? [:]
            maybeRefreshBoardPcts(force: true)
            return
        }
        model.industryBoards = []
        model.conceptBoards = []
        model.areaName = nil
        model.boardPcts = [:]
        StockBoards.fetch(code: code) { [weak self] industry, concepts, area in
            guard let self, self.stock.code == code else { return }
            let data = (industry, concepts, area)
            self.boardsCache[code] = data
            self.boardPctsCache.removeValue(forKey: code)
            self.model.industryBoards = industry
            self.model.conceptBoards = concepts
            self.model.areaName = area
            self.model.boardPcts = [:]
            self.maybeRefreshBoardPcts(force: true)
        }
    }

    private func maybeRefreshBoardPcts(force: Bool = false) {
        guard let data = boardsCache[stock.code] else { return }
        let codes = (data.industry + data.concepts).map(\.code)
        guard !codes.isEmpty else { return }
        let currentCode = stock.code
        if !force, let cached = boardPctsCache[currentCode], Date().timeIntervalSince(cached.at) < 30, !cached.pcts.isEmpty { return }
        boardPctsCache[currentCode] = (Date(), boardPctsCache[currentCode]?.pcts ?? [:])
        Market.fetchQuotes(codes) { [weak self] parsed in
            guard let self, self.stock.code == currentCode, !parsed.isEmpty else { return }
            var pcts: [String: Double] = [:]
            for (c, q) in parsed { pcts[c] = q.changePct }
            self.boardPctsCache[currentCode] = (Date(), pcts)
            self.model.boardPcts = pcts
        }
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window else { return event }
            // 正在编辑备注文本框时放行方向键/数字键/ESC（ESC 交回给 TextField 取消编辑）
            if event.window?.firstResponder is NSTextView { return event }
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            if mods == .command {
                switch Int(event.keyCode) {
                case kVK_ANSI_LeftBracket:
                    self.stepStock(-1)
                    return nil
                case kVK_ANSI_RightBracket:
                    self.stepStock(1)
                    return nil
                case kVK_ANSI_P:
                    self.toggleWindowPin()
                    return nil
                default:
                    return event
                }
            }
            guard mods.isEmpty else { return event }
            let minuteOK = KLine.supportsMinute(code: self.stock.code)
            func isEnabled(_ idx: Int) -> Bool {
                Self.periods.indices.contains(idx) && (!KLine.isMinute(Self.periods[idx]) || minuteOK)
            }
            switch event.keyCode {
            case 53:                                   // ESC
                self.window?.orderOut(nil)
                return nil
            case 126:                                  // ↑ 上一只
                self.stepStock(-1)
                return nil
            case 125:                                  // ↓ 下一只
                self.stepStock(1)
                return nil
            case 123, 124:                             // ← →
                let delta = event.keyCode == 124 ? 1 : -1
                var idx = self.model.selectedPeriodIndex + delta
                while Self.periods.indices.contains(idx), !isEnabled(idx) { idx += delta }
                if isEnabled(idx) { self.selectPeriod(idx) }
                return nil
            default:
                // macOS 虚拟键码 5(23) 与 6(22) 不是连续升序，必须显式映射
                let digitKeys = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6]
                if let idx = digitKeys.firstIndex(of: Int(event.keyCode)),
                   isEnabled(idx) {
                    self.selectPeriod(idx)
                    return nil
                }
            }
            return event
        }
    }
}

// MARK: - 板块详情浮窗（从个股所属板块打开）

fileprivate enum BoardConsMode: Int, CaseIterable {
    case top = 0, bottom = 1, amount = 2

    var title: String {
        switch self {
        case .top: return "领涨"
        case .bottom: return "领跌"
        case .amount: return "成交额"
        }
    }
}

fileprivate final class BoardDetailPageModel: ObservableObject {
    @Published var board = BoardQuote()
    @Published var liveQuote: Quote?
    @Published var minutePoints: [MinutePoint] = []
    @Published var hoveredMinute: MinutePoint?
    @Published var chartMessage = "分时加载中…"
    @Published var ranks: (pct: String, main: String) = ("—", "—")
    @Published var consMode: BoardConsMode = .top
    @Published var constituents: [BoardConstituent] = []
    @Published var constituentsTotal = 0
    @Published var constituentsMessage = "成分股加载中…"
    @Published var isAdded = false
    @Published var isPinned = false
    @Published var hoveredRowCode: String?
    @Published var upColor: NSColor = .systemRed
    @Published var downColor: NSColor = .systemGreen

    weak var controller: BoardDetailWindowController?
    weak var appDelegate: AppDelegate?
}

private struct BoardDetailPageView: View {
    @ObservedObject var model: BoardDetailPageModel

    var body: some View {
        VStack(spacing: 0) {
            topBar
            // 不用 .scrollIndicators(.hidden)：同 DetailPageView，避免 legacy 滚动条占宽挤压画面。
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 10) {
                    heroSection
                    chartSection
                    metricsSection
                    if model.board.kind.isRanked {
                        constituentsSection
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            sectionRule
                            Label("指数不含板块成分股与主力资金排行，仅展示实时行情与分时走势。",
                                  systemImage: "info.circle")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 8)
                .padding(.bottom, 12)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.clear)
        .windowGlassSurface()
    }

    // MARK: 标题条（自绘：关闭 + 类型标签 + 玻璃操作按钮，可拖动）

    private var topBar: some View {
        let b = model.board
        return HStack(spacing: 8) {
            Button { model.controller?.closeBoardDetail() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("关闭（ESC）")

            Text(b.kind.title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 8)
                .frame(height: 24)
                .liquidGlassCapsule(tint: Color.accentColor.opacity(0.22), interactive: false)
                .fixedSize()

            Spacer(minLength: 4)
            HStack(spacing: 6) {
                GlassPillButton(
                    title: model.isAdded ? "已选" : "加自选",
                    systemImage: model.isAdded ? "checkmark" : "plus",
                    active: model.isAdded,
                    disabled: model.isAdded || b.code.isEmpty,
                    iconOnly: true
                ) {
                    model.appDelegate?.addStockFromBoard(Stock(code: b.code, alias: b.name))
                }
                GlassPillButton(
                    title: model.isPinned ? "取消置顶" : "钉住详情页",
                    systemImage: model.isPinned ? "pin.fill" : "pin",
                    active: model.isPinned,
                    disabled: b.code.isEmpty,
                    iconOnly: true
                ) {
                    model.controller?.toggleWindowPin()
                }
                let isBoard = b.code.hasPrefix("pt")
                GlassPillButton(
                    title: isBoard ? "板块暂不支持跳转雪球" : "雪球",
                    systemImage: "arrow.up.right",
                    disabled: b.code.isEmpty || isBoard,
                    iconOnly: true
                ) {
                    model.appDelegate?.openXueqiuPage(b.code)
                }
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.top, 7)
        .padding(.bottom, 7)
        .overlay(alignment: .bottom) { sectionRule }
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

    // MARK: 核心报价（与个股详情一致：左侧名称+代码 / 点位 / 涨跌幅+涨跌额，右侧涨跌家数/排名）

    private var heroSection: some View {
        let b = model.board
        let q = model.liveQuote
        let price = q?.price ?? b.price
        let change = q.map { $0.price - $0.prevClose } ?? b.change
        let pct = q?.changePct ?? b.changePct
        let trendColor: Color = {
            if pct > 0 { return Color(model.upColor) }
            if pct < 0 { return Color(model.downColor) }
            return .secondary
        }()
        let badgeBg: Color = abs(pct) >= 0.005 ? trendColor.opacity(0.15) : Color(NSColor.labelColor).opacity(0.07)

        return HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(b.name.isEmpty ? "—" : b.name)
                        .font(.system(size: 20, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(b.code)
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                    Spacer(minLength: 0)
                }

                Text(price > 0 ? fmtByCode(price, code: b.code) : "—")
                    .font(.system(size: 26, weight: .bold).monospacedDigit())
                    .foregroundStyle(trendColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .padding(.top, 2)

                HStack(spacing: 6) {
                    Text(String(format: "%+.2f%%", pct))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(trendColor)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(badgeBg, in: Capsule())
                    Text(String(format: "%+.2f", change))
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(trendColor)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if b.stockCount > 0 || model.ranks.pct != "—" || model.ranks.main != "—" {
                VStack(alignment: .trailing, spacing: 7) {
                    if b.stockCount > 0 {
                        breadthStrip(b)
                    }
                    if model.ranks.pct != "—" || model.ranks.main != "—" {
                        HStack(spacing: 6) {
                            if model.ranks.pct != "—" {
                                rankBadge("涨幅榜", model.ranks.pct)
                            }
                            if model.ranks.main != "—" {
                                rankBadge("主力榜", model.ranks.main)
                            }
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func breadthStrip(_ b: BoardQuote) -> some View {
        let ratio = min(max(b.breadth, 0), 1)
        return VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Text("涨 \(b.upCount)")
                    .foregroundStyle(Color(model.upColor))
                Text("跌 \(b.downCount)")
                    .foregroundStyle(Color(model.downColor))
            }
            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())

            GeometryReader { geo in
                HStack(spacing: 1) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(model.upColor).opacity(0.85))
                        .frame(width: max(2, geo.size.width * ratio))
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(Color(model.downColor).opacity(0.85))
                        .frame(maxWidth: .infinity)
                }
            }
            .frame(width: 132, height: 5)
        }
    }

    private func rankBadge(_ title: String, _ rank: String) -> some View {
        HStack(spacing: 3) {
            Text(title)
                .foregroundStyle(.tertiary)
            Text(rank)
                .fontWeight(.medium)
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 10).monospacedDigit())
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color(NSColor.labelColor).opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }

    // MARK: 分时走势

    private var chartSection: some View {
        let b = model.board
        let prev = b.price > 0 && (b.change != 0 || b.changePct != 0) ? (b.price - b.change) : (model.liveQuote?.prevClose ?? 0)
        return VStack(alignment: .leading, spacing: 7) {
            sectionRule
            GlassSectionTitle(text: "分时走势", trailing: model.minutePoints.isEmpty ? nil : "悬停查看分时点位")

            DetailMinuteChartRepresentable(
                points: model.minutePoints,
                prevClose: prev,
                upColor: model.upColor,
                downColor: model.downColor,
                emptyTip: model.chartMessage,
                onHover: { pt in
                    if model.hoveredMinute?.time != pt?.time || model.hoveredMinute?.price != pt?.price {
                        model.hoveredMinute = pt
                    }
                }
            )
            .frame(height: model.minutePoints.isEmpty ? 96 : 132)
            .padding(5)
            .contentPlate(radius: 14, opacity: 0.045)

            if let hp = model.hoveredMinute {
                let t = hp.time.count >= 4 ? "\(hp.time.prefix(2)):\(hp.time.suffix(2))" : hp.time
                let pct = prev > 0 ? (hp.price / prev - 1) * 100 : 0
                let c = pct > 0 ? Color(model.upColor) : (pct < 0 ? Color(model.downColor) : Color.secondary)
                HStack(spacing: 8) {
                    Text(t)
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.secondary)
                    Text("点位 \(fmtByCode(hp.price, code: b.code))")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                    if prev > 0 {
                        Text(String(format: "%+.2f%%", pct))
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(c)
                    }
                    Spacer()
                }
            } else if !model.minutePoints.isEmpty {
                Text("开盘 09:30  ·  午休 11:30/13:00  ·  收盘 \(model.minutePoints.last.map { t in t.time.count >= 4 ? String(t.time.prefix(2)) + ":" + String(t.time.suffix(2)) : t.time } ?? "")")
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 区间表现与核心指标

    private var metricsSection: some View {
        let b = model.board
        let items: [DetailPeriodItem] = b.kind.isRanked ? [
            DetailPeriodItem(id: "d5", title: "5日", value: b.pct5 != 0 ? b.pct5 : nil, tip: "5日涨幅 \(BoardRank.fmtPct(b.pct5))"),
            DetailPeriodItem(id: "d20", title: "20日", value: b.pct20 != 0 ? b.pct20 : nil, tip: "20日涨幅 \(BoardRank.fmtPct(b.pct20))"),
            DetailPeriodItem(id: "d60", title: "60日", value: b.pct60 != 0 ? b.pct60 : nil, tip: "60日涨幅 \(BoardRank.fmtPct(b.pct60))"),
            DetailPeriodItem(id: "ytd", title: "年初", value: b.pctYear != 0 ? b.pctYear : nil, tip: "年初至今 \(BoardRank.fmtPct(b.pctYear))"),
            DetailPeriodItem(id: "w52", title: "52周", value: b.pct52w != 0 ? b.pct52w : nil, tip: "近52周 \(BoardRank.fmtPct(b.pct52w))"),
        ] : []

        let metricCells: [(title: String, value: String, color: Color)] = b.kind.isRanked ? [
            ("主力净流入", b.mainNetIn != 0 ? BoardRank.fmtMainIn(b.mainNetIn) : "—", flowColor(b.mainNetIn)),
            ("5日主力", b.mainNetIn5 != 0 ? BoardRank.fmtMainIn(b.mainNetIn5) : "—", flowColor(b.mainNetIn5)),
            ("20日主力", b.mainNetIn20 != 0 ? BoardRank.fmtMainIn(b.mainNetIn20) : "—", flowColor(b.mainNetIn20)),
            ("成交额", b.turnover > 0 ? BoardRank.fmtTurnover(b.turnover) : "—", .primary),
            ("换手率", b.turnoverRate > 0 ? String(format: "%.2f%%", b.turnoverRate) : "—", .primary),
            ("量比", b.volumeRatio > 0 ? String(format: "%.2f", b.volumeRatio) : "—", .primary),
            ("涨速", b.speed != 0 ? String(format: "%+.2f%%", b.speed) : "—", flowColor(b.speed)),
            ("流通市值", b.floatCap > 0 ? fmtBig(b.floatCap * 1e8) : "—", .primary),
            ("总市值", b.totalCap > 0 ? fmtBig(b.totalCap * 1e8) : "—", .primary),
        ] : [
            ("成交额", b.turnover > 0 ? BoardRank.fmtTurnover(b.turnover) : "—", .primary),
            ("换手率", b.turnoverRate > 0 ? String(format: "%.2f%%", b.turnoverRate) : "—", .primary),
            ("量比", b.volumeRatio > 0 ? String(format: "%.2f", b.volumeRatio) : "—", .primary),
            ("总市值", b.totalCap > 0 ? fmtBig(b.totalCap * 1e8) : "—", .primary),
        ]

        return VStack(alignment: .leading, spacing: 8) {
            sectionRule
            if !items.isEmpty {
                GlassSectionTitle(text: "区间表现")
                DetailPeriodStrip(items: items, upColor: model.upColor, downColor: model.downColor)
            }

            GlassSectionTitle(text: b.kind.isRanked ? "资金与交易指标" : "市场指标")

            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
                GridItem(.flexible(), spacing: 8),
            ], spacing: 6) {
                ForEach(metricCells, id: \.title) { cell in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(cell.title)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.tertiary)
                        Text(cell.value)
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(cell.color)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .contentPlate(radius: 11, opacity: 0.05, stroke: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func flowColor(_ value: Double) -> Color {
        if value > 0 { return Color(model.upColor) }
        if value < 0 { return Color(model.downColor) }
        return .primary
    }

    // MARK: 领涨股与成分股榜

    private var constituentsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionRule
            if let leader = model.board.leader {
                let lColor = leader.pct > 0 ? Color(model.upColor)
                    : (leader.pct < 0 ? Color(model.downColor) : Color.secondary)
                Button {
                    model.appDelegate?.openDetail(Stock(code: leader.code, alias: leader.name))
                } label: {
                    HStack(spacing: 8) {
                        Text("领涨股")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.accentColor.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Text(leader.name)
                            .font(.system(size: 12.5, weight: .semibold))
                        Spacer()
                        Text(fmtByCode(leader.price, code: leader.code))
                            .font(.system(size: 12).monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(BoardRank.fmtPct(leader.pct))
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(lColor)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(NSColor.labelColor).opacity(0.05))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .help("点击查看 \(leader.name) 的个股详情")
            }

            HStack {
                HStack(spacing: 5) {
                    Text("成分股榜")
                        .font(.system(size: 12, weight: .semibold))
                    if model.constituentsTotal > 0 {
                        Text("共 \(model.constituentsTotal) 只")
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                HStack(spacing: 2) {
                    ForEach(BoardConsMode.allCases, id: \.rawValue) { mode in
                        let selected = model.consMode == mode
                        Button {
                            model.controller?.selectConsMode(mode)
                        } label: {
                            Text(mode.title)
                                .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
                                .foregroundStyle(Color.primary)
                                .padding(.horizontal, 8)
                                .frame(height: 20)
                                .liquidGlassCapsule(tint: selected ? Color.accentColor.opacity(0.32) : nil,
                                                    interactive: selected)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(Color(NSColor.labelColor).opacity(0.07), in: Capsule())
            }

            if model.constituents.isEmpty {
                Text(model.constituentsMessage)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 1) {
                    HStack(spacing: 6) {
                        Text("#").frame(width: 16, alignment: .leading)
                        Text("名称").frame(maxWidth: .infinity, alignment: .leading)
                        Text("现价").frame(width: 64, alignment: .trailing)
                        Text("涨跌幅").frame(width: 66, alignment: .trailing)
                        Text("成交额").frame(width: 64, alignment: .trailing)
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 6)
                    .padding(.bottom, 2)

                    ForEach(Array(model.constituents.enumerated()), id: \.element.code) { index, row in
                        let color = row.changePct > 0 ? Color(model.upColor)
                            : (row.changePct < 0 ? Color(model.downColor) : Color.secondary)
                        let hovered = model.hoveredRowCode == row.code
                        Button {
                            model.appDelegate?.openDetail(Stock(code: row.code, alias: row.name))
                        } label: {
                            HStack(spacing: 6) {
                                Text("\(index + 1)")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 16, alignment: .leading)
                                Text(row.name)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(fmtByCode(row.price, code: row.code))
                                    .font(.system(size: 11).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .frame(width: 64, alignment: .trailing)
                                Text(BoardRank.fmtPct(row.changePct))
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(color)
                                    .frame(width: 66, alignment: .trailing)
                                Text(BoardRank.fmtTurnover(row.turnover))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 64, alignment: .trailing)
                            }
                            .padding(.horizontal, 6)
                            .frame(height: 21)
                            .background(hovered ? Color.accentColor.opacity(0.11)
                                        : (index % 2 == 1 ? Color(NSColor.labelColor).opacity(0.03) : Color.clear))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside {
                                model.hoveredRowCode = row.code
                            } else if model.hoveredRowCode == row.code {
                                model.hoveredRowCode = nil
                            }
                        }
                        .help("\(row.name) · 换手 \(String(format: "%.2f%%", row.turnoverRate)) · 量比 \(String(format: "%.2f", row.volumeRatio))")
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 板块级别的详情：点位 + 分时走势 + 多周期涨幅 + 资金/成交指标 + 领涨股 + 成分股榜。
/// 说明：板块代码（pt01801950）只有分时接口有数据，日/周/月 K 线接口不认，所以这里不摆 K 线页。
final class BoardDetailWindowController: NSWindowController {
    private weak var appDelegate: AppDelegate?
    private let model: BoardDetailPageModel
    private let hostingView: NSHostingView<BoardDetailPageView>
    private weak var titleLabel: NSTextField?
    private var board: BoardQuote
    private var consCache: [String: (at: Date, rows: [BoardConstituent], total: Int)] = [:]
    private var keyMonitor: Any?
    private static let windowPinKey = "boardDetailWindowPinned"
    private var isWindowPinned: Bool = UserDefaults.standard.object(forKey: "boardDetailWindowPinned") as? Bool ?? true

    init(appDelegate: AppDelegate, board: BoardQuote) {
        self.appDelegate = appDelegate
        self.board = board
        self.model = BoardDetailPageModel()
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let width: CGFloat = BoardRank.panelWidth   // 与个股详情 / 下拉面板同宽（344）
        let height = min(680, max(480, visible.height - 90))
        // 与个股详情一致的液态玻璃无边框浮窗（标题条改由 SwiftUI 自绘）
        let (win, content) = FloatingPanel.make(title: "板块详情", width: width, height: height,
                                                showsTitle: false, liquidGlass: true)
        win.styleMask.insert(.resizable)
        win.level = isWindowPinned ? .floating : .normal
        win.contentMinSize = NSSize(width: 320, height: 440)
        hostingView = NSHostingView(rootView: BoardDetailPageView(model: model))
        hostingView.translatesAutoresizingMaskIntoConstraints = false
        super.init(window: win)
        titleLabel = content.subviews.compactMap { $0 as? NSTextField }.first
        model.controller = self
        model.appDelegate = appDelegate
        model.isPinned = isWindowPinned
        content.addSubview(hostingView)
        if let titleLabel {
            content.addSubview(titleLabel, positioned: .above, relativeTo: hostingView)
        }
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: content.topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        apply(board, quote: nil)
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === self.window, event.keyCode == 53 else { return event }
            self.window?.orderOut(nil)      // ESC 关窗
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    /// 自绘关闭按钮用（无边框窗无原生红绿灯）；ESC 仍走 keyMonitor。
    func closeBoardDetail() { window?.orderOut(nil) }

    func toggleWindowPin() {
        isWindowPinned.toggle()
        UserDefaults.standard.set(isWindowPinned, forKey: Self.windowPinKey)
        window?.level = isWindowPinned ? .floating : .normal
        model.isPinned = isWindowPinned
    }

    /// AppDelegate 用它把最新指标推回来
    var currentCode: String { board.code }

    /// 从个股「所属板块」进入时：先展示基础行情，再异步补齐板块排行指标
    /// （板块排行列表只覆盖当前分类，用同一套板块代码去排行接口拉取一次全部指标）。
    func hydrateFromRanking(code: String, kind: BoardKind, name: String) {
        guard kind.isRanked else { return }
        let fetchKind: BoardKind = CodeMatcher.isIndustryCode(code) ? .industry : .concept
        BoardRank.fetch(kind: fetchKind) { [weak self] boards, _ in
            guard let self, self.board.code == code, let match = boards.first(where: { $0.code == code }) else { return }
            var merged = match
            merged.kind = kind
            if !name.isEmpty { merged.name = name }
            self.apply(merged, quote: self.appDelegate?.currentQuote(code))
            self.appDelegate?.cacheBoardQuote(merged)
        }
    }

    func show(board: BoardQuote) {
        model.hoveredMinute = nil
        model.hoveredRowCode = nil
        model.minutePoints = []
        model.chartMessage = "分时加载中…"
        apply(board, quote: appDelegate?.currentQuote(board.code))
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshChart()
    }

    /// 行情刷新时同步（板块排行数据 + 普通行情两条路都能喂进来）
    func refresh(board: BoardQuote?) {
        guard window?.isVisible == true else { return }
        apply(board ?? self.board, quote: appDelegate?.currentQuote(self.board.code))
        refreshChart()
    }

    func refreshActionState() {
        model.isAdded = appDelegate?.isStockAdded(board.code) ?? false
        model.isPinned = isWindowPinned
    }

    fileprivate func selectConsMode(_ mode: BoardConsMode) {
        guard model.consMode != mode else { return }
        model.consMode = mode
        loadConstituents()
    }

    private func apply(_ b: BoardQuote, quote: Quote?) {
        board = b
        titleLabel?.stringValue = "\(b.kind.title)板块 · \(b.code)"
        model.board = b
        model.liveQuote = quote
        model.upColor = appDelegate?.upColorPublic() ?? .systemRed
        model.downColor = appDelegate?.downColorPublic() ?? .systemGreen
        model.ranks = appDelegate?.boardRankStrings(b) ?? ("—", "—")
        refreshActionState()
        if b.kind.isRanked {
            loadConstituents()
        } else {
            model.constituents = []
            model.constituentsTotal = 0
        }
    }

    private func loadConstituents() {
        let code = board.code
        let mode = model.consMode
        let key = "\(code)#\(mode.rawValue)"
        if let cached = consCache[key], Date().timeIntervalSince(cached.at) < 60 {
            renderConstituents(cached.rows, total: cached.total)
            return
        }
        model.constituents = []
        model.constituentsMessage = "成分股加载中…"
        BoardRank.fetchConstituents(code: code,
                                    sort: mode == .amount ? "Turnover" : "PriceRatio",
                                    direct: mode == .bottom ? "up" : "down") { [weak self] rows, total in
            guard let self, self.board.code == code else { return }
            self.consCache[key] = (Date(), rows, total)
            if self.model.consMode == mode { self.renderConstituents(rows, total: total) }
        }
    }

    private func renderConstituents(_ rows: [BoardConstituent], total: Int) {
        guard !rows.isEmpty else {
            model.constituents = []
            model.constituentsTotal = 0
            model.constituentsMessage = "暂时取不到成分股数据"
            return
        }
        model.constituents = Array(rows.prefix(7))
        model.constituentsTotal = total
    }

    private func refreshChart() {
        let code = board.code
        MinuteChart.fetch(code: code) { [weak self] points in
            guard let self, self.board.code == code else { return }
            guard !points.isEmpty else {
                self.model.minutePoints = []
                self.model.chartMessage = "该板块暂时取不到分时数据"
                return
            }
            self.model.minutePoints = points
            self.model.chartMessage = "分时走势 · \(points.count) 个采样点"
        }
    }
}
