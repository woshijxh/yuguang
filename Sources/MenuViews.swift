import AppKit

// MARK: - 顶部大盘条（三大主板 + 更多）

/// 顶部一直显示的三条主板的涨跌信息，以及打开板块看板的入口
enum MarketBar {
    static let boards: [(name: String, code: String)] = [
        ("上证", "sh000001"),
        ("深成", "sz399001"),
        ("创业板", "sz399006"),
    ]
    static var codes: [String] { boards.map(\.code) }
}

/// 面板顶部的大盘条：三条主板各一张卡片并排。
/// 每张卡三行：现价 + 名称 / 涨跌额 + 涨跌幅 / 额（成交额）。
final class MenuMarketBarView: NSView {
    /// AppKit 默认原点在左下角，不翻的话「第一行」会画到最下面（点数就会跑到名称下面去）
    override var isFlipped: Bool { true }

    private struct Card {
        var rect: NSRect
        let code: String
        let name: String
        let price: String
        let change: String
        let pctText: String
        let pct: Double?
        let amount: String
        let tip: String
    }

    private var cards: [Card] = []
    private var cardLayers: [CAShapeLayer] = []
    private var colorful = true
    var onSelect: ((String) -> Void)?
    private var hovered = -1 { didSet { updateCardColors() } }
    private var tracking: NSTrackingArea?

    private static let cardHeight: CGFloat = 64
    private static let cardCornerRadius: CGFloat = 8
    private static let outerTopCornerRadius: CGFloat = 14
    private static let inset: CGFloat = 8
    private static let gap: CGFloat = 6

    /// 成交额在卡片里用整数显示（7836亿 而不是 7836.13亿），省地方也更清爽
    private static func compactAmount(_ value: Double) -> String {
        if value >= 1e11 { return String(format: "%.0f亿", value / 1e8) }
        if value >= 1e8 { return String(format: "%.1f亿", value / 1e8) }
        return fmtBig(value)
    }

