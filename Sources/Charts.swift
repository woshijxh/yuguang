import AppKit

// MARK: - 分时数据与图表

struct MinutePoint {
    var time: String    // HHmm
    var price: Double
    var vol: Double     // 累计成交量（手）
    var avg: Double     // 均价（累计额/累计量）
}

enum MinuteChart {
    /// 指数/板块代码不绘制「均价」黄线（其 amount/(vol*100) 是成分股每股均价，与点位不在同一量纲）
    static func isIndexOrBoard(_ code: String) -> Bool {
        code.hasPrefix("sh000") || code.hasPrefix("sz399") || code.hasPrefix("sz980") || code.hasPrefix("pt")
            || code == "hkHSI" || code == "hkHSTECH"
            || code == "usDJI" || code == "usIXIC" || code == "usINX"
    }

    /// ifzq 分时接口：data.{code}.data.data = ["0930 1295.88 179 累计额", ...]
    /// 第 3 列为累计成交量（手），第 4 列为累计成交额（元）→ 均价 = 额 / (量×100)
    static func fetch(code: String, completion: @escaping ([MinutePoint]) -> Void) {
        guard let url = URL(string: "https://ifzq.gtimg.cn/appstock/app/minute/query?code=\(code)") else {
            completion([]); return
        }
        let skipAvg = isIndexOrBoard(code)
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: 分时获取失败 \(code) \(error.localizedDescription)") }
            var out: [MinutePoint] = []
            defer { DispatchQueue.main.async { completion(out) } }
            guard let data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let root = obj["data"] as? [String: Any],
                  let node = root[code] as? [String: Any],
                  let inner = node["data"] as? [String: Any],
                  let lines = inner["data"] as? [String] else { return }
            for line in lines {
                let f = line.components(separatedBy: " ")
                guard f.count >= 4,
                      let p = Double(f[1]),
                      let vol = Double(f[2]),
                      let amount = Double(f[3]) else { continue }
                // 指数/板块的点位与成交均价量纲不同，直接用点位兜底（绘图层也会跳过明显离群的均价）
                let avg = (!skipAvg && vol > 0) ? amount / (vol * 100) : p
                out.append(MinutePoint(time: f[0], price: p, vol: vol, avg: avg))
            }
        }.resume()
    }
}

/// 自绘分时走势图：价格折线 + 均价黄线 + 昨收虚线基准 + 渐变填充 + 成交量柱 + 时间/涨跌幅标注
final class MinuteChartView: NSView {
    var points: [MinutePoint] = [] {
        didSet {
            if let idx = hoverIndex, !points.indices.contains(idx) {
                hoverIndex = nil
                onHover?(nil)
            }
            needsDisplay = true
        }
    }
    var prevClose: Double = 0 { didSet { needsDisplay = true } }
    var upColor: NSColor = .systemRed { didSet { needsDisplay = true } }
    var downColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    var emptyTip: String = "暂无分时数据" { didSet { needsDisplay = true } }
    var onHover: ((MinutePoint?) -> Void)?
    private var hoverIndex: Int? { didSet { if oldValue != hoverIndex { needsDisplay = true } } }
    private var tracking: NSTrackingArea?

