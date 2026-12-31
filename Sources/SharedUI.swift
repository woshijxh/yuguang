import AppKit
import SwiftUI

// MARK: - 全局外观状态（背景不透明度实时驱动所有液态玻璃窗体）

final class AppAppearanceState: ObservableObject {
    static let shared = AppAppearanceState()
    /// 背景不透明度：0.0 = 极透玻璃，0.25 = 均衡通透（默认），1.0 = 实底高对比。
    /// 仅作用于窗口/浮窗/钉窗的玻璃背景层，文字与图表始终保持 100% 锐利可读。
    @Published var bgOpacity: Double = 0.25
    /// 全局黑白模式：所有页面、浮窗、图表、钉窗与菜单栏去色为黑白灰。
    @Published var monoMode: Bool = false

    /// 平滑的底色不透明度曲线（无硬阈值跳变，极透区间更细腻）。
    /// 0%→0，10%→1%，25%→6%，50%→25%，75%→56%，100%→100%。
    static func smoothTintAlpha(for rawOpacity: Double) -> Double {
        let o = min(max(rawOpacity, 0), 1)
        if o >= 0.995 { return 1.0 }
        return o * o
    }

    /// 高斯模糊权重：0% 时完全无模糊（极透），随滑块平滑增强到 1.0（标准毛玻璃）。
    static func smoothBlurWeight(for rawOpacity: Double) -> Double {
        let o = min(max(rawOpacity, 0), 1)
        return min(1.0, o / 0.45)
    }
}

// MARK: - 悬停高亮随滚动清除

extension NSView {
    /// 行随滚动从鼠标底下经过会触发 mouseEntered，但滚走的行不一定收到 mouseExited
    /// （AppKit 的老毛病）——滚一下面板会有一串行保持高亮，看起来像被“选中”了一片。
    /// 这里监听所在滚动视图裁剪区的 bounds 变化（= 滚动），滚动时把悬停态清掉。
    /// 必须在视图已进入滚动视图层级后调用（viewDidMoveToWindow 里最稳）。
    func hoverClearsOnScroll(_ clear: @escaping () -> Void) -> NSObjectProtocol? {
        guard let clip = enclosingScrollView?.contentView else { return nil }
        return NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { _ in clear() }
    }

    func stopHoverClearsOnScroll(_ token: NSObjectProtocol?) {
        if let token { NotificationCenter.default.removeObserver(token) }
    }
}

// MARK: - 详情浮窗共享 SwiftUI 组件

/// 自动折行流式布局（所属板块药丸等用）。
struct DetailFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? 460
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
        return CGSize(width: maxWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            rowHeight = max(rowHeight, size.height)
            x += size.width + spacing
        }
    }
}

/// 详情浮窗卡片容器：使用 macOS 26 原生 Liquid Glass（SwiftUI .glassEffect）承载内容，
/// 背景保持完全透明，透出 FloatingPanel 的 popover 玻璃底板与壁纸；旧系统回退为超薄毛玻璃。
struct DetailCard<Content: View>: View {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: 8) {
            content
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)

        if #available(macOS 26.0, *) {
            stack.glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            stack.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// 详情卡片头部统一紧凑操作胶囊按钮（加自选 / 钉桌面 / 雪球）。
struct DetailActionButton: View {
    let title: String
    var systemImage: String? = nil
    var active: Bool = false
    var disabled: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: 10, weight: .medium))
                }
                Text(title)
                    .font(.system(size: 11, weight: active ? .semibold : .medium))
                    .lineLimit(1)
                    .fixedSize()
            }
            .padding(.horizontal, 7)
            .frame(height: 22)
            .background(active ? Color.accentColor.opacity(0.16) : Color(NSColor.labelColor).opacity(0.05))
            .foregroundStyle(active ? Color.accentColor : (disabled ? Color.secondary : Color.primary))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(active ? Color.accentColor.opacity(0.45) : Color(NSColor.labelColor).opacity(0.12),
                            lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }
}

struct DetailPeriodItem: Identifiable {
    let id: String
    let title: String
    let value: Double?
    let tip: String
}

/// 5 等分多周期涨幅条（个股详情与板块详情共用）。
struct DetailPeriodStrip: View {
    let items: [DetailPeriodItem]
    let upColor: NSColor
    let downColor: NSColor

    var body: some View {
        HStack(spacing: 6) {
            ForEach(items) { item in
                let pct = item.value
                let color: Color = {
                    guard let pct else { return Color(NSColor.tertiaryLabelColor) }
                    if pct > 0 { return Color(upColor) }
                    if pct < 0 { return Color(downColor) }
                    return Color.secondary
                }()
                let bg: Color = {
                    guard let pct, pct != 0 else { return Color(NSColor.labelColor).opacity(0.035) }
                    return (pct > 0 ? Color(upColor) : Color(downColor)).opacity(0.075)
                }()
                VStack(spacing: 2) {
                    Text(item.title)
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                    Text(pct.map { String(format: "%+.1f%%", $0) } ?? "—")
                        .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 4)
                .background(bg)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .help(item.tip)
            }
        }
    }
}

