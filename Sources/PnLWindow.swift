import AppKit
import SwiftUI

// MARK: - 每日持仓盈亏快照与资金曲线窗口

struct PnLSnapshot: Codable, Identifiable {
    var day: String          // 北京时间 YYYY-MM-DD
    var todayPL: Double
    var todayPct: Double
    var totalPL: Double?
    var totalPct: Double?
    var id: String { day }
}

struct HoldingContribution: Identifiable {
    var code: String
    var alias: String
    var shares: Double
    var marketValue: Double
    var weightPct: Double
    var todayPL: Double
    var todayPct: Double
    var totalPL: Double?
    var totalPct: Double?
    var id: String { code }
}

final class PnLHistoryStore {
    static let maxDays = 180
    static var url: URL { Config.baseDir.appendingPathComponent("pnl_history.json") }
    private(set) var items: [PnLSnapshot] = []
    private var lastWrite: Date?

    init() { load() }

    func load() {
        guard let data = try? Data(contentsOf: Self.url),
              let decoded = try? JSONDecoder().decode([PnLSnapshot].self, from: data) else {
            items = []
            return
        }
        items = decoded.sorted { $0.day < $1.day }
    }

    func record(todayPL: Double, todayPct: Double, totalPL: Double?, totalPct: Double?) {
        let day = DoNotDisturb.beijingDayKey()
        let snap = PnLSnapshot(day: day, todayPL: todayPL, todayPct: todayPct,
                               totalPL: totalPL, totalPct: totalPct)
        var changed = true
        if let idx = items.firstIndex(where: { $0.day == day }) {
            let old = items[idx]
            changed = abs(old.todayPL - snap.todayPL) > 0.01
                || abs((old.totalPL ?? 0) - (snap.totalPL ?? 0)) > 0.01
                || (old.totalPL == nil) != (snap.totalPL == nil)
            items[idx] = snap
        } else {
            items.append(snap)
            items.sort { $0.day < $1.day }
            if items.count > Self.maxDays {
                items = Array(items.suffix(Self.maxDays))
            }
        }
        guard changed else { return }
        if let lastWrite, Date().timeIntervalSince(lastWrite) < 60, items.last?.day == day {
            return
        }
        save()
    }

    func clear() {
        items = []
        try? FileManager.default.removeItem(at: Self.url)
    }

    private func save() {
        lastWrite = Date()
        try? FileManager.default.createDirectory(at: Config.baseDir, withIntermediateDirectories: true)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? enc.encode(items) else { return }
        try? data.write(to: Self.url, options: [.atomic])
    }
}

private final class PnLPageModel: ObservableObject {
    @Published var items: [PnLSnapshot] = []
    @Published var holdings: [HoldingContribution] = []
    @Published var mode: Int = 0   // 0=今日盈亏 1=总盈亏 2=持仓分布
    @Published var holdingSort: Int = 0   // 0=仓位占比 1=今日盈亏 2=总盈亏
    @Published var hovered: PnLSnapshot?
    @Published var upColor: NSColor = .systemRed
    @Published var downColor: NSColor = .systemGreen
    weak var controller: PnLHistoryWindowController?
}