    /// A 股全天分钟槽位：09:30–11:30 → 0…120，13:00–15:00 → 121…241，共 242 槽。
    /// 横轴固定为全天，盘中曲线只画到当前时刻，不再把不足一天的点拉伸铺满全图。
    private static let totalSlots: CGFloat = 242
    private func slotIndex(_ time: String) -> Int? {
        guard time.count >= 4, let h = Int(time.prefix(2)), let m = Int(time.suffix(2)) else { return nil }
        let mins = h * 60 + m
        if mins >= 570 && mins <= 690 { return mins - 570 }         // 09:30–11:30
        if mins >= 780 && mins <= 900 { return 121 + mins - 780 }   // 13:00–15:00
        return nil
    }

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
        guard points.count >= 2 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let plotBounds = bounds.insetBy(dx: 4, dy: 4)
        guard plotBounds.width > 10 else { return }
        let ratio = min(max((pt.x - plotBounds.minX) / plotBounds.width, 0), 1)
        let idx: Int
        let slots = points.map { slotIndex($0.time) }
        if slots.allSatisfy({ $0 != nil }) {
            // 固定全天横轴：把鼠标位置换算成目标槽位，再找槽位最接近的数据点
            let target = Int(round(ratio * (Self.totalSlots - 1)))
            let sv = slots.compactMap { $0 }
            idx = sv.enumerated().min(by: { abs($0.element - target) < abs($1.element - target) })?.offset ?? 0
        } else {
            idx = min(points.count - 1, max(0, Int(round(ratio * CGFloat(points.count - 1)))))
        }
        if hoverIndex != idx {
            hoverIndex = idx
            onHover?(points[idx])
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil {
            hoverIndex = nil
            onHover?(nil)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 4
        let bounds = self.bounds.insetBy(dx: inset, dy: inset)
        let timeBarH: CGFloat = 13
        let volH = bounds.height * 0.18
        let priceRect = NSRect(x: bounds.minX, y: bounds.minY + timeBarH + volH + 4,
                               width: bounds.width, height: bounds.height - timeBarH - volH - 4)
        let volRect = NSRect(x: bounds.minX, y: bounds.minY + timeBarH,
                             width: bounds.width, height: volH)
        let font9 = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: font9, .foregroundColor: NSColor.secondaryLabelColor]

        guard !points.isEmpty, priceRect.width > 10, priceRect.height > 10 else {
            let tip = emptyTip as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            tip.draw(at: NSPoint(x: bounds.midX - tip.size(withAttributes: attrs).width / 2,
                                 y: bounds.midY - 6), withAttributes: attrs)
            return
        }
        let prices = points.map(\.price) + points.map(\.avg)
        var lo = (prices.min() ?? 0)
        var hi = (prices.max() ?? 0)
        if prevClose > 0 { lo = min(lo, prevClose); hi = max(hi, prevClose) }
        let range = max(hi - lo, 0.001)
        let n = CGFloat(points.count)

        // 横轴固定为全天 242 槽：每个点按真实时间落槽，盘中右侧留白，不拉伸。
        let slotOpts = points.map { slotIndex($0.time) }
        let useSlots = slotOpts.allSatisfy { $0 != nil }
        let slotVals = slotOpts.compactMap { $0 }
        func xForIndex(_ i: Int) -> CGFloat {
            if useSlots, i < slotVals.count {
                return priceRect.minX + CGFloat(slotVals[i]) / (Self.totalSlots - 1) * priceRect.width
            }
            return priceRect.minX + CGFloat(i) / max(n - 1, 1) * priceRect.width
        }
        func xy(_ i: Int, _ p: Double) -> NSPoint {
            NSPoint(x: xForIndex(i),
                    y: priceRect.minY + CGFloat((p - lo) / range) * priceRect.height)
        }

        // 淡色参考横线（四分位）
        NSColor.labelColor.withAlphaComponent(0.06).setStroke()
        for frac in [0.25, 0.5, 0.75] as [CGFloat] {
            let gy = round(priceRect.minY + priceRect.height * frac) + 0.5
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: priceRect.minX, y: gy))
            grid.line(to: NSPoint(x: priceRect.maxX, y: gy))
            grid.lineWidth = 0.6
            grid.stroke()
        }

        // 昨收基准虚线
        if prevClose > 0 {
            let yv = xy(0, prevClose).y
            NSColor.tertiaryLabelColor.setStroke()
            let base = NSBezierPath()
            base.setLineDash([3, 3], count: 2, phase: 0)
            base.move(to: NSPoint(x: priceRect.minX, y: yv))
            base.line(to: NSPoint(x: priceRect.maxX, y: yv))
            base.lineWidth = 0.8
            base.stroke()
        }

        let last = points[n == 0 ? 0 : points.count - 1]
        let isUp = last.price >= (prevClose > 0 ? prevClose : (points.first?.price ?? 0))
        let lineColor = isUp ? upColor : downColor

        // 渐变填充 + 价格折线
        let line = NSBezierPath()
        line.move(to: xy(0, points[0].price))
        for i in 1..<points.count { line.line(to: xy(i, points[i].price)) }
        let fill = line.copy() as! NSBezierPath
        // 渐变填充收在最后一个数据点处，不铺到全天右缘
        fill.line(to: NSPoint(x: xForIndex(points.count - 1), y: priceRect.minY))
        fill.line(to: NSPoint(x: xForIndex(0), y: priceRect.minY))
        fill.close()
        if let grad = NSGradient(starting: lineColor.withAlphaComponent(0.22),
                                 ending: lineColor.withAlphaComponent(0.01)) {
            grad.draw(in: fill, angle: -90)
        } else {
            lineColor.withAlphaComponent(0.14).setFill()
            fill.fill()
        }
        lineColor.setStroke()
        line.lineWidth = 1.4
        line.lineJoinStyle = .round
        line.stroke()

        // 均价线（黄）
        let avg = NSBezierPath()
        avg.move(to: xy(0, points[0].avg))
        for i in 1..<points.count { avg.line(to: xy(i, points[i].avg)) }
        (AppAppearanceState.shared.monoMode ? NSColor.secondaryLabelColor : NSColor.systemYellow.withAlphaComponent(0.9)).setStroke()
        avg.lineWidth = 1
        avg.stroke()

        // 成交量柱（按价格相对前一刻涨跌着色），柱位与折线同槽对齐
        let maxVol = max(points.map(\.vol).max() ?? 0, 1)
        let barW = useSlots ? max(priceRect.width / Self.totalSlots - 0.3, 0.6)
                            : max(priceRect.width / n - 0.4, 0.8)
        for (i, pt) in points.enumerated() {
            let prevP = i > 0 ? points[i - 1].price : pt.price
            let c = pt.price >= prevP ? upColor.withAlphaComponent(0.55) : downColor.withAlphaComponent(0.55)
            c.setFill()
            let h = max(volRect.height * CGFloat(pt.vol / maxVol), 0.8)
            NSBezierPath(rect: NSRect(x: xForIndex(i) - barW / 2,
                                      y: volRect.minY, width: barW, height: h)).fill()
        }

        // 最新价圆点
        let lastPt = xy(points.count - 1, last.price)
        lineColor.setFill()
        NSBezierPath(ovalIn: NSRect(x: lastPt.x - 2.2, y: lastPt.y - 2.2, width: 4.4, height: 4.4)).fill()

        // 鼠标悬停十字准星 + 交点圆环
        if let idx = hoverIndex, points.indices.contains(idx) {
            let hp = points[idx]
            let hPt = xy(idx, hp.price)
            NSColor.labelColor.withAlphaComponent(0.32).setStroke()
            let cross = NSBezierPath()
            cross.setLineDash([2.5, 2.5], count: 2, phase: 0)
            cross.move(to: NSPoint(x: hPt.x, y: volRect.minY))
            cross.line(to: NSPoint(x: hPt.x, y: priceRect.maxY))
            cross.move(to: NSPoint(x: priceRect.minX, y: hPt.y))
            cross.line(to: NSPoint(x: priceRect.maxX, y: hPt.y))
            cross.lineWidth = 0.8
            cross.stroke()
            NSColor.windowBackgroundColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: hPt.x - 3.6, y: hPt.y - 3.6, width: 7.2, height: 7.2)).fill()
            lineColor.setFill()
            NSBezierPath(ovalIn: NSRect(x: hPt.x - 2.4, y: hPt.y - 2.4, width: 4.8, height: 4.8)).fill()
        }

        // 高低标注（价格 + 相对昨收的涨跌幅）：右上/右下贴边，避免压住左侧的价格曲线
        let tagFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        func tag(_ price: Double, atRightTop: Bool) {
            let pct = prevClose > 0 ? (price / prevClose - 1) * 100 : 0
            let s = String(format: "%.2f %+.1f%%", price, pct) as NSString
            let tw = ceil(s.size(withAttributes: [.font: tagFont]).width)
            let tx = priceRect.maxX - tw
            let ty = atRightTop ? priceRect.maxY - 11 : priceRect.minY + 1
            // 给标注垫一块与卡片底色一致的柔化底，避免折线穿字
            let pill = NSRect(x: tx - 4, y: ty - 1, width: tw + 8, height: 11)
            NSColor.windowBackgroundColor.withAlphaComponent(0.78).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 3, yRadius: 3).fill()
            s.draw(at: NSPoint(x: tx, y: ty), withAttributes: labelAttrs)
        }
        tag(hi, atRightTop: true)
        tag(lo, atRightTop: false)

        // 时间轴：固定全天刻度 09:30 / 11:30·13:00 / 15:00，午休刻度对齐真实槽位
        func fmtTime(_ raw: String) -> String {
            guard raw.count >= 4 else { return raw }
            return raw.prefix(2) + ":" + raw.suffix(2)
        }
        let t0 = (useSlots ? "09:30" : fmtTime(points.first?.time ?? "0930")) as NSString
        let t1 = (useSlots ? "15:00" : fmtTime(last.time)) as NSString
        t0.draw(at: NSPoint(x: bounds.minX, y: bounds.minY), withAttributes: labelAttrs)
        if useSlots {
            let midX = priceRect.minX + (CGFloat(120) + 0.5) / (Self.totalSlots - 1) * priceRect.width
            let mid = "11:30/13:00" as NSString
            let mw = mid.size(withAttributes: labelAttrs).width
            mid.draw(at: NSPoint(x: midX - mw / 2, y: bounds.minY), withAttributes: labelAttrs)
        }
        let t1W = t1.size(withAttributes: labelAttrs).width
        t1.draw(at: NSPoint(x: bounds.maxX - t1W, y: bounds.minY), withAttributes: labelAttrs)
    }
}