struct DetailMinuteChartRepresentable: NSViewRepresentable {
    var points: [MinutePoint]
    var prevClose: Double
    var upColor: NSColor
    var downColor: NSColor
    var emptyTip: String
    var onHover: (MinutePoint?) -> Void

    func makeNSView(context: Context) -> MinuteChartView {
        let view = MinuteChartView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: MinuteChartView, context: Context) {
        view.onHover = onHover
        if view.prevClose != prevClose { view.prevClose = prevClose }
        if view.upColor != upColor { view.upColor = upColor }
        if view.downColor != downColor { view.downColor = downColor }
        if view.emptyTip != emptyTip { view.emptyTip = emptyTip }
        if view.points.count != points.count
            || view.points.first?.time != points.first?.time
            || view.points.last?.time != points.last?.time
            || view.points.last?.price != points.last?.price {
            view.points = points
        }
    }
}

struct DetailKLineChartRepresentable: NSViewRepresentable {
    var bars: [KLine.Bar]
    var maPeriods: [Int]
    var upColor: NSColor
    var downColor: NSColor
    var emptyTip: String
    var onHover: (KLine.Bar?) -> Void

    func makeNSView(context: Context) -> KLineChartView {
        let view = KLineChartView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ view: KLineChartView, context: Context) {
        view.onHover = onHover
        if view.maPeriods != maPeriods { view.maPeriods = maPeriods }
        if view.upColor != upColor { view.upColor = upColor }
        if view.downColor != downColor { view.downColor = downColor }
        if view.emptyTip != emptyTip { view.emptyTip = emptyTip }
        if view.bars.count != bars.count
            || view.bars.first?.date != bars.first?.date
            || view.bars.last?.date != bars.last?.date
            || view.bars.last?.close != bars.last?.close
            || view.bars.last?.high != bars.last?.high
            || view.bars.last?.low != bars.last?.low {
            view.bars = bars
        }
    }
}

struct DetailOrderBookRepresentable: NSViewRepresentable {
    var asks: [(price: Double, vol: Double)]
    var bids: [(price: Double, vol: Double)]
    var prevClose: Double
    var upColor: NSColor
    var downColor: NSColor
    var compact: Bool = false

    func makeNSView(context: Context) -> OrderBookView {
        let v = OrderBookView()
        v.compact = compact
        return v
    }

    func updateNSView(_ view: OrderBookView, context: Context) {
        if view.compact != compact { view.compact = compact }
        let sameAsks = view.asks.count == asks.count
            && zip(view.asks, asks).allSatisfy { $0.0.price == $0.1.price && $0.0.vol == $0.1.vol }
        let sameBids = view.bids.count == bids.count
            && zip(view.bids, bids).allSatisfy { $0.0.price == $0.1.price && $0.0.vol == $0.1.vol }
        if !sameAsks { view.asks = asks }
        if !sameBids { view.bids = bids }
        if view.prevClose != prevClose { view.prevClose = prevClose }
        if view.upColor != upColor { view.upColor = upColor }
        if view.downColor != downColor { view.downColor = downColor }
    }
}

// MARK: - 浮窗样式窗口（与下拉菜单一致的毛玻璃质感）