    init(quotes: [String: Quote], colorful: Bool) {
        self.colorful = colorful
        let height = Self.cardHeight + 10

        let nameFont = NSFont.systemFont(ofSize: 10, weight: .medium)
        let priceFont = NSFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .semibold)
        let chgFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .bold)
        let amountFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)

        var built: [Card] = []
        var widths: [CGFloat] = []
        for board in MarketBar.boards {
            let q = quotes[board.code]
            let price = q.map { fmtByCode($0.price, code: board.code) } ?? "…"
            let change = q.map { chgTextOf($0) } ?? ""
            let pctText = q.map { pctTextOf($0) } ?? "…"
            let amount = q.map { "额 " + Self.compactAmount($0.amount) } ?? "额 —"
            func measure(_ text: String, _ font: NSFont) -> CGFloat {
                ceil((text as NSString).size(withAttributes: [.font: font]).width)
            }
            // 三行里最宽的那行 + 左右内边距
            let width = max(measure(price, priceFont) + 5 + measure(board.name, nameFont),
                            max(measure(change, chgFont) + 4 + measure(pctText, pctFont),
                                measure(amount, amountFont))) + 16
            widths.append(width)
            let tip: String
            if let q {
                let arrow = q.changePct > 0 ? "▲" : (q.changePct < 0 ? "▼" : "—")
                tip = "\(board.name)  \(arrow)\(pctTextOf(q))\n现价 \(fmtByCode(q.price, code: board.code))　涨跌额 \(chgTextOf(q))\n"
                    + "最高 \(fmtByCode(q.high, code: board.code))　最低 \(fmtByCode(q.low, code: board.code))　昨收 \(fmtByCode(q.prevClose, code: board.code))\n"
                    + (fmtAmountOf(q).map { "成交额 \($0)" } ?? "") + "　振幅 \(fmtOptPct(q.amplitudePct) ?? "—")\n点击查看详情"
            } else {
                tip = "\(board.name)  获取行情中…"
            }
            built.append(Card(rect: .zero, code: board.code, name: board.name, price: price,
                              change: change, pctText: pctText, pct: q?.changePct,
                              amount: amount, tip: tip))
        }
        let total = widths.reduce(0, +) + CGFloat(widths.count - 1) * Self.gap + Self.inset * 2
        super.init(frame: NSRect(x: 0, y: 0, width: total, height: height))
        wantsLayer = true
        baseWidths = widths
        var x = Self.inset
        for (index, card) in built.enumerated() {
            let rect = NSRect(x: x, y: 4, width: widths[index], height: Self.cardHeight)
            cards.append(Card(rect: rect,
                              code: card.code, name: card.name, price: card.price, change: card.change,
                              pctText: card.pctText, pct: card.pct, amount: card.amount, tip: card.tip))
            let bg = CAShapeLayer()
            bg.frame = rect
            bg.path = Self.cardPath(size: rect.size, index: index, count: built.count)
            bg.actions = ["fillColor": NSNull(), "bounds": NSNull(), "position": NSNull(), "path": NSNull()]
            layer?.insertSublayer(bg, at: UInt32(index))
            cardLayers.append(bg)
            x += widths[index] + Self.gap
        }
        updateCardColors()
        toolTip = "点卡片看该主板详情"
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    /// 顶部卡片外侧两角与浮窗大圆角保持同心（flipped 坐标：y=0 在顶部）
    private static func cardPath(size: CGSize, index: Int, count: Int) -> CGPath {
        let w = size.width
        let h = size.height
        let r = cardCornerRadius
        let tl = index == 0 ? outerTopCornerRadius : r
        let tr = index == count - 1 ? outerTopCornerRadius : r
        let bl = r
        let br = r
        let path = CGMutablePath()
        path.move(to: CGPoint(x: tl, y: 0))
        path.addLine(to: CGPoint(x: w - tr, y: 0))
        path.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: tr), radius: tr)
        path.addLine(to: CGPoint(x: w, y: h - br))
        path.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w - br, y: h), radius: br)
        path.addLine(to: CGPoint(x: bl, y: h))
        path.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - bl), radius: bl)
        path.addLine(to: CGPoint(x: 0, y: tl))
        path.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: tl, y: 0), radius: tl)
        path.closeSubpath()
        return path
    }

    private func updateCardColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            for (index, bg) in cardLayers.enumerated() {
                // 与下方盈亏卡片、本组涨跌卡片保持统一底色
                let alpha: CGFloat = hovered == index ? 0.09 : 0.045
                bg.fillColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateCardColors()
    }

    /// 卡片宽度按内容自适应后会随行情文本浮动（数字位数一变，332↔363 都有）。
    /// 面板宽度是钉死的（由底部工具条决定），这里把卡片和面板的差值均分给三张卡：
    /// 面板宽就撑开、面板窄就压回，正好填满也不出界。
    private var baseWidths: [CGFloat] = []
    override func layout() {
        super.layout()
        guard !cards.isEmpty, bounds.width > 0 else { return }
        let cardWidth = max(60, (bounds.width - Self.inset * 2 - Self.gap * CGFloat(cards.count - 1)) / CGFloat(cards.count))
        var x = Self.inset
        for index in cards.indices {
            let rect = NSRect(x: x, y: 4, width: cardWidth, height: Self.cardHeight)
            cards[index].rect = rect
            if cardLayers.indices.contains(index) {
                cardLayers[index].frame = rect
                cardLayers[index].path = Self.cardPath(size: rect.size, index: index, count: cards.count)
            }
            x += cardWidth + Self.gap
        }
        needsDisplay = true
    }

    private func pctColor(_ pct: Double?) -> NSColor {
        guard let pct else { return NSColor.labelColor.withAlphaComponent(0.72) }
        guard colorful else { return .labelColor }
        if pct > 0 { return AppDelegate.sharedUpDownColors.0 }
        if pct < 0 { return AppDelegate.sharedUpDownColors.1 }
        return .secondaryLabelColor
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let index = cards.firstIndex { $0.rect.contains(point) } ?? -1
        hovered = index
        toolTip = index >= 0 ? cards[index].tip : "点卡片看该主板详情"
    }

    override func mouseExited(with event: NSEvent) { hovered = -1 }

    override func resetCursorRects() {
        super.resetCursorRects()
        for card in cards { addCursorRect(card.rect, cursor: .pointingHand) }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let hit = cards.first(where: { $0.rect.contains(point) }) {
            onSelect?(hit.code)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let nameFont = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        let priceFont = NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        let chgFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let amountFont = NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .regular)

        for card in cards {
            let color = pctColor(card.pct)
            let pad: CGFloat = 9
            let leftX = card.rect.minX + pad
            let rightX = card.rect.maxX - pad

            // 第一行：名称（左）+ 成交额（右）
            let nameStr = card.name as NSString
            nameStr.draw(at: NSPoint(x: leftX, y: card.rect.minY + 6),
                         withAttributes: [.font: nameFont,
                                          .foregroundColor: NSColor.labelColor.withAlphaComponent(0.86)])
            let compactAmt = card.amount.replacingOccurrences(of: "额 ", with: "") as NSString
            let amtAttrs: [NSAttributedString.Key: Any] = [
                .font: amountFont,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let amtW = compactAmt.size(withAttributes: amtAttrs).width
            if leftX + nameStr.size(withAttributes: [.font: nameFont]).width + 4 < rightX - amtW {
                compactAmt.draw(at: NSPoint(x: rightX - amtW, y: card.rect.minY + 7.5),
                                withAttributes: amtAttrs)
            }

            // 第二行：现价（大字居中偏左，等宽对齐）
            let price = card.price as NSString
            price.draw(at: NSPoint(x: leftX, y: card.rect.minY + 23),
                       withAttributes: [.font: priceFont, .foregroundColor: NSColor.labelColor])

            // 第三行：涨跌幅（左）+ 涨跌额（右）
            let pctStr = card.pctText as NSString
            let pctAttrs: [NSAttributedString.Key: Any] = [.font: pctFont, .foregroundColor: color]
            pctStr.draw(at: NSPoint(x: leftX, y: card.rect.minY + 44), withAttributes: pctAttrs)
            if !card.change.isEmpty {
                let chg = card.change as NSString
                let chgAttrs: [NSAttributedString.Key: Any] = [
                    .font: chgFont,
                    .foregroundColor: color.withAlphaComponent(0.88),
                ]
                let chgW = chg.size(withAttributes: chgAttrs).width
                let pctEnd = leftX + pctStr.size(withAttributes: pctAttrs).width + 4
                if pctEnd < rightX - chgW {
                    chg.draw(at: NSPoint(x: rightX - chgW, y: card.rect.minY + 44.5), withAttributes: chgAttrs)
                }
            }
        }
    }
}

/// 面板内看板的分组筛选：全部 / 大盘 / 行业 / 概念 / 海外（复用分组药丸的外观）
final class MenuChipBarView: NSView {
    override var isFlipped: Bool { true }

    private var buttons: [GroupPillButton] = []
    var onSelect: ((Int) -> Void)?
    /// 右端的一小条灰字（用于补充说明或更新时间）
    var trailingText: String?