// MARK: - 日K数据与图表

enum KLine {
    struct Bar {
        var date: String
        var open: Double, close: Double, high: Double, low: Double
        var vol: Double
    }

    static func periodName(_ p: String) -> String {
        switch p {
        case "week": return "周K"
        case "month": return "月K"
        case "m15": return "15分"
        case "m30": return "30分"
        case "m60": return "60分"
        case "minute": return "分时"
        default: return "日K"
        }
    }

    /// 分钟级 K 线（mkline 接口）：只有 A 股支持，港股/美股返回 param error
    /// 注意：不能用 hasPrefix("m")，否则会把 "month"（月K）误判为分钟线
    static func isMinute(_ period: String) -> Bool {
        ["m1", "m5", "m15", "m30", "m60"].contains(period)
    }

    static func supportsMinute(code: String) -> Bool { code.hasPrefix("sh") || code.hasPrefix("sz") }

    /// "202609241130" → "2026-09-24 11:30"（图表日期标注取 suffix(5)，正好显示时间）
    private static func minuteDate(_ raw: String) -> String {
        guard raw.count >= 12 else { return raw }
        let y = raw.prefix(4)
        let mo = raw.dropFirst(4).prefix(2)
        let d = raw.dropFirst(6).prefix(2)
        let h = raw.dropFirst(8).prefix(2)
        let mi = raw.dropFirst(10).prefix(2)
        return "\(y)-\(mo)-\(d) \(h):\(mi)"
    }