/// 毛玻璃上面叠一层随浅色/深色模式变化的高对比底色。
/// 游戏画面、复杂壁纸会直接透进 popover 材质，只靠 vibrancy 时灰色小字容易糊掉。
final class FloatingPanelBackdropView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let o = min(max(AppAppearanceState.shared.bgOpacity, 0), 1)
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let base: NSColor = isDark
            ? NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            : NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1)
        let alpha = CGFloat(AppAppearanceState.smoothTintAlpha(for: o))
        if alpha > 0.005 {
            base.withAlphaComponent(alpha).setFill()
            bounds.fill()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// 液态玻璃浮窗专用：无边框也能成为 key/main（ESC、键盘切换页签依赖 key 窗口）。
final class GlassPanelWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

enum FloatingPanel {
    /// 创建 popover 材质的圆角浮窗（自绘居中小标题，与居中的内容列对齐）
    /// - Parameter liquidGlass: 液态玻璃模式——无边框 + 窗口底全透明，玻璃交给 SwiftUI 根视图的 .glassEffect 画。
    static func make(title: String, width: CGFloat, height: CGFloat,
                     showsTitle: Bool = true,
                     liquidGlass: Bool = false) -> (NSWindow, NSView) {
        let rect = NSRect(x: 0, y: 0, width: width, height: height)
        let win: NSWindow
        if liquidGlass {
            // 无边框：去掉 .titled 的矩形窗框线（圆角玻璃外那圈歪的黑边），关闭按钮改由 SwiftUI 画在玻璃内。
            win = GlassPanelWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
        } else {
            win = NSWindow(contentRect: rect, styleMask: [.titled, .closable, .fullSizeContentView],
                           backing: .buffered, defer: false)
            win.titlebarAppearsTransparent = true
            win.titleVisibility = .hidden
            win.standardWindowButton(.miniaturizeButton)?.isHidden = true
            win.standardWindowButton(.zoomButton)?.isHidden = true
        }
        win.title = title
        win.isMovableByWindowBackground = true
        win.isReleasedWhenClosed = false
        win.backgroundColor = .clear
        win.isOpaque = false
        win.appearance = NSApp.appearance        // 应用里选了浅色/深色时，新开的浮窗也照做

        if liquidGlass {
            // 液态玻璃：窗口底完全透明，玻璃由 SwiftUI 根视图的 .glassEffect 绘制（能折射窗口后的壁纸）。
            // 这里再垫 NSVisualEffectView + 底色会把玻璃盖成一块不透明的灰板。
            let clear = NSView(frame: NSRect(x: 0, y: 0, width: width, height: height))
            clear.wantsLayer = true
            clear.layer?.backgroundColor = NSColor.clear.cgColor
            clear.layer?.cornerRadius = 26
            clear.layer?.cornerCurve = .continuous
            clear.layer?.masksToBounds = true
            clear.autoresizingMask = [.width, .height]
            win.contentView = clear
            return (win, clear)
        }

        let content = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        content.material = .popover
        content.blendingMode = .behindWindow
        content.state = .active
        content.wantsLayer = true
        content.layer?.cornerRadius = 12
        content.layer?.masksToBounds = true
        content.autoresizingMask = [.width, .height]
        win.contentView = content

        let backdrop = FloatingPanelBackdropView(frame: content.bounds)
        backdrop.autoresizingMask = [.width, .height]
        content.addSubview(backdrop)

        if showsTitle {
            let titleLabel = NSTextField(labelWithString: title)
            titleLabel.font = .systemFont(ofSize: 12, weight: .semibold)
            titleLabel.textColor = .labelColor
            titleLabel.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(titleLabel)
            NSLayoutConstraint.activate([
                titleLabel.centerXAnchor.constraint(equalTo: content.centerXAnchor),
                titleLabel.topAnchor.constraint(equalTo: content.topAnchor, constant: 7),
            ])
        }
        return (win, content)
    }
}

// MARK: - 列表列对齐（搜索窗口、管理窗口等所有列表页共用）

/// 各列表页共用一套列规则：
/// - 文本列左对齐、数值列右对齐，均用等宽数字字体，位数变化不移动其它列；
/// - 单元格内容的左右留白统一为 `inset`，表头标题补齐到同一留白，
///   因此表头与它下面的内容严格同一条竖线起止（默认表头标题自带约 2pt 留白，需补差）。
enum ListStyle {
    static let inset: CGFloat = 6                 // 单元格内容与表头标题共用的左右留白
    static let headerSlack: CGFloat = 2           // 系统表头单元格框比内容单元格框每侧多出的宽度
    static let headerFont = NSFont.systemFont(ofSize: 11, weight: .medium)
    static let nameFont = NSFont.systemFont(ofSize: 13, weight: .medium)
    static let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let noteFont = NSFont.systemFont(ofSize: 11)

    /// 富余宽度给指定文本列（各列表页都是「名称」列），其余列保持自然宽度：
    /// 这样数值列永远紧凑右对齐，不会因为窗口变宽而被拉开，页面之间列位置规则一致。
    static func fillWidth(_ tableView: NSTableView, flexColumn: String) {
        guard let clip = tableView.enclosingScrollView?.contentView, clip.bounds.width > 0,
              tableView.tableColumns.count > 1,
              let flex = tableView.tableColumns.first(where: { $0.identifier.rawValue == flexColumn })
        else { return }
        // 用 clip 的可视宽度（而不是 contentSize）：开着系统滚动条时 contentSize 会多扣一条横向滚动条，
        // 导致列宽和小于可视宽度、右侧留出一条空白。
        let visible = clip.bounds.width
        let spacing = tableView.intercellSpacing.width * CGFloat(max(0, tableView.tableColumns.count - 1))
        let others = tableView.tableColumns.reduce(CGFloat(0)) { $0 + ($1 === flex ? 0 : $1.width) }
        var width = max(flex.minWidth, visible - spacing - others)
        if abs(flex.width - width) > 0.5 { flex.width = width }
        if abs(tableView.frame.width - visible) > 0.5 { tableView.frame.size.width = visible }
        // 单元格相对表视图左边缘还有一段固定内衬（由表格样式决定），
        // 先按可视宽度试算，再用末列实际位置扣掉越界量，避免末尾列被切掉。
        let overflow = tableView.rect(ofColumn: tableView.tableColumns.count - 1).maxX
            - tableView.intercellSpacing.width - tableView.frame.width
        if overflow > 0.5 {
            width = max(flex.minWidth, width - overflow)
            if abs(flex.width - width) > 0.5 { flex.width = width }
        }
    }

    /// 建列：一次写好表头对齐与列宽，表头用 ListHeaderCell 与内容同边
    static func column(_ id: String, _ title: String, width: CGFloat,
                       align: NSTextAlignment = .left, minWidth: CGFloat? = nil) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
        column.title = title
        column.width = width
        column.minWidth = minWidth ?? width
        let header = ListHeaderCell()
        header.stringValue = title
        header.alignment = align
        header.font = headerFont
        column.headerCell = header
        return column
    }

    /// 建单元格：对齐方式、留白、字体统一由这里决定，页面侧只给文案与颜色
    static func cell(_ text: String, align: NSTextAlignment = .left,
                     font: NSFont? = nil, color: NSColor = .labelColor,
                     editable: Bool = false) -> NSTableCellView {
        let cell = NSTableCellView()
        let label = NSTextField(labelWithString: text)
        label.font = font ?? (align == .left ? nameFont : numberFont)
        label.textColor = color
        label.alignment = align
        label.maximumNumberOfLines = 1
        label.lineBreakMode = .byTruncatingTail
        label.isEditable = editable
        label.toolTip = text
        cell.textField = label
        cell.addSubview(label)
        label.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset),
            label.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset),
            label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
        return cell
    }
}