    init(titles: [String], activeIndex: Int) {
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        var widths = titles.map { min(ceil(($0 as NSString).size(withAttributes: [.font: font]).width) + 22, 120) }
        let inset: CGFloat = 12, gap: CGFloat = 6
        func total() -> CGFloat { widths.reduce(0, +) + CGFloat(titles.count) * gap + inset * 2 }
        while total() > 520, let maxWidth = widths.max(), maxWidth > 46 {
            widths = widths.map { $0 >= maxWidth ? maxWidth - 6 : $0 }
        }
        super.init(frame: NSRect(x: 0, y: 0, width: total(), height: 28))
        for (index, title) in titles.enumerated() {
            let chip = GroupPillButton(title: title, width: widths[index])
            chip.tag = index                      // 0 起：0 = 全部，其它对应分组名
            chip.isActivePill = index == activeIndex
            chip.target = self
            chip.action = #selector(chipClicked(_:))
            addSubview(chip)
            buttons.append(chip)
        }
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func draw(_ dirtyRect: NSRect) {
        guard let text = trailingText as NSString? else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.tertiaryLabelColor,
        ]
        let size = text.size(withAttributes: attrs)
        text.draw(at: NSPoint(x: bounds.width - 12 - size.width, y: (bounds.height - size.height) / 2 + 3),
                  withAttributes: attrs)
    }

    override func layout() {
        super.layout()
        let inset: CGFloat = 12, gap: CGFloat = 6
        var x = inset
        for button in buttons {
            button.frame = NSRect(x: x, y: 3, width: button.frame.width, height: 22)
            x += button.frame.width + gap
        }
    }

    @objc private func chipClicked(_ sender: GroupPillButton) { onSelect?(sender.tag) }
}

// MARK: - 分组涨跌统计条（下拉列表顶部紧凑体感条）

/// 全市场涨跌家数与市场状态/更新时间轻量状态条（无底卡，与「本组涨跌」卡片区分开）
final class MenuMarketBreadthView: NSView {
    private let countsLabel = NSTextField(labelWithString: "")
    private let statusLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let upBar = NSView()
    private let downBar = NSView()
    private let statusDot = NSView()
    private let upFrac: CGFloat
    private let hasData: Bool
    private let isTrading: Bool