    /// 两个接口：
    /// - fqkline（日/周/月，前复权）data.{code}.qfqday（指数为 day）= [["2026-08-24","开","收","高","低","量"], ...]
    /// - mkline（分钟）data.{code}.m60 = [["202609241130","开","收","高","低","量",{},"涨幅"], ...]
    static func fetch(code: String, period: String = "day", days: Int = 60, completion: @escaping ([Bar]) -> Void) {
        let minute = isMinute(period)
        let count = minute ? min(max(days, 120), 320) : days
        let urlString = minute
            ? "https://ifzq.gtimg.cn/appstock/app/kline/mkline?param=\(code),\(period),,\(count)"
            : "https://ifzq.gtimg.cn/appstock/app/fqkline/get?param=\(code),\(period),,,\(days),qfq"
        guard let url = URL(string: urlString) else {
            completion([]); return
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 10
        req.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: req) { data, _, error in
            if let error { NSLog("gupiao: K线获取失败 \(code) \(period) \(error.localizedDescription)") }
            var out: [Bar] = []
            defer {
                if getenv("GUPIAO_DEBUG") != nil { NSLog("gupiao: K线 \(code) \(period) 解析 \(out.count) 条") }
                DispatchQueue.main.async { completion(out) }
            }
            guard let data,
                  let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let root = obj["data"] as? [String: Any],
                  let node = root[code] as? [String: Any],
                  let rows = (node[period] ?? node["qfq\(period)"]) as? [[Any]] else { return }
            // 注意：除权日的行会附带第 7 个元素（分红信息字典），因此不能整段 cast 为 [[String]]
            for r in rows {
                let f = r.compactMap { $0 as? String }
                guard f.count >= 6,
                      let o = Double(f[1]), let c = Double(f[2]),
                      let h = Double(f[3]), let l = Double(f[4]),
                      let v = Double(f[5]) else { continue }
                out.append(Bar(date: minute ? minuteDate(f[0]) : f[0],
                               open: o, close: c, high: h, low: l, vol: v))
            }
        }.resume()
    }

    /// 多周期涨幅（个股详情窗用）：5 / 20 / 60 交易日、年初至今（对上年末收盘）、近 52 周，
    /// 外加 52 周最高最低。传入约 320 根**日** K；数据不够的周期给 nil，界面显示 —。
    static func periodReturns(_ bars: [Bar]) ->
        (d5: Double?, d20: Double?, d60: Double?, ytd: Double?, w52: Double?,
         high52: Double?, low52: Double?) {
        guard let last = bars.last, last.close > 0 else {
            return (nil, nil, nil, nil, nil, nil, nil)
        }
        func pct(_ back: Int) -> Double? {
            guard bars.count > back else { return nil }
            let base = bars[bars.count - back - 1].close
            guard base > 0 else { return nil }
            return (last.close / base - 1) * 100
        }
        // 年初至今：基准取上一年最后一个收盘（找不到上年末就用年内首个收盘）
        let year = String(last.date.prefix(4))
        var ytdBase: Double?
        for (index, bar) in bars.enumerated() where bar.date.hasPrefix(year) {
            ytdBase = index > 0 ? bars[index - 1].close : bar.close
            break
        }
        // 52 周 ≈ 252 个交易日；基准取「一年前同日或更早」的最近一条收盘
        var w52Base: Double?
        if last.date.count >= 10, let yearNum = Int(year) {
            let anchor = "\(yearNum - 1)\(last.date.dropFirst(4))"
            for bar in bars where bar.date <= anchor { w52Base = bar.close }
        }
        let window = bars.suffix(252)
        let high52 = window.map(\.high).max()
        let low52 = window.map(\.low).min()
        func ratio(_ base: Double?) -> Double? {
            guard let base, base > 0 else { return nil }
            return (last.close / base - 1) * 100
        }
        return (pct(5), pct(20), pct(60), ratio(ytdBase), ratio(w52Base), high52, low52)
    }
}

/// 自绘K线蜡烛图：红绿蜡烛 + 可切换周期的均线 + 成交量柱 + 收盘虚线 + 日期标注
final class KLineChartView: NSView {
    var bars: [KLine.Bar] = [] {
        didSet {
            if bars.count != oldValue.count || bars.first?.date != oldValue.first?.date {
                // 新标的/新周期时保留缩放比例并默认贴到最新右侧
                rightOffset = 0
            }
            clampViewport()
            let visible = visibleBars()
            if let idx = hoverIndex, !visible.indices.contains(idx) {
                hoverIndex = nil
                onHover?(nil)
            }
            needsDisplay = true
        }
    }
    var upColor: NSColor = .systemRed { didSet { needsDisplay = true } }
    var downColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    /// 均线周期（空数组 = 不画均线）；颜色按顺序取 maColors
    var maPeriods: [Int] = [5, 10, 20] { didSet { needsDisplay = true } }
    /// 数据为空时的占位文案（分钟级只有 A 股有，港股/美股要给出原因）
    var emptyTip: String = "暂无日K数据" { didSet { needsDisplay = true } }
    static var maColors: [NSColor] {
        if AppAppearanceState.shared.monoMode {
            return [
                NSColor.labelColor.withAlphaComponent(0.85),
                NSColor.labelColor.withAlphaComponent(0.58),
                NSColor.labelColor.withAlphaComponent(0.38),
                NSColor.labelColor.withAlphaComponent(0.24),
            ]
        }
        return [.systemYellow, .systemTeal, .systemPurple, .systemPink]
    }
    var onHover: ((KLine.Bar?) -> Void)?
    private var hoverIndex: Int? { didSet { if oldValue != hoverIndex { needsDisplay = true } } }
    private var tracking: NSTrackingArea?
    /// 滚轮缩放可见根数 & 左右拖动偏移（距离最新一根的偏移量）
    private var visibleCount: Int = 60
    private var rightOffset: Int = 0
    private var dragStartX: CGFloat?
    private var dragStartOffset: Int = 0