/// 跟随容器宽度重算列宽：滚动条出现／消失、窗口缩放都会改变可视宽度，都要重算，
/// 否则列宽和会小于可视宽度（右侧留空白）或大于可视宽度（末尾列被切掉）。
final class ListWidthFiller {
    private let tableView: NSTableView
    private let flexColumn: String
    private var token: NSObjectProtocol?

    init(_ tableView: NSTableView, flexColumn: String) {
        self.tableView = tableView
        self.flexColumn = flexColumn
        apply()
        if let clip = tableView.enclosingScrollView?.contentView {
            token = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification,
                                                           object: clip, queue: .main) { [weak self] _ in
                self?.apply()
            }
        }
    }

    deinit { if let token { NotificationCenter.default.removeObserver(token) } }

    func apply() { ListStyle.fillWidth(tableView, flexColumn: flexColumn) }
}

/// 表头标题自绘：系统表头单元格框比内容单元格每侧宽 2pt（首列左侧还多含一段表格内留白），
/// 直接让系统画标题，左对齐列的内容会比表头右缩、右对齐列的内容会比表头左缩。
/// 这里按内容单元格的实际位置反推留白来画标题，让表头与它下面的内容严格落在同一条竖线上。
final class ListHeaderCell: NSTableHeaderCell {
    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        var lead = ListStyle.inset + ListStyle.headerSlack
        let trail = lead
        if let header = controlView as? NSTableHeaderView, let table = header.tableView,
           let index = table.tableColumns.firstIndex(where: { $0.headerCell === self }), index == 0 {
            lead += table.intercellSpacing.width      // 首列：表头框左侧额外包含这一段
        }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font ?? ListStyle.headerFont,
            .foregroundColor: NSColor.secondaryLabelColor,
        ]
        let title = stringValue as NSString
        let size = title.size(withAttributes: attrs)
        let x: CGFloat
        switch alignment {
        case .right:  x = cellFrame.maxX - trail - size.width
        case .center: x = (cellFrame.minX + lead + cellFrame.maxX - trail) / 2 - size.width / 2
        default:      x = cellFrame.minX + lead
        }
        title.draw(at: NSPoint(x: x, y: cellFrame.midY - size.height / 2), withAttributes: attrs)
    }
}

// MARK: - 液态玻璃详情页组件

@available(macOS 26.0, *)
func makeGlass(_ base: Glass, tint: Color?, interactive: Bool) -> Glass {
    var g = base
    if let tint { g = g.tint(tint) }
    if interactive { g = g.interactive() }
    return g
}