    init(up: Int?, down: Int?, statusText: String, upColor: NSColor, downColor: NSColor, width: CGFloat) {
        if let up, let down, (up + down) > 0 {
            self.hasData = true
            self.upFrac = CGFloat(up) / CGFloat(up + down)
        } else {
            self.hasData = false
            self.upFrac = 0
        }
        self.isTrading = statusText.contains("交易中")
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 26))

        let baseFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let smallFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold)
        let leftStyle = NSMutableParagraphStyle()
        leftStyle.alignment = .left
        leftStyle.lineBreakMode = .byTruncatingTail

        let counts = NSMutableAttributedString()
        if let up, let down {
            counts.append(NSAttributedString(string: "涨 \(up)", attributes: [.font: boldFont, .foregroundColor: up > 0 ? upColor : .secondaryLabelColor]))
            counts.append(NSAttributedString(string: "  ", attributes: [.font: baseFont]))
            counts.append(NSAttributedString(string: "跌 \(down)", attributes: [.font: boldFont, .foregroundColor: down > 0 ? downColor : .secondaryLabelColor]))
        } else {
            counts.append(NSAttributedString(string: "涨跌家数获取中…", attributes: [.font: smallFont, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        counts.addAttribute(.paragraphStyle, value: leftStyle, range: NSRange(location: 0, length: counts.length))
        countsLabel.attributedStringValue = counts
        countsLabel.lineBreakMode = .byTruncatingTail
        addSubview(countsLabel)

        let rightStyle = NSMutableParagraphStyle()
        rightStyle.alignment = .right
        let statusAttr = NSMutableAttributedString(string: statusText, attributes: [
            .font: smallFont,
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: rightStyle,
        ])
        statusLabel.attributedStringValue = statusAttr
        statusLabel.alignment = .right
        addSubview(statusLabel)

        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 2.5
        statusDot.layer?.backgroundColor = (isTrading ? (AppAppearanceState.shared.monoMode ? NSColor.labelColor : NSColor.systemGreen) : NSColor.tertiaryLabelColor).cgColor
        addSubview(statusDot)

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 1
        barTrack.layer?.masksToBounds = true
        addSubview(barTrack)

        for (bar, color) in [(upBar, upColor.withAlphaComponent(0.85)),
                             (downBar, downColor.withAlphaComponent(0.85))] {
            bar.wantsLayer = true
            bar.layer?.backgroundColor = color.cgColor
            barTrack.addSubview(bar)
        }
        toolTip = "全市场涨跌家数（按申万一级行业的涨跌家数求和；「跌」含平盘与停牌）"
        updateAppearanceColors()
        layoutBreadth()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            barTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor
            statusDot.layer?.backgroundColor = (isTrading ? (AppAppearanceState.shared.monoMode ? NSColor.labelColor : NSColor.systemGreen) : NSColor.tertiaryLabelColor).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func layoutBreadth() {
        let insetX: CGFloat = 12
        let statusMeasured = max(statusLabel.intrinsicContentSize.width,
                                 statusLabel.attributedStringValue.size().width)
        let statusW = ceil(statusMeasured) + 6
        let labelY: CGFloat = 7
        let statusX = bounds.width - insetX - statusW
        statusLabel.frame = NSRect(x: statusX, y: labelY, width: statusW, height: 15)
        statusDot.frame = NSRect(x: statusX - 7, y: labelY + 5, width: 5, height: 5)

        // 给「涨/跌」留足宽度余量，避免 CJK + 等宽粗体数字被单元格内边距裁掉末尾数字
        let countsMeasured = max(countsLabel.intrinsicContentSize.width,
                                 countsLabel.attributedStringValue.size().width)
        let countsNaturalW = ceil(countsMeasured) + 10
        let maxCountsW = max(0, statusX - 14 - insetX)
        let countsW = min(countsNaturalW, maxCountsW)
        countsLabel.frame = NSRect(x: insetX, y: labelY, width: countsW, height: 15)

        // 紧贴「涨/跌」文本右侧放一条短比例条（与「本组」底部的全宽卡内条区分开）
        let barX = insetX + countsW + 6
        let barW = max(0, min(56, statusX - 14 - barX))
        barTrack.frame = NSRect(x: barX, y: labelY + 6, width: barW, height: 2)
        if hasData && barW > 0 {
            let upW = floor(barW * upFrac)
            let downW = max(0, barW - upW)
            upBar.frame = NSRect(x: 0, y: 0, width: upW, height: 2)
            downBar.frame = NSRect(x: upW, y: 0, width: downW, height: 2)
        } else {
            upBar.frame = .zero
            downBar.frame = .zero
        }
    }

    override func layout() {
        super.layout()
        layoutBreadth()
    }
}

final class MenuGroupStatsView: NSView {
    private let card = NSView()
    private let statsLabel = NSTextField(labelWithString: "")
    private let avgLabel = NSTextField(labelWithString: "")
    private let barTrack = NSView()
    private let upBar = NSView()
    private let flatBar = NSView()
    private let downBar = NSView()
    private let upFrac: CGFloat
    private let flatFrac: CGFloat

    init(up: Int, down: Int, flat: Int, avgPct: Double?, upColor: NSColor, downColor: NSColor, width: CGFloat) {
        let total = max(up + down + flat, 1)
        self.upFrac = CGFloat(up) / CGFloat(total)
        self.flatFrac = CGFloat(flat) / CGFloat(total)
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 34))

        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.cornerCurve = .continuous
        addSubview(card)

        let s = NSMutableAttributedString()
        let baseFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let boldFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let leftStyle = NSMutableParagraphStyle()
        leftStyle.alignment = .left
        leftStyle.lineBreakMode = .byTruncatingTail
        s.append(NSAttributedString(string: "本组 ", attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]))
        s.append(NSAttributedString(string: "涨 \(up)", attributes: [.font: boldFont, .foregroundColor: up > 0 ? upColor : .secondaryLabelColor]))
        s.append(NSAttributedString(string: " · ", attributes: [.font: baseFont, .foregroundColor: NSColor.tertiaryLabelColor]))
        s.append(NSAttributedString(string: "跌 \(down)", attributes: [.font: boldFont, .foregroundColor: down > 0 ? downColor : .secondaryLabelColor]))
        if flat > 0 {
            s.append(NSAttributedString(string: " · ", attributes: [.font: baseFont, .foregroundColor: NSColor.tertiaryLabelColor]))
            s.append(NSAttributedString(string: "平 \(flat)", attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        s.addAttribute(.paragraphStyle, value: leftStyle, range: NSRange(location: 0, length: s.length))
        statsLabel.attributedStringValue = s
        statsLabel.lineBreakMode = .byTruncatingTail
        card.addSubview(statsLabel)

        let a = NSMutableAttributedString()
        let rightStyle = NSMutableParagraphStyle()
        rightStyle.alignment = .right
        a.append(NSAttributedString(string: "均值 ", attributes: [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]))
        if let avgPct {
            let c: NSColor = abs(avgPct) < 0.005 ? .secondaryLabelColor : (avgPct > 0 ? upColor : downColor)
            let t = abs(avgPct) < 0.005 ? "0.00%" : String(format: "%+.2f%%", avgPct)
            a.append(NSAttributedString(string: t, attributes: [.font: boldFont, .foregroundColor: c]))
        } else {
            a.append(NSAttributedString(string: "—", attributes: [.font: baseFont, .foregroundColor: NSColor.tertiaryLabelColor]))
        }
        // 富文本必须自带段落对齐，否则仅设 NSTextField.alignment 不会真正右对齐
        a.addAttribute(.paragraphStyle, value: rightStyle, range: NSRange(location: 0, length: a.length))
        avgLabel.attributedStringValue = a
        avgLabel.alignment = .right
        card.addSubview(avgLabel)

        barTrack.wantsLayer = true
        barTrack.layer?.cornerRadius = 1.5
        barTrack.layer?.masksToBounds = true
        card.addSubview(barTrack)

        for (bar, color) in [(upBar, upColor.withAlphaComponent(0.82)),
                             (flatBar, NSColor.tertiaryLabelColor.withAlphaComponent(0.45)),
                             (downBar, downColor.withAlphaComponent(0.82))] {
            bar.wantsLayer = true
            bar.layer?.backgroundColor = color.cgColor
            barTrack.addSubview(bar)
        }
        toolTip = "当前分组内已有行情标的的涨跌统计与等权平均涨跌幅"
        updateAppearanceColors()
        layoutStats()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func updateAppearanceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
            barTrack.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateAppearanceColors()
    }

    private func layoutStats() {
        let cardInsetX: CGFloat = 8
        let cardInsetY: CGFloat = 2
        card.frame = NSRect(x: cardInsetX,
                            y: cardInsetY,
                            width: max(0, bounds.width - cardInsetX * 2),
                            height: max(0, bounds.height - cardInsetY * 2))
        let innerX: CGFloat = 10
        let innerW = max(0, card.bounds.width - innerX * 2)
        let avgW = ceil(avgLabel.intrinsicContentSize.width) + 4
        let labelY: CGFloat = 11
        avgLabel.frame = NSRect(x: card.bounds.width - innerX - avgW, y: labelY, width: avgW, height: 15)
        statsLabel.frame = NSRect(x: innerX, y: labelY, width: max(0, innerW - avgW - 8), height: 15)

        let barW = innerW
        barTrack.frame = NSRect(x: innerX, y: 5, width: barW, height: 3)
        let upW = floor(barW * upFrac)
        let flatW = floor(barW * flatFrac)
        let downW = max(0, barW - upW - flatW)
        upBar.frame = NSRect(x: 0, y: 0, width: upW, height: 3)
        flatBar.frame = NSRect(x: upW, y: 0, width: flatW, height: 3)
        downBar.frame = NSRect(x: upW + flatW, y: 0, width: downW, height: 3)
    }

    override func layout() {
        super.layout()
        layoutStats()
    }
}

// MARK: - 持仓盈亏摘要

final class MenuProfitSummaryView: NSView {
    var onTap: (() -> Void)?
    private let card = NSView()
    private var rows: [(title: NSTextField, amount: NSTextField, rate: NSTextField)] = []
    private var noteLabel: NSTextField?
    private var rateWidth: CGFloat = 70

    init(summaries: [(title: String, amount: Double, pct: Double, color: NSColor)],
         minimumWidth: CGFloat, note: String?) {
        let rowHeight: CGFloat = 36
        super.init(frame: NSRect(x: 0, y: 0, width: minimumWidth,
                                height: 16 + CGFloat(summaries.count) * rowHeight + (note == nil ? 0 : 22)))
        card.wantsLayer = true
        card.layer?.cornerRadius = 8
        card.layer?.cornerCurve = .continuous
        addSubview(card)
        var amountWidth: CGFloat = 90
        for summary in summaries {
            let title = NSTextField(labelWithString: summary.title)
            title.font = .systemFont(ofSize: 12, weight: .medium)
            title.textColor = .secondaryLabelColor
            let amount = NSTextField(labelWithString: String(format: "%+.2f", summary.amount))
            amount.font = .monospacedDigitSystemFont(ofSize: 16, weight: .semibold)
            amount.textColor = summary.color
            amount.alignment = .right
            let rate = NSTextField(labelWithString: String(format: "%+.2f%%", summary.pct))
            rate.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            rate.textColor = summary.color
            rate.alignment = .center
            rate.wantsLayer = true
            rate.layer?.cornerRadius = 5
            for label in [title, amount, rate] {
                label.maximumNumberOfLines = 1
                card.addSubview(label)
            }
            amountWidth = max(amountWidth, ceil(amount.intrinsicContentSize.width))
            rateWidth = max(rateWidth, ceil(rate.intrinsicContentSize.width) + 16)
            rows.append((title, amount, rate))
        }
        frame.size.width = max(minimumWidth, 16 + 24 + 72 + 24 + amountWidth + rateWidth)
        if let note {
            let label = NSTextField(labelWithString: note)
            label.font = .systemFont(ofSize: 10)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            card.addSubview(label)
            noteLabel = label
        }
        updateColors()
        layoutSummary()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            card.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.045).cgColor
            for row in rows {
                row.rate.layer?.backgroundColor = (row.rate.textColor ?? .secondaryLabelColor)
                    .withAlphaComponent(0.09).cgColor
            }
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func layoutSummary() {
        card.frame = bounds.insetBy(dx: 8, dy: 4)
        for (index, row) in rows.enumerated() {
            let centerY = card.bounds.height - 22 - CGFloat(index) * 36
            let rateX = card.bounds.width - 12 - rateWidth
            let amountX: CGFloat = 96
            for (label, x, width) in [(row.title, CGFloat(12), CGFloat(72)),
                                      (row.amount, amountX, rateX - 12 - amountX),
                                      (row.rate, rateX, rateWidth)] {
                let height = ceil(label.intrinsicContentSize.height)
                label.frame = NSRect(x: x, y: floor(centerY - height / 2), width: width, height: height)
            }
        }
        noteLabel?.frame = NSRect(x: 12, y: 7, width: card.bounds.width - 24, height: 14)
    }

    override func layout() {
        super.layout()
        layoutSummary()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if onTap != nil { addCursorRect(card.frame, cursor: .pointingHand) }
    }

    override func mouseUp(with event: NSEvent) {
        if event.clickCount == 1, let onTap {
            enclosingMenuItem?.menu?.cancelTrackingWithoutAnimation()
            onTap()
            return
        }
        super.mouseUp(with: event)
    }
}

// 底部所有入口均为按钮，按面板宽度等分布局。
/// 分组药丸按钮：选中态用强调色底 + 粗体，悬停有浅底
final class GroupPillButton: NSButton {
    private var active = false
    private var hovering = false { didSet { refreshStyle() } }
    private var tracking: NSTrackingArea?
    private var plainTitle = ""

    var isActivePill: Bool {
        get { active }
        set { active = newValue; refreshStyle() }
    }

    init(title: String, width: CGFloat) {
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: 22))
        plainTitle = title
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 11
        font = .systemFont(ofSize: 11, weight: .medium)
        cell?.lineBreakMode = .byTruncatingMiddle
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func refreshStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            guard let self else { return }
            let mono = AppAppearanceState.shared.monoMode
            let accent = mono ? NSColor.labelColor : NSColor.controlAccentColor
            if active {
                // 当前分组：实心强调色胶囊 + 白字
                layer?.backgroundColor = accent.cgColor
                layer?.borderWidth = 0
            } else {
                layer?.backgroundColor = hovering
                    ? NSColor.labelColor.withAlphaComponent(0.12).cgColor
                    : NSColor.clear.cgColor
                layer?.borderWidth = 1
                layer?.borderColor = NSColor.labelColor.withAlphaComponent(0.18).cgColor
            }
            let color: NSColor = active ? (mono ? NSColor.windowBackgroundColor : .white) : .labelColor
            let weight: NSFont.Weight = active ? .semibold : .medium
            attributedTitle = NSAttributedString(string: plainTitle, attributes: [
                .font: NSFont.systemFont(ofSize: 11, weight: weight),
                .foregroundColor: color,
            ])
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }
    override func viewDidChangeEffectiveAppearance() {
        super.updateLayer()
        refreshStyle()
    }
}

/// 下拉面板顶部的分组切换条：点药丸换分组、＋ 新建、⋯ 打开完整分组菜单。
/// 分组多/名字长时自动换行（最多两行高度也会跟着长），面板宽度不会失控。
final class MenuGroupBarView: NSView {
    private var pills: [GroupPillButton] = []
    private var addButton: GroupPillButton!
    private var moreButton: GroupPillButton!
    /// 分组/＋/⋯ 在「自然宽度」下的位置与尺寸（折行后按行排布）
    private var slots: [(view: GroupPillButton, frame: NSRect)] = []
    private var naturalSize = NSSize(width: 0, height: 0)

    var onSelect: ((String) -> Void)?
    var onAdd: ((NSButton) -> Void)?
    var onMore: ((NSButton) -> Void)?
    private var groupNames: [String] = []

    override var isFlipped: Bool { true }      // 折行时第二行在下面

    private static let pillHeight: CGFloat = 22
    private static let gap: CGFloat = 6
    private static let sideInset: CGFloat = 12
    private static let verticalInset: CGFloat = 5
    private static let tailWidth: CGFloat = 28
    private static let maxRowWidth: CGFloat = 344      // 折行阈值：分组多就换行，不把面板撑宽
    private static let maxPillWidth: CGFloat = 150

    init(groups: [StockGroup], active: String) {
        groupNames = groups.map(\.name)
        let font = NSFont.systemFont(ofSize: 11, weight: .medium)
        var items: [(title: String, width: CGFloat, isPill: Bool)] = groupNames.map { name in
            (name, min(ceil((name as NSString).size(withAttributes: [.font: font]).width) + 22, Self.maxPillWidth), true)
        }
        items.append(("＋", Self.tailWidth, false))
        items.append(("⋯", Self.tailWidth, false))

        // 分组、＋、⋯ 从左往右排，放不下就换行
        var slots: [(view: GroupPillButton, frame: NSRect)] = []
        var cursorX = Self.sideInset
        var cursorY = Self.verticalInset
        var rowEnds: [CGFloat] = [Self.sideInset]
        var rowIndex = 0
        var buttons: [GroupPillButton] = []
        for (index, item) in items.enumerated() {
            let pill = GroupPillButton(title: item.title, width: item.width)
            if item.isPill {
                pill.toolTip = "\(item.title)（\(groups[index].stocks.count) 只）"
                    + (item.title == active ? " · 当前分组" : " · 点击切换")
                pill.isActivePill = item.title == active
                pill.tag = index
            } else if item.title == "＋" {
                pill.toolTip = "新建分组…"
            } else {
                pill.toolTip = "重命名 / 删除 / 导入导出配置"
            }
            // 「＋ ⋯」是一组，放不下就一起换行
            let isTailStart = index == items.count - 2
            let needed = isTailStart ? Self.tailWidth * 2 + Self.gap : item.width
            let rowLimit = Self.maxRowWidth - Self.sideInset
            if cursorX + needed > rowLimit, cursorX > Self.sideInset {
                cursorX = Self.sideInset
                cursorY += Self.pillHeight + Self.gap
                rowIndex += 1
                rowEnds.append(Self.sideInset)
            }
            slots.append((pill, NSRect(x: cursorX, y: cursorY, width: item.width, height: Self.pillHeight)))
            buttons.append(pill)
            cursorX += item.width + Self.gap
            rowEnds[rowIndex] = cursorX - Self.gap
        }
        // 自然宽度：只看分组本身，避免右侧动作入口把面板撑宽
        var rowWidth: CGFloat = Self.sideInset
        for end in rowEnds {
            rowWidth = max(rowWidth, end + Self.sideInset)
        }
        naturalSize = NSSize(width: rowWidth, height: cursorY + Self.pillHeight + Self.verticalInset)
        super.init(frame: NSRect(origin: .zero, size: naturalSize))
        self.slots = slots
        for button in buttons { addSubview(button) }
        pills = Array(buttons.prefix(groupNames.count))
        addButton = buttons[buttons.count - 2]
        moreButton = buttons[buttons.count - 1]
        for pill in pills {
            pill.target = self
            pill.action = #selector(pillClicked(_:))
        }
        addButton.target = self
        addButton.action = #selector(addClicked(_:))
        moreButton.target = self
        moreButton.action = #selector(moreClicked(_:))
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func layout() {
        super.layout()
        guard !slots.isEmpty else { return }
        // 分组靠左对齐；面板比自然宽度窄时才等比收一点
        let scale = min(1, max((bounds.width - Self.sideInset * 2)
                               / max(naturalSize.width - Self.sideInset * 2, 1), 0.6))
        for slot in slots {
            slot.view.frame = NSRect(x: Self.sideInset + (slot.frame.minX - Self.sideInset) * scale,
                                     y: slot.frame.minY,
                                     width: slot.frame.width * scale,
                                     height: slot.frame.height)
        }
    }

    @objc private func pillClicked(_ sender: NSButton) {
        guard groupNames.indices.contains(sender.tag) else { return }
        onSelect?(groupNames[sender.tag])
    }

    @objc private func addClicked(_ sender: NSButton) { onAdd?(sender) }
    @objc private func moreClicked(_ sender: NSButton) { onMore?(sender) }
}

final class MenuToolbarView: NSView {
    override func layout() {
        super.layout()
        let buttons = subviews.compactMap { $0 as? NSButton }
        guard !buttons.isEmpty else { return }
        let slotWidth = (bounds.width - 16) / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            button.frame = NSRect(x: 8 + CGFloat(index) * slotWidth + (slotWidth - 32) / 2,
                                  y: (bounds.height - 24) / 2, width: 32, height: 24)
        }
    }
}

/// 底部图标按钮：鼠标移入时显示一层圆角高亮，让人知道当前指向哪个按钮。
/// 追踪区域用 .activeAlways——面板窗口常常不是活动窗口，否则移入不会有反应。
final class HoverButton: NSButton {
    private var hovered = false {
        didSet { refreshHighlight() }
    }
    private var hoverTrackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        isBordered = false
        imagePosition = .imageOnly
        wantsLayer = true
        layer?.cornerRadius = 6
        refreshHighlight()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    private func refreshHighlight() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            guard let self else { return }
            layer?.backgroundColor = hovered
                ? NSColor.labelColor.withAlphaComponent(0.14).cgColor
                : NSColor.clear.cgColor
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        hoverTrackingArea = area
        addTrackingArea(area)
    }

    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshHighlight()
    }
}