    private func clampViewport() {
        let minVisible = min(max(bars.count, 2), 20)
        let maxVisible = max(minVisible, min(bars.count, 200))
        visibleCount = min(max(visibleCount, minVisible), maxVisible)
        let maxOffset = max(0, bars.count - visibleCount)
        rightOffset = min(max(rightOffset, 0), maxOffset)
    }

    private func visibleRange() -> Range<Int> {
        guard !bars.isEmpty else { return 0..<0 }
        clampViewport()
        let end = max(0, bars.count - rightOffset)
        let start = max(0, end - visibleCount)
        return start..<end
    }

    private func visibleBars() -> ArraySlice<KLine.Bar> {
        let r = visibleRange()
        return bars[r]
    }

    override func scrollWheel(with event: NSEvent) {
        guard bars.count > 20 else { super.scrollWheel(with: event); return }
        // 优先用纵向滚轮缩放；横向滚轮（双指左右滑）直接平移历史
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) && abs(event.scrollingDeltaX) > 0.5 {
            let deltaBars = Int(round(event.scrollingDeltaX / 6.0))
            if deltaBars != 0 {
                rightOffset += deltaBars
                clampViewport()
                hoverIndex = nil
                onHover?(nil)
                needsDisplay = true
            }
            return
        }
        let dy = event.scrollingDeltaY
        guard abs(dy) > 0.1 else { return }
        let step = event.hasPreciseScrollingDeltas ? max(1, Int(ceil(abs(dy) / 4.0))) : 6
        let next = dy > 0 ? visibleCount - step : visibleCount + step
        let old = visibleCount
        visibleCount = next
        clampViewport()
        if visibleCount != old {
            hoverIndex = nil
            onHover?(nil)
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStartX = convert(event.locationInWindow, from: nil).x
        dragStartOffset = rightOffset
    }