private struct WindowGlassSurfaceModifier: ViewModifier {
    let radius: CGFloat
    @ObservedObject private var state = AppAppearanceState.shared
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        let opacity = min(max(state.bgOpacity, 0), 1)
        let isDark = colorScheme == .dark
        // 使用确定的 sRGB 深/浅底色，避免深色模式 100% 时 windowBackgroundColor 受玻璃材质影响发灰或透底
        let solidBase = isDark
            ? Color(red: 0.11, green: 0.11, blue: 0.12)
            : Color(red: 0.96, green: 0.96, blue: 0.97)
        let isFullSolid = opacity >= 0.98
        let tintAlpha = isFullSolid ? 1.0 : AppAppearanceState.smoothTintAlpha(for: opacity)
        let blurWeight = AppAppearanceState.smoothBlurWeight(for: opacity)
        let borderAlpha = 0.36 + opacity * 0.32

        content
            .saturation(state.monoMode ? 0 : 1)
            .background {
                ZStack {
                    if !isFullSolid {
                        if #available(macOS 26.0, *) {
                            // 底层保持 .clear 玻璃，上层叠加 .regular 毛玻璃并随滑块平滑淡入，既保留高斯模糊又无硬跳变
                            Color.clear.glassEffect(.clear, in: shape)
                            if blurWeight > 0.005 {
                                Color.clear.glassEffect(.regular, in: shape)
                                    .opacity(blurWeight)
                            }
                        } else {
                            shape.fill(.ultraThinMaterial)
                        }
                    }
                    if tintAlpha > 0.005 {
                        shape.fill(solidBase.opacity(tintAlpha))
                    }
                }
            }
            .clipShape(shape)
            .overlay(
                shape.strokeBorder(Color(NSColor.separatorColor).opacity(borderAlpha), lineWidth: 1)
            )
    }
}

extension View {
    /// 玻璃胶囊：悬浮控件（按钮 / 分段 / 板块 chip）统一用它。
    @ViewBuilder
    func liquidGlassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        if #available(macOS 26.0, *) {
            glassEffect(makeGlass(.regular, tint: tint, interactive: interactive), in: Capsule())
        } else {
            background(.ultraThinMaterial, in: Capsule())
        }
    }

    /// 整窗玻璃底：背景层随 AppAppearanceState.shared.bgOpacity 实时调节透明度，
    /// 内容文字与图表保持 100% 锐利不发虚。
    func windowGlassSurface(radius: CGFloat = 26) -> some View {
        modifier(WindowGlassSurfaceModifier(radius: radius))
    }

    /// 内容衬底：指标小片、图表底板。故意不叠玻璃，避免玻璃叠玻璃发灰。
    func contentPlate(radius: CGFloat = 12, opacity: Double = 0.05, stroke: Double = 0) -> some View {
        background(Color(NSColor.labelColor).opacity(opacity),
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .stroke(Color(NSColor.labelColor).opacity(stroke), lineWidth: 1)
            )
    }

    /// 分区之间的细分隔线：内容直接铺在窗口玻璃上，靠它分段。
    var sectionRule: some View {
        Rectangle()
            .fill(Color(NSColor.separatorColor).opacity(0.42))
            .frame(height: 1)
    }
}

/// 分区标题（右侧可带一行次要读数）。
struct GlassSectionTitle: View {
    let text: String
    var trailing: String? = nil

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
            Spacer(minLength: 6)
            if let trailing {
                Text(trailing)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// 玻璃胶囊操作按钮（加自选 / 钉桌面 / 雪球 / 展开全部）。
struct GlassPillButton: View {
    let title: String
    var systemImage: String? = nil
    var active: Bool = false
    var disabled: Bool = false
    /// 窄窗标题条用：只显示图标（title 转为悬停提示），把宽度让给股票名称。
    var iconOnly: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: iconOnly ? 11 : 10, weight: .semibold))
                }
                if !iconOnly {
                    Text(title)
                        .font(.system(size: 11, weight: active ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
            }
            .foregroundStyle(disabled ? Color.secondary : Color.primary)
            .padding(.horizontal, iconOnly ? 0 : 9)
            .frame(width: iconOnly ? 26 : nil, height: 24)
            .liquidGlassCapsule(tint: active ? Color.accentColor.opacity(0.32) : nil, interactive: !disabled)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(title)
    }
}