// MARK: - 菜单行情表格行（共享列宽，数字右对齐）

struct MiniSparklineData {
    var prices: [Double]
    var prevClose: Double
    var color: NSColor
}

private final class MiniSparklineView: NSView {
    private let data: MiniSparklineData

    init(data: MiniSparklineData) {
        self.data = data
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    // 鼠标事件全部穿透给所在行，保证悬停、左键详情、右键菜单正常工作
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let prices = data.prices
        guard prices.count >= 2, bounds.width > 6, bounds.height > 4 else { return }
        let rect = bounds.insetBy(dx: 1, dy: 2)
        var lo = prices.min() ?? 0
        var hi = prices.max() ?? 0
        if data.prevClose > 0 {
            lo = min(lo, data.prevClose)
            hi = max(hi, data.prevClose)
        }
        let range = max(hi - lo, 0.0001)
        func point(_ i: Int, _ p: Double) -> NSPoint {
            let x = rect.minX + CGFloat(i) / CGFloat(prices.count - 1) * rect.width
            let y = rect.minY + CGFloat((p - lo) / range) * rect.height
            return NSPoint(x: x, y: y)
        }
        if data.prevClose > 0 {
            let yBase = point(0, data.prevClose).y
            let base = NSBezierPath()
            base.setLineDash([2, 2], count: 2, phase: 0)
            base.move(to: NSPoint(x: rect.minX, y: yBase))
            base.line(to: NSPoint(x: rect.maxX, y: yBase))
            NSColor.tertiaryLabelColor.withAlphaComponent(0.55).setStroke()
            base.lineWidth = 0.6
            base.stroke()
        }
        let line = NSBezierPath()
        line.move(to: point(0, prices[0]))
        for i in 1..<prices.count { line.line(to: point(i, prices[i])) }

        if let fill = line.copy() as? NSBezierPath {
            fill.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            fill.line(to: NSPoint(x: rect.minX, y: rect.minY))
            fill.close()
            if let grad = NSGradient(starting: data.color.withAlphaComponent(0.24),
                                     ending: data.color.withAlphaComponent(0.01)) {
                grad.draw(in: fill, angle: -90)
            }
        }
        data.color.setStroke()
        line.lineWidth = 1.1
        line.lineJoinStyle = .round
        line.lineCapStyle = .round
        line.stroke()

        let last = point(prices.count - 1, prices[prices.count - 1])
        data.color.setFill()
        NSBezierPath(ovalIn: NSRect(x: last.x - 1.3, y: last.y - 1.3, width: 2.6, height: 2.6)).fill()
    }
}