    override func mouseDragged(with event: NSEvent) {
        guard let startX = dragStartX, bars.count > visibleCount else { return }
        let plotBounds = bounds.insetBy(dx: 4, dy: 4)
        guard plotBounds.width > 10 else { return }
        let curX = convert(event.locationInWindow, from: nil).x
        let barStep = plotBounds.width / CGFloat(max(visibleCount, 1))
        let shift = Int(round((curX - startX) / max(barStep, 1)))
        let newOffset = dragStartOffset + shift
        if newOffset != rightOffset {
            rightOffset = newOffset
            clampViewport()
            hoverIndex = nil
            onHover?(nil)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragStartX = nil
    }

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
        let slice = Array(visibleBars())
        guard slice.count >= 2 else { return }
        let pt = convert(event.locationInWindow, from: nil)
        let plotBounds = bounds.insetBy(dx: 4, dy: 4)
        guard plotBounds.width > 10 else { return }
        let step = plotBounds.width / CGFloat(slice.count)
        let idx = min(slice.count - 1, max(0, Int((pt.x - plotBounds.minX) / step)))
        if hoverIndex != idx {
            hoverIndex = idx
            onHover?(slice[idx])
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hoverIndex != nil {
            hoverIndex = nil
            onHover?(nil)
        }
    }

    private static func ma(_ bars: [KLine.Bar], _ n: Int) -> [Double?] {
        bars.enumerated().map { i, b in
            guard i >= n - 1 else { return nil }
            let sum = bars[(i - n + 1)...i].reduce(0) { $0 + $1.close }
            return sum / Double(n)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 4
        let bounds = self.bounds.insetBy(dx: inset, dy: inset)
        let dateBarH: CGFloat = 13
        let legendH: CGFloat = 13
        let volH = bounds.height * 0.18
        let priceRect = NSRect(x: bounds.minX, y: bounds.minY + dateBarH + volH + 4,
                               width: bounds.width, height: bounds.height - dateBarH - volH - 4 - legendH)
        let volRect = NSRect(x: bounds.minX, y: bounds.minY + dateBarH,
                             width: bounds.width, height: volH)
        let font9 = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: font9, .foregroundColor: NSColor.secondaryLabelColor]

        let rangeIdx = visibleRange()
        let slice = Array(bars[rangeIdx])
        guard slice.count >= 2, priceRect.width > 20, priceRect.height > 20 else {
            let tip = emptyTip as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
            tip.draw(at: NSPoint(x: bounds.midX - tip.size(withAttributes: attrs).width / 2,
                                 y: bounds.midY - 6), withAttributes: attrs)
            return
        }
        let lo = slice.map(\.low).min() ?? 0
        let hi = slice.map(\.high).max() ?? 0
        let range = max(hi - lo, 0.001)
        let n = CGFloat(slice.count)
        let step = priceRect.width / n
        let bodyW = max(step * 0.62, 1.5)
        func y(_ p: Double) -> CGFloat { priceRect.minY + CGFloat((p - lo) / range) * priceRect.height }

        // 淡色参考横线
        NSColor.labelColor.withAlphaComponent(0.06).setStroke()
        for frac in [0.25, 0.5, 0.75] as [CGFloat] {
            let gy = round(priceRect.minY + priceRect.height * frac) + 0.5
            let grid = NSBezierPath()
            grid.move(to: NSPoint(x: priceRect.minX, y: gy))
            grid.line(to: NSPoint(x: priceRect.maxX, y: gy))
            grid.lineWidth = 0.6
            grid.stroke()
        }

        // 悬停高亮竖带
        if let idx = hoverIndex, slice.indices.contains(idx) {
            NSColor.labelColor.withAlphaComponent(0.06).setFill()
            NSBezierPath(rect: NSRect(x: priceRect.minX + step * CGFloat(idx),
                                      y: volRect.minY, width: step,
                                      height: priceRect.maxY - volRect.minY)).fill()
        }

        for (i, b) in slice.enumerated() {
            let cx = priceRect.minX + step * (CGFloat(i) + 0.5)
            let up = b.close >= b.open
            let c = up ? upColor : downColor
            c.setStroke()
            let wick = NSBezierPath()
            wick.move(to: NSPoint(x: cx, y: y(b.high)))
            wick.line(to: NSPoint(x: cx, y: y(b.low)))
            wick.lineWidth = 0.8
            wick.stroke()
            c.setFill()
            let top = y(max(b.open, b.close))
            let h = max(abs(y(b.open) - y(b.close)), 1)
            NSBezierPath(rect: NSRect(x: cx - bodyW / 2, y: top, width: bodyW, height: h)).fill()
        }

        // 均线（周期可由详情浮窗切换）+ 左上角图例（带最新值）
        var legendX = priceRect.minX + 1
        let legendY = bounds.maxY - 11
        for (index, period) in maPeriods.enumerated() where period > 0 {
            let color = Self.maColors[index % Self.maColors.count]
            let mas = Self.ma(bars, period)
            let path = NSBezierPath()
            var started = false
            for i in 0..<slice.count {
                let fullIdx = rangeIdx.lowerBound + i
                guard mas.indices.contains(fullIdx), let m = mas[fullIdx] else { continue }
                let pt = NSPoint(x: priceRect.minX + step * (CGFloat(i) + 0.5), y: y(m))
                if started { path.line(to: pt) } else { path.move(to: pt); started = true }
            }
            color.withAlphaComponent(0.85).setStroke()
            path.lineWidth = 1
            path.stroke()

            let refLocal = hoverIndex ?? (slice.count - 1)
            let refIdx = rangeIdx.lowerBound + refLocal
            guard mas.indices.contains(refIdx), let val = mas[refIdx] else { continue }
            let text = String(format: "MA%d %.2f", period, val) as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: font9, .foregroundColor: color]
            let w = text.size(withAttributes: attrs).width
            if legendX + w > priceRect.maxX { break }
            text.draw(at: NSPoint(x: legendX, y: legendY), withAttributes: attrs)
            legendX += w + 6
        }

        // 成交量柱（当日涨跌着色）
        let maxVol = max(slice.map(\.vol).max() ?? 0, 1)
        for (i, b) in slice.enumerated() {
            let c = (b.close >= b.open ? upColor : downColor).withAlphaComponent(0.5)
            c.setFill()
            let h = max(volRect.height * CGFloat(b.vol / maxVol), 0.8)
            NSBezierPath(rect: NSRect(x: priceRect.minX + step * CGFloat(i) + (step - bodyW) / 2,
                                      y: volRect.minY, width: bodyW, height: h)).fill()
        }

        // 最新收盘虚线 + 日期标注
        if let last = slice.last {
            let yy = y(last.close)
            NSColor.tertiaryLabelColor.setStroke()
            let dash = NSBezierPath()
            dash.setLineDash([3, 3], count: 2, phase: 0)
            dash.move(to: NSPoint(x: priceRect.minX, y: yy))
            dash.line(to: NSPoint(x: priceRect.maxX, y: yy))
            dash.lineWidth = 0.8
            dash.stroke()
            let s = String(format: "%.2f", last.close) as NSString
            s.draw(at: NSPoint(x: priceRect.maxX - s.size(withAttributes: labelAttrs).width,
                               y: min(yy + 3, priceRect.maxY - 10)),
                   withAttributes: labelAttrs)
            let d0 = (slice.first?.date.suffix(5) ?? "") as NSString
            d0.draw(at: NSPoint(x: priceRect.minX, y: 0),
                    withAttributes: labelAttrs)
            let d1 = (last.date.suffix(5)) as NSString
            d1.draw(at: NSPoint(x: priceRect.maxX - d1.size(withAttributes: labelAttrs).width, y: 0),
                    withAttributes: labelAttrs)
        }

        // 悬停十字虚线
        if let idx = hoverIndex, slice.indices.contains(idx) {
            let hb = slice[idx]
            let hy = y(hb.close)
            let hx = priceRect.minX + step * (CGFloat(idx) + 0.5)
            NSColor.labelColor.withAlphaComponent(0.32).setStroke()
            let cross = NSBezierPath()
            cross.setLineDash([2.5, 2.5], count: 2, phase: 0)
            cross.move(to: NSPoint(x: priceRect.minX, y: hy))
            cross.line(to: NSPoint(x: priceRect.maxX, y: hy))
            cross.move(to: NSPoint(x: hx, y: volRect.minY))
            cross.line(to: NSPoint(x: hx, y: priceRect.maxY))
            cross.lineWidth = 0.8
            cross.stroke()
        }
    }
}