/// 玻璃分段切换器（分时 / 15分 / 60分 / 日K / 周K / 月K），选中项是一枚带色玻璃胶囊。
struct GlassSegmentPicker: View {
    let titles: [String]
    let enabled: [Bool]
    let selected: Int
    let onSelect: (Int) -> Void
    @Namespace private var ns

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(titles.enumerated()), id: \.offset) { idx, title in
                let on = selected == idx
                let ok = enabled.indices.contains(idx) ? enabled[idx] : true
                Button {
                    if ok { onSelect(idx) }
                } label: {
                    tabLabel(title, on: on, ok: ok, idx: idx)
                }
                .buttonStyle(.plain)
                .disabled(!ok)
            }
        }
        .padding(3)
        .background(Color(NSColor.labelColor).opacity(0.06), in: Capsule())
    }

    /// 只有选中项是玻璃胶囊，未选中项是纯文字——六枚全铺玻璃会糊成一排白按钮。
    @ViewBuilder
    private func tabLabel(_ title: String, on: Bool, ok: Bool, idx: Int) -> some View {
        let base = Text(title)
            .font(.system(size: 11, weight: on ? .semibold : .medium))
            .foregroundStyle(ok ? Color.primary : Color.secondary.opacity(0.38))
            .frame(maxWidth: .infinity)
            .frame(height: 24)
            .contentShape(Rectangle())
        if on {
            base
                .liquidGlassCapsule(tint: Color.accentColor.opacity(0.32))
                .glassEffectID(idx, in: ns)
        } else {
            base
        }
    }
}

/// 指标小片：标题在上、数值在下，等宽数字不抖。
struct GlassStatTile: View {
    let title: String
    let value: String
    var valueColor: Color = .primary
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(title)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 8.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            Text(value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .contentPlate(radius: 11, opacity: 0.05, stroke: 0)
    }
}

/// 上报标题条 / 滚动内容的自然高度，供窗口自适应（消掉底部空白）。
// MARK: - 矢量图标（template 图像，随系统深浅色自适应）