final class MenuQuoteRowView: NSView {
    var onOpen: (() -> Void)?
    var onPin: (() -> Void)?          // 右键「钉在桌面」（当前已钉则不出现）
    var onUnpin: (() -> Void)?        // 右键「取消钉住」
    var onEditNote: (() -> Void)?     // 右键「添加/编辑备注…」
    var editNoteTitle: String = "添加备注…"
    var onColumnClick: ((Int) -> Void)?   // 表头专用：点某列（0 起）→ 按该列排序
    var onAdd: (() -> Void)?              // 右键「加入当前分组」
    private var hovered = false {
        didSet {
            layer?.backgroundColor = hovered
                ? (AppAppearanceState.shared.monoMode
                    ? NSColor.labelColor.withAlphaComponent(0.12).cgColor
                    : NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35).cgColor)
                : NSColor.clear.cgColor
        }
    }

    private let isHeader: Bool
    private let columnWidths: [CGFloat]
    private let sparklineWidth: CGFloat
    private var sparklineView: MiniSparklineView?
    private var labels: [NSTextField] = []
    private var hoverTrackingArea: NSTrackingArea?

    init(columns: [NSAttributedString], widths: [CGFloat], tip: String,
         isHeader: Bool = false, sparklineWidth: CGFloat = 0, sparkline: MiniSparklineData? = nil) {
        self.isHeader = isHeader
        self.columnWidths = widths
        self.sparklineWidth = sparklineWidth
        let overhead = sparklineWidth > 0 ? (24 + 12 + sparklineWidth + 16) : 60
        let width = widths.reduce(0, +) + overhead
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: isHeader ? 24 : 30))
        wantsLayer = true
        layer?.cornerRadius = 4
        for (index, value) in columns.enumerated() {
            let label = NSTextField(labelWithString: "")
            // 富文本必须自带段落对齐；仅设置 NSTextField.alignment 不会对齐其字形。
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = index == 0 ? .left : .right
            paragraph.lineBreakMode = .byTruncatingTail
            let alignedValue = NSMutableAttributedString(attributedString: value)
            alignedValue.addAttribute(.paragraphStyle, value: paragraph,
                                      range: NSRange(location: 0, length: alignedValue.length))
            label.attributedStringValue = alignedValue
            label.alignment = index == 0 ? .left : .right
            label.maximumNumberOfLines = 1
            label.lineBreakMode = .byTruncatingTail
            label.cell?.wraps = false
            label.cell?.isScrollable = false
            label.toolTip = value.string
            labels.append(label)
            addSubview(label)
        }
        toolTip = tip
        if !isHeader, sparklineWidth > 0, let sparkline {
            let sv = MiniSparklineView(data: sparkline)
            sparklineView = sv
            addSubview(sv)
        }
        layoutColumns()
    }

    private func layoutColumns() {
        var x: CGFloat = 12
        let overhead = sparklineWidth > 0 ? (24 + 12 + sparklineWidth + 16) : 60
        let colGap: CGFloat = sparklineWidth > 0 ? 8 : 12
        let extra = max(0, bounds.width - (columnWidths.reduce(0, +) + overhead))
        for (index, label) in labels.enumerated() {
            let width = columnWidths[index] + (index == 0 ? extra : 0)
            let height = ceil(label.intrinsicContentSize.height)
            label.frame = NSRect(x: x, y: floor((bounds.height - height) / 2), width: width, height: height)
            if index == 0, sparklineWidth > 0 {
                x += width + 6
                sparklineView?.frame = NSRect(x: x, y: floor((bounds.height - 16) / 2),
                                              width: sparklineWidth, height: 16)
                x += sparklineWidth + 6
            } else {
                x += width + colGap
            }
        }
    }

    override func layout() {
        super.layout()
        layoutColumns()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(rect: bounds,
                                 options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                 owner: self, userInfo: nil)
        hoverTrackingArea = area
        addTrackingArea(area)
    }

    /// 表头才有的手型光标，提示这里可以点
    override func resetCursorRects() {
        super.resetCursorRects()
        guard isHeader, onColumnClick != nil else { return }
        for label in labels { addCursorRect(label.frame.insetBy(dx: -8, dy: -6), cursor: .pointingHand) }
    }

    // 滚动时清悬停：滚走的行收不到 mouseExited 会一直亮着（见 hoverClearsOnScroll 注释）
    private var scrollHoverToken: NSObjectProtocol?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stopHoverClearsOnScroll(scrollHoverToken)
        scrollHoverToken = hoverClearsOnScroll { [weak self] in
            if self?.hovered == true { self?.hovered = false }
        }
    }

    deinit { stopHoverClearsOnScroll(scrollHoverToken) }

    override func mouseEntered(with event: NSEvent) { if !isHeader { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func mouseUp(with event: NSEvent) {
        // 表头：点哪一列就按哪一列排序（面板里唯一能点的地方）
        if isHeader, event.clickCount == 1, let onColumnClick {
            let point = convert(event.locationInWindow, from: nil)
            for (index, label) in labels.enumerated() {
                if label.frame.insetBy(dx: -8, dy: -6).contains(point) {
                    onColumnClick(index)
                    return
                }
            }
            return
        }
        guard !isHeader, event.clickCount == 1 else { return }
        enclosingMenuItem?.menu?.cancelTrackingWithoutAnimation()
        onOpen?()
    }

    override func rightMouseUp(with event: NSEvent) {
        guard onPin != nil || onUnpin != nil || onAdd != nil || onEditNote != nil else { return }
        enclosingMenuItem?.menu?.cancelTrackingWithoutAnimation()
        let m = NSMenu()
        if let onAdd {
            m.addItem(withTitle: "加入当前分组", action: #selector(addFired), keyEquivalent: "").target = self
            addHandler = onAdd
        }
        if let onEditNote {
            m.addItem(withTitle: editNoteTitle, action: #selector(editNoteFired), keyEquivalent: "").target = self
            editNoteHandler = onEditNote
        }
        if let onPin {
            m.addItem(withTitle: "钉在桌面", action: #selector(pinFired), keyEquivalent: "").target = self
            pinHandler = onPin
        }
        if let onUnpin {
            m.addItem(withTitle: "取消桌面钉窗", action: #selector(unpinFired), keyEquivalent: "").target = self
            unpinHandler = onUnpin
        }
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }

    private var pinHandler: (() -> Void)?
    private var unpinHandler: (() -> Void)?
    private var addHandler: (() -> Void)?
    private var editNoteHandler: (() -> Void)?
    @objc private func pinFired() { pinHandler?() }
    @objc private func unpinFired() { unpinHandler?() }
    @objc private func addFired() { addHandler?() }
    @objc private func editNoteFired() { editNoteHandler?() }
}