/// 自绘五档盘口：顶部委买/委卖对比条 + 卖五→卖一、买一→买五，价格按涨跌着色，挂单量条形背景
final class OrderBookView: NSView {
    var asks: [(price: Double, vol: Double)] = [] { didSet { needsDisplay = true } }  // 卖一..卖五
    var bids: [(price: Double, vol: Double)] = [] { didSet { needsDisplay = true } }  // 买一..买五
    var prevClose: Double = 0 { didSet { needsDisplay = true } }
    var upColor: NSColor = .systemRed { didSet { needsDisplay = true } }
    var downColor: NSColor = .systemGreen { didSet { needsDisplay = true } }
    /// 紧凑模式：窄列（走势图右侧）用，只画 档位 + 价格 + 量，不画大量条。
    var compact: Bool = false { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        let hasBook = !(asks.isEmpty || bids.isEmpty) && (asks.contains { $0.price > 0 } || bids.contains { $0.price > 0 })
        guard hasBook else {
            let tip = (compact ? "暂无盘口" : "暂无盘口数据（港/美股或休市）") as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: compact ? 10 : 11), .foregroundColor: NSColor.secondaryLabelColor]
            tip.draw(at: NSPoint(x: bounds.midX - tip.size(withAttributes: attrs).width / 2, y: bounds.midY - 6),
                     withAttributes: attrs)
            return
        }
        if compact { drawCompact(); return }
        // 顶部 22pt：委买 vs 委卖挂单总量对比条
        let bidSum = bids.reduce(0) { $0 + max(0, $1.vol) }
        let askSum = asks.reduce(0) { $0 + max(0, $1.vol) }
        let totalSum = bidSum + askSum
        let ratioH: CGFloat = 22
        if totalSum > 0 {
            let bidRatio = CGFloat(bidSum / totalSum)
            let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            let bidStr = String(format: "委买 %.0f%%", bidRatio * 100) as NSString
            let askStr = String(format: "委卖 %.0f%%", (1 - bidRatio) * 100) as NSString
            let yTop = bounds.height - 13
            bidStr.draw(at: NSPoint(x: 2, y: yTop),
                        withAttributes: [.font: pctFont, .foregroundColor: upColor])
            let askW = askStr.size(withAttributes: [.font: pctFont]).width
            askStr.draw(at: NSPoint(x: bounds.width - askW - 2, y: yTop),
                        withAttributes: [.font: pctFont, .foregroundColor: downColor])
            let barRect = NSRect(x: 2, y: bounds.height - 19, width: bounds.width - 4, height: 4)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 2, yRadius: 2).fill()
            let splitW = max(2, min(barRect.width - 2, barRect.width * bidRatio))
            upColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX, y: barRect.minY, width: splitW, height: barRect.height),
                         xRadius: 2, yRadius: 2).fill()
            downColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX + splitW + 1, y: barRect.minY,
                                             width: max(0, barRect.width - splitW - 1), height: barRect.height),
                         xRadius: 2, yRadius: 2).fill()
        }

        let bookHeight = bounds.height - ratioH - 4
        let labelFont = NSFont.systemFont(ofSize: 10)
        let numFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        let rowH = bookHeight / 10
        let maxVol = [asks, bids].flatMap { $0.map(\.vol) }.max() ?? 1
        let cnNum = ["一", "二", "三", "四", "五"]

        // 买卖五档中间分界线
        let midY = round(bookHeight / 2) + 0.5
        NSColor.labelColor.withAlphaComponent(0.10).setStroke()
        let sep = NSBezierPath()
        sep.move(to: NSPoint(x: 2, y: midY))
        sep.line(to: NSPoint(x: bounds.width - 2, y: midY))
        sep.lineWidth = 0.8
        sep.stroke()

        // 盘口列对齐：左（档位）｜中（价格右对齐）｜右（挂单量右对齐 + 背景量条）
        let volColRight = bounds.width - 46          // 挂单量数字列右缘
        let barMaxW: CGFloat = bounds.width * 0.34   // 量条最大宽度
        let barX0: CGFloat = volColRight - 34 - barMaxW

        // 买档用红色系、卖档用绿色系——下跌日整张盘口全是绿的看不出买卖方向；
        // 挂单价相对昨收的强弱改为加粗提示（>=昨收 加粗）
        func drawRow(_ idx: Int, label: String, price: Double, vol: Double, isBid: Bool) {
            let rowY = bookHeight - rowH * CGFloat(idx + 1)
            let c = isBid ? upColor : downColor
            if vol > 0, maxVol > 0 {
                c.withAlphaComponent(0.14).setFill()
                let barW = max(2, barMaxW * CGFloat(vol / maxVol))
                NSBezierPath(roundedRect: NSRect(x: barX0 + (barMaxW - barW),
                                                 y: rowY + 2,
                                                 width: barW,
                                                 height: rowH - 4),
                             xRadius: 2, yRadius: 2).fill()
            }
            (label as NSString).draw(at: NSPoint(x: 2, y: rowY + rowH / 2 - 6),
                                     withAttributes: [.font: labelFont, .foregroundColor: c])
            let strong = prevClose > 0 && price >= prevClose
            let ps = String(format: "%.2f", price) as NSString
            ps.draw(at: NSPoint(x: barX0 - 10 - ps.size(withAttributes: [.font: numFont]).width, y: rowY + rowH / 2 - 6.5),
                    withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: strong ? .semibold : .regular),
                                     .foregroundColor: c])
            let vsText: String = vol > 0 ? String(format: "%.0f", vol) : "—"
            let vs = vsText as NSString
            let vsW = vs.size(withAttributes: [.font: numFont]).width
            vs.draw(at: NSPoint(x: volColRight - vsW, y: rowY + rowH / 2 - 6.5),
                    withAttributes: [.font: numFont, .foregroundColor: NSColor.secondaryLabelColor])
        }

        // 上半区：卖五(顶) → 卖一；下半区：买一 → 买五
        for i in (0..<5).reversed() {
            let a = i < asks.count ? asks[i] : (price: 0, vol: 0)
            drawRow(4 - i, label: "卖\(cnNum[i])", price: a.price, vol: a.vol, isBid: false)
        }
        for i in 0..<5 {
            let b = i < bids.count ? bids[i] : (price: 0, vol: 0)
            drawRow(5 + i, label: "买\(cnNum[i])", price: b.price, vol: b.vol, isBid: true)
        }
    }

    /// 紧凑盘口：窄列里只保留 档位 / 价格 / 挂单量 三列，顶部一条委买委卖占比。
    private func drawCompact() {
        let w = bounds.width, h = bounds.height
        let bidSum = bids.reduce(0) { $0 + max(0, $1.vol) }
        let askSum = asks.reduce(0) { $0 + max(0, $1.vol) }
        let totalSum = bidSum + askSum
        let ratioH: CGFloat = 16
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .medium)
        if totalSum > 0 {
            let bidRatio = CGFloat(bidSum / totalSum)
            let bidStr = String(format: "买 %.0f%%", bidRatio * 100) as NSString
            let askStr = String(format: "卖 %.0f%%", (1 - bidRatio) * 100) as NSString
            bidStr.draw(at: NSPoint(x: 2, y: h - 11), withAttributes: [.font: pctFont, .foregroundColor: upColor])
            let askW = askStr.size(withAttributes: [.font: pctFont]).width
            askStr.draw(at: NSPoint(x: w - askW - 2, y: h - 11), withAttributes: [.font: pctFont, .foregroundColor: downColor])
            let barRect = NSRect(x: 2, y: h - 15, width: w - 4, height: 3)
            NSColor.labelColor.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: barRect, xRadius: 1.5, yRadius: 1.5).fill()
            let splitW = max(2, min(barRect.width - 2, barRect.width * bidRatio))
            upColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX, y: barRect.minY, width: splitW, height: 3),
                         xRadius: 1.5, yRadius: 1.5).fill()
            downColor.withAlphaComponent(0.75).setFill()
            NSBezierPath(roundedRect: NSRect(x: barRect.minX + splitW + 1, y: barRect.minY,
                                             width: max(0, barRect.width - splitW - 1), height: 3),
                         xRadius: 1.5, yRadius: 1.5).fill()
        }
        let bookHeight = h - ratioH - 2
        let rowH = bookHeight / 10
        let labelFont = NSFont.systemFont(ofSize: 8)
        let priceFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)
        let volFont = NSFont.monospacedDigitSystemFont(ofSize: 8, weight: .regular)
        let cnNum = ["一", "二", "三", "四", "五"]
        let priceRight = w * 0.62
        let volRight = w - 2

        let midY = round(bookHeight / 2) + 0.5
        NSColor.labelColor.withAlphaComponent(0.10).setStroke()
        let sep = NSBezierPath()
        sep.move(to: NSPoint(x: 2, y: midY))
        sep.line(to: NSPoint(x: w - 2, y: midY))
        sep.lineWidth = 0.6
        sep.stroke()

        func drawRow(_ idx: Int, label: String, price: Double, vol: Double, isBid: Bool) {
            let rowY = bookHeight - rowH * CGFloat(idx + 1)
            let c = isBid ? upColor : downColor
            (label as NSString).draw(at: NSPoint(x: 2, y: rowY + rowH / 2 - 5),
                                     withAttributes: [.font: labelFont, .foregroundColor: c])
            let strong = prevClose > 0 && price >= prevClose
            let ps = String(format: "%.2f", price) as NSString
            let pw = ps.size(withAttributes: [.font: priceFont]).width
            ps.draw(at: NSPoint(x: priceRight - pw, y: rowY + rowH / 2 - 5.5),
                    withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: strong ? .semibold : .regular),
                                     .foregroundColor: c])
            let vsText: String = vol > 0 ? String(format: "%.0f", vol) : "—"
            let vs = vsText as NSString
            let vw = vs.size(withAttributes: [.font: volFont]).width
            vs.draw(at: NSPoint(x: volRight - vw, y: rowY + rowH / 2 - 5),
                    withAttributes: [.font: volFont, .foregroundColor: NSColor.secondaryLabelColor])
        }
        for i in (0..<5).reversed() {
            let a = i < asks.count ? asks[i] : (price: 0, vol: 0)
            drawRow(4 - i, label: "卖\(cnNum[i])", price: a.price, vol: a.vol, isBid: false)
        }
        for i in 0..<5 {
            let b = i < bids.count ? bids[i] : (price: 0, vol: 0)
            drawRow(5 + i, label: "买\(cnNum[i])", price: b.price, vol: b.vol, isBid: true)
        }
    }
}