private final class PnLCurveNSView: NSView {
    var points: [(day: String, value: Double, pct: Double?)] = [] {
        didSet { needsDisplay = true }
    }
    var upColor: NSColor = .systemRed { didSet { needsDisplay = true } }
    var downColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    var onHover: ((Int?) -> Void)?
    private var hoverIndex: Int? { didSet { if oldValue != hoverIndex { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !points.isEmpty else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let plot = bounds.insetBy(dx: 8, dy: 16)
        guard plot.width > 10 else { return }
        let idx: Int
        if points.count == 1 {
            idx = 0
        } else {
            let ratio = min(max((pt.x - plot.minX) / plot.width, 0), 1)
            idx = min(points.count - 1, max(0, Int(round(ratio * CGFloat(points.count - 1)))))
        }
        if hoverIndex != idx {
            hoverIndex = idx
            onHover?(idx)
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil {
            hoverIndex = nil
            onHover?(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let rect = bounds.insetBy(dx: 8, dy: 16)
        guard !points.isEmpty, rect.width > 10, rect.height > 10 else {
            let tip = "暂无盈亏快照记录" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let sz = tip.size(withAttributes: attrs)
            tip.draw(at: NSPoint(x: bounds.midX - sz.width / 2, y: bounds.midY - sz.height / 2), withAttributes: attrs)
            return
        }
        var lo = points.map(\.value).min() ?? 0
        var hi = points.map(\.value).max() ?? 0
        lo = min(lo, 0)
        hi = max(hi, 0)
        let span = max(hi - lo, 1)
        func pt(_ i: Int, _ v: Double) -> NSPoint {
            let x = points.count == 1
                ? rect.midX
                : rect.minX + CGFloat(i) / CGFloat(points.count - 1) * rect.width
            let y = rect.minY + CGFloat((v - lo) / span) * rect.height
            return NSPoint(x: x, y: y)
        }
        let zeroY = pt(0, 0).y
        let zeroLine = NSBezierPath()
        zeroLine.setLineDash([3, 3], count: 2, phase: 0)
        zeroLine.move(to: NSPoint(x: rect.minX, y: zeroY))
        zeroLine.line(to: NSPoint(x: rect.maxX, y: zeroY))
        NSColor.tertiaryLabelColor.setStroke()
        zeroLine.lineWidth = 0.8
        zeroLine.stroke()

        let lastVal = points.last?.value ?? 0
        let lineColor = lastVal >= 0 ? upColor : downColor

        if points.count >= 2 {
            let path = NSBezierPath()
            path.move(to: pt(0, points[0].value))
            for i in 1..<points.count { path.line(to: pt(i, points[i].value)) }
            if let fill = path.copy() as? NSBezierPath {
                fill.line(to: NSPoint(x: rect.maxX, y: zeroY))
                fill.line(to: NSPoint(x: rect.minX, y: zeroY))
                fill.close()
                if let grad = NSGradient(starting: lineColor.withAlphaComponent(0.22),
                                         ending: lineColor.withAlphaComponent(0.02)) {
                    grad.draw(in: fill, angle: -90)
                }
            }
            lineColor.setStroke()
            path.lineWidth = 1.6
            path.lineJoinStyle = .round
            path.stroke()
        }

        for (i, item) in points.enumerated() where points.count <= 20 || i == points.count - 1 || i == hoverIndex {
            let p = pt(i, item.value)
            let c = item.value >= 0 ? upColor : downColor
            c.setFill()
            let r: CGFloat = (i == hoverIndex) ? 3.8 : 2.2
            NSBezierPath(ovalIn: NSRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)).fill()
        }

        if let idx = hoverIndex, points.indices.contains(idx) {
            let p = pt(idx, points[idx].value)
            let vLine = NSBezierPath()
            vLine.setLineDash([2, 2], count: 2, phase: 0)
            vLine.move(to: NSPoint(x: p.x, y: rect.minY))
            vLine.line(to: NSPoint(x: p.x, y: rect.maxY))
            NSColor.labelColor.withAlphaComponent(0.3).setStroke()
            vLine.lineWidth = 0.8
            vLine.stroke()
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        if let first = points.first, let last = points.last {
            let d0 = String(first.day.suffix(5)) as NSString
            let d1 = String(last.day.suffix(5)) as NSString
            d0.draw(at: NSPoint(x: rect.minX, y: 2), withAttributes: attrs)
            if points.count > 1 {
                let w = d1.size(withAttributes: attrs).width
                d1.draw(at: NSPoint(x: rect.maxX - w, y: 2), withAttributes: attrs)
            }
        }
    }
}

private struct PnLCurveRepresentable: NSViewRepresentable {
    var points: [(day: String, value: Double, pct: Double?)]
    var upColor: NSColor
    var downColor: NSColor
    var onHover: (Int?) -> Void

    func makeNSView(context: Context) -> PnLCurveNSView {
        let v = PnLCurveNSView()
        v.onHover = onHover
        return v
    }

    func updateNSView(_ v: PnLCurveNSView, context: Context) {
        v.onHover = onHover
        v.upColor = upColor
        v.downColor = downColor
        v.points = points
    }
}

private struct PnLHistoryView: View {
    @ObservedObject var model: PnLPageModel

    private var series: [(day: String, value: Double, pct: Double?, raw: PnLSnapshot)] {
        if model.mode == 1 {
            return model.items.compactMap { s in
                guard let tp = s.totalPL else { return nil }
                return (s.day, tp, s.totalPct, s)
            }
        }
        return model.items.map { ($0.day, $0.todayPL, $0.todayPct, $0) }
    }

    var body: some View {
        let pts = series
        let vals = pts.map(\.value)
        let latest = vals.last
        let maxV = vals.max()
        let minV = vals.min()
        let focus = model.hovered.flatMap { h in pts.first { $0.day == h.day } } ?? pts.last

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.controller?.closePanel() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .liquidGlassCapsule(interactive: true)
                }
                .buttonStyle(.plain)
                .help("关闭（ESC）")
                Text("盈亏曲线")
                    .font(.system(size: 14, weight: .semibold))
                Spacer(minLength: 4)
                GlassSegmentPicker(
                    titles: ["今日盈亏", "总盈亏", "持仓分布"],
                    enabled: [true, true, true],
                    selected: model.mode,
                    onSelect: { model.mode = $0; model.hovered = nil }
                )
                .frame(width: 210)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 8)
            .overlay(alignment: .bottom) { sectionRule }
            .contentShape(Rectangle())
            .simultaneousGesture(
                DragGesture(minimumDistance: 2).onChanged { _ in
                    guard let win = model.controller?.window, let ev = NSApp.currentEvent else { return }
                    win.performDrag(with: ev)
                }
            )

            if model.mode == 2 {
                holdingsPane
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 6) {
                        GlassStatTile(title: "记录天数", value: "\(pts.count) 天")
                        GlassStatTile(
                            title: model.mode == 0 ? "最新日盈亏" : "最新总盈亏",
                            value: latest.map { String(format: "%+.0f", $0) } ?? "—",
                            valueColor: color(for: latest)
                        )
                        GlassStatTile(
                            title: "最高",
                            value: maxV.map { String(format: "%+.0f", $0) } ?? "—",
                            valueColor: color(for: maxV)
                        )
                        GlassStatTile(
                            title: "最低",
                            value: minV.map { String(format: "%+.0f", $0) } ?? "—",
                            valueColor: color(for: minV)
                        )
                    }

                    PnLCurveRepresentable(
                        points: pts.map { ($0.day, $0.value, $0.pct) },
                        upColor: model.upColor,
                        downColor: model.downColor,
                        onHover: { idx in
                            if let idx, pts.indices.contains(idx) {
                                model.hovered = pts[idx].raw
                            } else {
                                model.hovered = nil
                            }
                        }
                    )
                    .frame(height: 156)
                    .padding(6)
                    .contentPlate(radius: 14, opacity: 0.045)

                    HStack(spacing: 8) {
                        if let focus {
                            Text(focus.day)
                                .font(.system(size: 11, weight: .medium).monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(String(format: "%+.2f", focus.value))
                                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                .foregroundStyle(color(for: focus.value))
                            if let p = focus.pct {
                                Text(String(format: "(%+.2f%%)", p))
                                    .font(.system(size: 10.5).monospacedDigit())
                                    .foregroundStyle(color(for: focus.value))
                            }
                        } else {
                            Text("有持仓记录后，每天自动保存一条盈亏快照")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .frame(minHeight: 16)
                }
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Color.clear)
        .windowGlassSurface()
    }

    private var sortedHoldings: [HoldingContribution] {
        switch model.holdingSort {
        case 1: return model.holdings.sorted { $0.todayPL > $1.todayPL }
        case 2: return model.holdings.sorted { ($0.totalPL ?? -.infinity) > ($1.totalPL ?? -.infinity) }
        default: return model.holdings.sorted { $0.weightPct > $1.weightPct }
        }
    }

    private var holdingsPane: some View {
        let rows = sortedHoldings
        let totalVal = rows.reduce(0.0) { $0 + $1.marketValue }
        let todaySum = rows.reduce(0.0) { $0 + $1.todayPL }
        let totalSumVals = rows.compactMap(\.totalPL)
        let totalSum: Double? = totalSumVals.isEmpty ? nil : totalSumVals.reduce(0, +)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                GlassStatTile(title: "持仓市值", value: totalVal > 0 ? fmtBig(totalVal) : "—")
                GlassStatTile(title: "今日贡献", value: rows.isEmpty ? "—" : String(format: "%+.0f", todaySum), valueColor: color(for: todaySum))
                GlassStatTile(title: "累计贡献", value: totalSum.map { String(format: "%+.0f", $0) } ?? "—", valueColor: color(for: totalSum))
                GlassStatTile(title: "持仓标的", value: "\(rows.count) 只")
            }

            HStack(spacing: 6) {
                Text("排序")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                ForEach([(0, "仓位占比"), (1, "今日盈亏"), (2, "总盈亏")], id: \.0) { idx, title in
                    let on = model.holdingSort == idx
                    Button(title) { model.holdingSort = idx }
                        .font(.system(size: 10, weight: on ? .semibold : .regular))
                        .buttonStyle(.plain)
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .padding(.horizontal, 7)
                        .frame(height: 18)
                        .liquidGlassCapsule(tint: on ? Color.accentColor.opacity(0.28) : nil, interactive: true)
                }
                Spacer()
            }

            if rows.isEmpty {
                Spacer()
                HStack {
                    Spacer()
                    Text("暂无有效持仓数据")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                Spacer()
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 5) {
                        ForEach(rows) { row in
                            let val = model.holdingSort == 2 ? row.totalPL : row.todayPL
                            let pct = model.holdingSort == 2 ? row.totalPct : row.todayPct
                            let c = color(for: val)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(row.alias)
                                        .font(.system(size: 11, weight: .medium))
                                        .lineLimit(1)
                                    Text(String(format: "%.1f%%", row.weightPct))
                                        .font(.system(size: 9.5).monospacedDigit())
                                        .foregroundStyle(.secondary)
                                    Spacer(minLength: 4)
                                    if let val {
                                        Text(String(format: "%+.0f", val))
                                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(c)
                                    } else {
                                        Text("—")
                                            .font(.system(size: 11).monospacedDigit())
                                            .foregroundStyle(.tertiary)
                                    }
                                    if let pct {
                                        Text(String(format: "(%+.1f%%)", pct))
                                            .font(.system(size: 10).monospacedDigit())
                                            .foregroundStyle(c)
                                    }
                                }
                                GeometryReader { geo in
                                    ZStack(alignment: .leading) {
                                        Capsule()
                                            .fill(Color(NSColor.labelColor).opacity(0.08))
                                            .frame(height: 4)
                                        Capsule()
                                            .fill((val ?? 0) >= 0 ? Color(model.upColor).opacity(0.62) : Color(model.downColor).opacity(0.62))
                                            .frame(width: max(3, geo.size.width * min(max(row.weightPct / 100.0, 0), 1)), height: 4)
                                    }
                                }
                                .frame(height: 4)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .contentPlate(radius: 9, opacity: 0.045)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func color(for v: Double?) -> Color {
        guard let v, abs(v) >= 0.01 else { return .primary }
        return v > 0 ? Color(model.upColor) : Color(model.downColor)
    }
}

final class PnLHistoryWindowController: NSWindowController {
    private weak var appDelegate: AppDelegate?
    private let model = PnLPageModel()
    private var keyMonitor: Any?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        let (win, content) = FloatingPanel.make(title: "盈亏曲线", width: 410, height: 320,
                                                showsTitle: false, liquidGlass: true)
        win.level = .normal
        win.hasShadow = false
        let hosting = NSHostingView(rootView: PnLHistoryView(model: model))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.layer?.cornerRadius = 26
        hosting.layer?.cornerCurve = .continuous
        hosting.layer?.masksToBounds = true
        super.init(window: win)
        model.controller = self
        content.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: content.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self, ev.window === self.window, ev.keyCode == 53 else { return ev }
            self.closePanel()
            return nil
        }
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    func closePanel() { window?.orderOut(nil) }

    func show(items: [PnLSnapshot], holdings: [HoldingContribution] = []) {
        model.items = items
        model.holdings = holdings
        model.upColor = appDelegate?.upColorPublic() ?? .systemRed
        model.downColor = appDelegate?.downColorPublic() ?? .systemGreen
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        window?.invalidateShadow()
        NSApp.activate(ignoringOtherApps: true)
    }

    func refreshIfVisible(items: [PnLSnapshot], holdings: [HoldingContribution] = []) {
        guard window?.isVisible == true else { return }
        model.items = items
        model.holdings = holdings
        model.upColor = appDelegate?.upColorPublic() ?? .systemRed
        model.downColor = appDelegate?.downColorPublic() ?? .systemGreen
    }
}