enum BarIcon {
    static func image(_ name: String, size: CGFloat = 15) -> NSImage? {
        let img = NSImage(size: NSSize(width: size, height: size), flipped: true) { _ in
            // 统一按 16×16 逻辑画布等比缩放，确保 11pt–16pt 任意尺寸笔画粗细与对齐一致
            if name != "dot" {
                let xf = NSAffineTransform()
                xf.scaleX(by: size / 16.0, yBy: size / 16.0)
                xf.concat()
            }
            NSColor.black.setStroke()
            NSColor.black.setFill()
            switch name {
            case "glimpse":
                // 余光品牌图标：极简弧形眼眸轮廓 + 三段上升脉冲
                let upper = NSBezierPath()
                upper.move(to: NSPoint(x: 1.4, y: 8.6))
                upper.curve(to: NSPoint(x: 14.6, y: 8.6),
                            controlPoint1: NSPoint(x: 4.5, y: 2.8),
                            controlPoint2: NSPoint(x: 11.5, y: 2.8))
                upper.lineWidth = 1.55
                upper.lineCapStyle = .round
                upper.stroke()
                let lower = NSBezierPath()
                lower.move(to: NSPoint(x: 2.6, y: 9.8))
                lower.curve(to: NSPoint(x: 13.4, y: 9.8),
                            controlPoint1: NSPoint(x: 5.2, y: 12.6),
                            controlPoint2: NSPoint(x: 10.8, y: 12.6))
                lower.lineWidth = 1.25
                lower.lineCapStyle = .round
                lower.stroke()
                NSBezierPath(roundedRect: NSRect(x: 5.3, y: 8.1, width: 1.5, height: 2.5), xRadius: 0.75, yRadius: 0.75).fill()
                NSBezierPath(roundedRect: NSRect(x: 7.4, y: 6.7, width: 1.5, height: 3.9), xRadius: 0.75, yRadius: 0.75).fill()
                NSBezierPath(roundedRect: NSRect(x: 9.5, y: 5.2, width: 1.5, height: 5.4), xRadius: 0.75, yRadius: 0.75).fill()
            case "chart":
                // 三根圆角 K 线蜡烛（圆端影线 + 平衡实体），flipped 坐标 y 向下
                let candles: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
                    (2.2, 6.2, 4.4, 3.6, 12.4),
                    (6.8, 4.2, 5.4, 2.0, 11.6),
                    (11.4, 5.4, 5.8, 3.2, 13.2),
                ]
                for (x, by, bh, wt, wb) in candles {
                    let wick = NSBezierPath()
                    wick.move(to: NSPoint(x: x + 1.2, y: wt))
                    wick.line(to: NSPoint(x: x + 1.2, y: wb))
                    wick.lineWidth = 1.15
                    wick.lineCapStyle = .round
                    wick.stroke()
                    NSBezierPath(roundedRect: NSRect(x: x, y: by, width: 2.4, height: bh), xRadius: 0.9, yRadius: 0.9).fill()
                }
            case "trend":
                // 流畅上扬趋势折线 + 圆端开箭头
                let p = NSBezierPath()
                p.move(to: NSPoint(x: 1.8, y: 11.8))
                p.line(to: NSPoint(x: 5.6, y: 7.8))
                p.line(to: NSPoint(x: 8.6, y: 9.8))
                p.line(to: NSPoint(x: 13.6, y: 4.0))
                p.lineWidth = 1.65
                p.lineCapStyle = .round
                p.lineJoinStyle = .round
                p.stroke()
                let arrow = NSBezierPath()
                arrow.move(to: NSPoint(x: 10.2, y: 3.8))
                arrow.line(to: NSPoint(x: 14.0, y: 3.8))
                arrow.line(to: NSPoint(x: 14.0, y: 7.6))
                arrow.lineWidth = 1.65
                arrow.lineCapStyle = .round
                arrow.lineJoinStyle = .round
                arrow.stroke()
            case "fish":
                // 新版摸鱼图标：优雅流线型几何小鱼 + 分叉尾鳍 + evenOdd 真正镂空眼睛（template 友好）
                let fish = NSBezierPath()
                fish.move(to: NSPoint(x: 1.4, y: 8.0))
                fish.curve(to: NSPoint(x: 10.6, y: 7.2),
                           controlPoint1: NSPoint(x: 3.2, y: 3.8),
                           controlPoint2: NSPoint(x: 8.0, y: 3.9))
                fish.curve(to: NSPoint(x: 14.3, y: 4.5),
                           controlPoint1: NSPoint(x: 11.9, y: 6.4),
                           controlPoint2: NSPoint(x: 13.4, y: 4.7))
                fish.curve(to: NSPoint(x: 12.7, y: 8.0),
                           controlPoint1: NSPoint(x: 14.6, y: 5.5),
                           controlPoint2: NSPoint(x: 13.4, y: 7.1))
                fish.curve(to: NSPoint(x: 14.3, y: 11.5),
                           controlPoint1: NSPoint(x: 13.4, y: 8.9),
                           controlPoint2: NSPoint(x: 14.6, y: 10.5))
                fish.curve(to: NSPoint(x: 10.6, y: 8.8),
                           controlPoint1: NSPoint(x: 13.4, y: 11.3),
                           controlPoint2: NSPoint(x: 11.9, y: 9.6))
                fish.curve(to: NSPoint(x: 1.4, y: 8.0),
                           controlPoint1: NSPoint(x: 8.0, y: 12.1),
                           controlPoint2: NSPoint(x: 3.2, y: 12.2))
                fish.close()
                fish.appendOval(in: NSRect(x: 3.6, y: 6.4, width: 1.7, height: 1.7))
                fish.windingRule = .evenOdd
                fish.fill()
            case "wave":
                // 微澜：极简双波浪（低调摸鱼占位）
                for yBase in [6.0, 10.4] as [CGFloat] {
                    let w = NSBezierPath()
                    w.move(to: NSPoint(x: 1.8, y: yBase))
                    w.curve(to: NSPoint(x: 8.0, y: yBase),
                            controlPoint1: NSPoint(x: 3.8, y: yBase - 2.6),
                            controlPoint2: NSPoint(x: 6.0, y: yBase + 2.6))
                    w.curve(to: NSPoint(x: 14.2, y: yBase),
                            controlPoint1: NSPoint(x: 10.0, y: yBase - 2.6),
                            controlPoint2: NSPoint(x: 12.2, y: yBase + 2.6))
                    w.lineWidth = 1.55
                    w.lineCapStyle = .round
                    w.stroke()
                }
            case "dot":
                // 圆点本身很小，画布不需要按 15pt 占位；状态栏会传更小的 size，
                // 这里让圆点尽量填满画布，边缘留 1pt 透明边。
                let diameter = min(4, max(2, size - 2))
                let origin = (size - diameter) / 2
                NSBezierPath(ovalIn: NSRect(x: origin, y: origin,
                                            width: diameter, height: diameter)).fill()
            case "search":
                let ring = NSBezierPath(ovalIn: NSRect(x: 2.2, y: 2.2, width: 7.6, height: 7.6))
                ring.lineWidth = 1.6
                ring.stroke()
                let handle = NSBezierPath()
                handle.move(to: NSPoint(x: 9.6, y: 9.6))
                handle.line(to: NSPoint(x: 13.6, y: 13.6))
                handle.lineWidth = 1.6
                handle.lineCapStyle = .round
                handle.stroke()
            case "list":
                let p = NSBezierPath()
                for y in [3.5, 8.0, 12.5] {
                    p.move(to: NSPoint(x: 2.5, y: y))
                    p.line(to: NSPoint(x: 13.5, y: y))
                }
                p.lineWidth = 1.6
                p.lineCapStyle = .round
                p.stroke()
            case "refresh":
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: 8, y: 8), radius: 5.2,
                              startAngle: -35, endAngle: 275, clockwise: false)
                arc.lineWidth = 1.6
                arc.lineCapStyle = .round
                arc.stroke()
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: 12.8, y: 1.6))
                tri.line(to: NSPoint(x: 14.6, y: 5.4))
                tri.line(to: NSPoint(x: 10.6, y: 5.2))
                tri.close()
                tri.fill()
            case "power":
                let line = NSBezierPath()
                line.move(to: NSPoint(x: 8, y: 2.2))
                line.line(to: NSPoint(x: 8, y: 7.4))
                line.lineWidth = 1.6
                line.lineCapStyle = .round
                line.stroke()
                let arc = NSBezierPath()
                arc.appendArc(withCenter: NSPoint(x: 8, y: 8.4), radius: 5.0,
                              startAngle: 55, endAngle: 125, clockwise: true)
                arc.lineWidth = 1.6
                arc.lineCapStyle = .round
                arc.stroke()
            case "folder":
                // 文件夹：底部本体 + 左上标签
                let tab = NSBezierPath(roundedRect: NSRect(x: 2.4, y: 2.6, width: 5.6, height: 3.2),
                                       xRadius: 1.2, yRadius: 1.2)
                tab.fill()
                let body = NSBezierPath(roundedRect: NSRect(x: 1.4, y: 4.6, width: 13.2, height: 8.4),
                                        xRadius: 1.8, yRadius: 1.8)
                body.fill()
            case "theme-light":
                // 太阳：圆 + 八道光芒
                NSBezierPath(ovalIn: NSRect(x: 5.6, y: 5.6, width: 4.8, height: 4.8)).fill()
                let rays = NSBezierPath()
                for index in 0..<8 {
                    let angle = Double(index) * .pi / 4
                    let inner: CGFloat = 4.6, outer: CGFloat = 6.6
                    rays.move(to: NSPoint(x: 8 + cos(angle) * inner, y: 8 + sin(angle) * inner))
                    rays.line(to: NSPoint(x: 8 + cos(angle) * outer, y: 8 + sin(angle) * outer))
                }
                rays.lineWidth = 1.4
                rays.lineCapStyle = .round
                rays.stroke()
            case "theme-dark":
                // 月亮：两个圆做偶奇填充挖出月牙
                let moon = NSBezierPath(ovalIn: NSRect(x: 2.6, y: 2.6, width: 10.4, height: 10.4))
                moon.appendOval(in: NSRect(x: 6.0, y: 1.2, width: 10.4, height: 10.4))
                moon.windingRule = .evenOdd
                moon.fill()
            case "theme-auto":
                // 跟随系统：圆圈 + 左半边实心
                let disc = NSBezierPath()
                disc.appendArc(withCenter: NSPoint(x: 8, y: 8), radius: 5.2, startAngle: 90, endAngle: 270, clockwise: true)
                disc.close()
                disc.fill()
                let ring = NSBezierPath(ovalIn: NSRect(x: 2.8, y: 2.8, width: 10.4, height: 10.4))
                ring.lineWidth = 1.4
                ring.stroke()
            case "bell":
                // 铃铛：钟身（上半圆弧）+ 底沿 + 铃舌
                let bell = NSBezierPath()
                bell.move(to: NSPoint(x: 3.7, y: 10.4))
                bell.line(to: NSPoint(x: 4.3, y: 6.2))
                bell.curve(to: NSPoint(x: 11.7, y: 6.2),
                           controlPoint1: NSPoint(x: 4.3, y: 2.4),
                           controlPoint2: NSPoint(x: 11.7, y: 2.4))
                bell.line(to: NSPoint(x: 12.3, y: 10.4))
                bell.close()
                bell.fill()
                NSBezierPath(rect: NSRect(x: 2.7, y: 10.6, width: 10.6, height: 1.4)).fill()
                NSBezierPath(ovalIn: NSRect(x: 6.9, y: 12.9, width: 2.2, height: 2.0)).fill()
            case "sliders":
                // 调节滑杆：三条横线各带一个圆点
                let p = NSBezierPath()
                for y in [3.5, 8.0, 12.5] {
                    p.move(to: NSPoint(x: 2.2, y: y))
                    p.line(to: NSPoint(x: 13.8, y: y))
                }
                p.lineWidth = 1.5
                p.lineCapStyle = .round
                p.stroke()
                for (y, dotX) in [(3.5, 10.5), (8.0, 4.5), (12.5, 8.5)] {
                    NSBezierPath(ovalIn: NSRect(x: dotX - 2, y: y - 2, width: 4, height: 4)).fill()
                }
            default:
                return false
            }
            return true
        }
        img.isTemplate = true
        return img
    }
}
