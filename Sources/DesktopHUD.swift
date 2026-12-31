import AppKit
import SwiftUI

// MARK: - 桌面钉窗（单只股票的迷你置顶浮条）

struct HUDStyle: Codable {
    var mode: String = "full"      // full / price / pct
    var showName: Bool = true
    var fontSize: Double = 12
    var alpha: Double = 1.0

    static func key(for code: String) -> String { "hudStyle-\(code)" }
    static func load(code: String) -> HUDStyle {
        guard let data = UserDefaults.standard.data(forKey: key(for: code)),
              let s = try? JSONDecoder().decode(HUDStyle.self, from: data) else {
            return HUDStyle()
        }
        return s
    }
    func save(code: String) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        UserDefaults.standard.set(data, forKey: Self.key(for: code))
    }
}

enum HUDAlignMode: String {
    case rightColumn, leftColumn, topRow, bottomRow
}

final class DesktopHUDController: NSWindowController, NSWindowDelegate {
    private weak var appDelegate: AppDelegate?
    private var stock = Stock(code: "", alias: "")
    private var label: NSTextField!
    private var style = HUDStyle()
    private var lastQuote: Quote?

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        let panel = NSPanel(contentRect: NSRect(x: 200, y: 1000, width: 170, height: 34),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.isMovableByWindowBackground = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.appearance = NSApp.appearance      // 钉窗跟随应用外观设置

        let content = HUDContentView(frame: NSRect(x: 0, y: 0, width: 170, height: 34))
        // 游戏画面里纯文字很容易和背景混在一起，改成高对比胶囊底 + 边框。
        label = NSTextField(labelWithString: "…")
        label.font = .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
        label.shadow = {
            let sh = NSShadow()
            sh.shadowColor = NSColor.black.withAlphaComponent(0.28)
            sh.shadowBlurRadius = 2
            sh.shadowOffset = NSSize(width: 0, height: -1)
            return sh
        }()
        label.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: content.centerXAnchor),
            label.centerYAnchor.constraint(equalTo: content.centerYAnchor),
        ])
        panel.contentView = content
        super.init(window: panel)
        panel.delegate = self
        content.onClick = { [weak self] in
            guard let self, !self.stock.code.isEmpty else { return }
            self.appDelegate?.openDetail(self.stock)
        }
        content.onMenu = { [weak self] in
            let m = NSMenu()
            if let self, !self.stock.code.isEmpty {
                let hasNote = !(self.appDelegate?.manageNote(code: self.stock.code).isEmpty ?? true)
                let note = NSMenuItem(title: hasNote ? "编辑备注…" : "添加备注…",
                                      action: #selector(Self.noteAction), keyEquivalent: "")
                note.target = self
                m.addItem(note)
                m.addItem(.separator())

                // 显示内容子菜单
                let styleMenu = NSMenu()
                for (val, title) in [("full", "完整（现价 + 涨跌幅）"),
                                     ("price", "仅现价"),
                                     ("pct", "仅涨跌幅")] {
                    let it = NSMenuItem(title: title, action: #selector(Self.setModeAction(_:)), keyEquivalent: "")
                    it.target = self
                    it.representedObject = val
                    it.state = self.style.mode == val ? .on : .off
                    styleMenu.addItem(it)
                }
                styleMenu.addItem(.separator())
                let nameItem = NSMenuItem(title: "显示名称", action: #selector(Self.toggleNameAction), keyEquivalent: "")
                nameItem.target = self
                nameItem.state = self.style.showName ? .on : .off
                styleMenu.addItem(nameItem)
                let styleParent = NSMenuItem(title: "显示内容", action: nil, keyEquivalent: "")
                styleParent.submenu = styleMenu
                m.addItem(styleParent)

                // 字号子菜单
                let fontMenu = NSMenu()
                for sz in [11.0, 12.0, 13.0, 14.0] {
                    let it = NSMenuItem(title: "\(Int(sz))pt", action: #selector(Self.setFontAction(_:)), keyEquivalent: "")
                    it.target = self
                    it.representedObject = sz
                    it.state = abs(self.style.fontSize - sz) < 0.1 ? .on : .off
                    fontMenu.addItem(it)
                }
                let fontParent = NSMenuItem(title: "字号", action: nil, keyEquivalent: "")
                fontParent.submenu = fontMenu
                m.addItem(fontParent)

                // 透明度子菜单
                let alphaMenu = NSMenu()
                for a in [1.0, 0.85, 0.70, 0.55] {
                    let it = NSMenuItem(title: "\(Int(round(a * 100)))%", action: #selector(Self.setAlphaAction(_:)), keyEquivalent: "")
                    it.target = self
                    it.representedObject = a
                    it.state = abs(self.style.alpha - a) < 0.02 ? .on : .off
                    alphaMenu.addItem(it)
                }
                let alphaParent = NSMenuItem(title: "透明度", action: nil, keyEquivalent: "")
                alphaParent.submenu = alphaMenu
                m.addItem(alphaParent)

                // 一键对齐排列
                let alignMenu = NSMenu()
                for (mode, title) in [(HUDAlignMode.rightColumn, "右侧纵向对齐"),
                                      (.leftColumn, "左侧纵向对齐"),
                                      (.topRow, "顶部横向对齐"),
                                      (.bottomRow, "底部横向对齐")] {
                    let it = NSMenuItem(title: title, action: #selector(Self.alignAction(_:)), keyEquivalent: "")
                    it.target = self
                    it.representedObject = mode.rawValue
                    alignMenu.addItem(it)
                }
                let alignParent = NSMenuItem(title: "对齐全部胶囊", action: nil, keyEquivalent: "")
                alignParent.submenu = alignMenu
                m.addItem(alignParent)
                m.addItem(.separator())
            }
            let unpin = NSMenuItem(title: "取消钉住", action: #selector(Self.unpinAction), keyEquivalent: "")
            unpin.target = self
            m.addItem(unpin)
            let detail = NSMenuItem(title: "查看详情", action: #selector(Self.detailAction), keyEquivalent: "")
            detail.target = self
            m.addItem(detail)
            return m
        }
    }

    private static func frameKey(_ code: String) -> String { "hudFrame-\(code)" }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    @objc private func unpinAction() {
        guard !stock.code.isEmpty else { return }
        appDelegate?.unpin(stock.code)
    }
    @objc private func detailAction() {
        if !stock.code.isEmpty { appDelegate?.openDetail(stock) }
    }
    @objc private func noteAction() {
        guard !stock.code.isEmpty else { return }
        appDelegate?.promptEditNote(for: stock)
    }
    @objc private func setModeAction(_ sender: NSMenuItem) {
        guard let m = sender.representedObject as? String else { return }
        style.mode = m
        style.save(code: stock.code)
        render(quote: lastQuote)
    }
    @objc private func toggleNameAction() {
        style.showName.toggle()
        style.save(code: stock.code)
        render(quote: lastQuote)
    }
    @objc private func setFontAction(_ sender: NSMenuItem) {
        guard let sz = sender.representedObject as? Double else { return }
        style.fontSize = sz
        style.save(code: stock.code)
        render(quote: lastQuote)
    }
    @objc private func setAlphaAction(_ sender: NSMenuItem) {
        guard let a = sender.representedObject as? Double else { return }
        style.alpha = a
        style.save(code: stock.code)
        window?.alphaValue = CGFloat(a)
    }
    @objc private func alignAction(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String,
              let mode = HUDAlignMode(rawValue: raw) else { return }
        appDelegate?.alignAllHUDs(mode: mode)
    }

    func show(stock: Stock, quote: Quote?, cascadeIndex: Int = 0) {
        self.stock = stock
        self.style = HUDStyle.load(code: stock.code)
        window?.alphaValue = CGFloat(min(max(style.alpha, 0.35), 1.0))
        render(quote: quote)
        let savedRect = UserDefaults.standard.string(forKey: Self.frameKey(stock.code)).map({ NSRectFromString($0) })
        let legacyRect = UserDefaults.standard.string(forKey: "hudFrame").map({ NSRectFromString($0) })
        let isOnAnyScreen: (NSRect) -> Bool = { rect in
            guard rect.width > 10, rect.height > 10 else { return false }
            return NSScreen.screens.contains { screen in
                let inter = screen.visibleFrame.intersection(rect)
                return inter.width >= 24 && inter.height >= 20
            }
        }
        if let saved = savedRect, isOnAnyScreen(saved) {
            window?.setFrame(saved, display: false)
        } else if let legacy = legacyRect, isOnAnyScreen(legacy) {
            // 旧版本只能钉一只、位置存在 hudFrame 里，这里接过来
            window?.setFrame(legacy, display: false)
            UserDefaults.standard.removeObject(forKey: "hudFrame")
        } else if let screen = NSScreen.main?.visibleFrame, let win = window {
            // 多只钉窗从右下角往上错开排，避免叠在一起
            let size = win.frame.size
            let origin = NSPoint(x: screen.maxX - size.width - 24,
                                 y: screen.minY + 24 + CGFloat(cascadeIndex) * 40)
            win.setFrame(NSRect(origin: origin, size: size), display: false)
        }
        window?.orderFrontRegardless()      // nonactivating 面板，不会抢焦点
    }

    func setHidden(_ hidden: Bool) {
        if hidden {
            window?.orderOut(nil)
        } else if !stock.code.isEmpty, window?.isVisible != true {
            window?.orderFrontRegardless()
        }
    }

    func refresh(quotes: [String: Quote]) {
        guard window?.isVisible == true else { return }
        render(quote: quotes[stock.code])
    }

    private func render(quote: Quote?) {
        lastQuote = quote
        let fs = CGFloat(min(max(style.fontSize, 10), 18))
        let note = appDelegate?.manageNote(code: stock.code) ?? ""
        window?.contentView?.toolTip = note.isEmpty
            ? "\(stock.alias)（点击查看详情，拖动移动，右键菜单）"
            : "\(stock.alias)\n备注：\(note)"
        let s = NSMutableAttributedString()
        if style.showName {
            s.append(NSAttributedString(string: stock.alias, attributes: [
                .font: NSFont.systemFont(ofSize: fs, weight: .medium),
                .foregroundColor: NSColor.labelColor,
            ]))
        }
        guard let q = quote else {
            if s.length > 0 { s.append(NSAttributedString(string: "  ")) }
            s.append(NSAttributedString(string: "…", attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fs, weight: .medium),
                .foregroundColor: NSColor.secondaryLabelColor,
            ]))
            label.attributedStringValue = s
            resize()
            return
        }
        guard let ad = appDelegate else { return }
        let needSpace = { s.length > 0 ? "  " : "" }
        if style.mode == "full" || style.mode == "price" {
            s.append(NSAttributedString(string: needSpace() + ad.fmtPublic(q.price, code: stock.code), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fs, weight: .semibold),
                .foregroundColor: NSColor.labelColor,
            ]))
        }
        if style.mode == "full" || style.mode == "pct" {
            let c = ad.pctColorPublic(q)
            s.append(NSAttributedString(string: needSpace() + ad.pctTextPublic(q), attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: fs, weight: .semibold),
                .foregroundColor: c,
            ]))
        }
        label.attributedStringValue = s
        resize()
    }

    private func resize() {
        let fs = CGFloat(min(max(style.fontSize, 10), 18))
        let size = label.intrinsicContentSize
        let w = max(size.width + 24, 54)
        let h: CGFloat = max(28, round(fs * 2.2) + 8)
        guard let win = window else { return }
        var f = win.frame
        // 保持左上角不动
        f.origin.y += f.height - h
        f.size = NSSize(width: w, height: h)
        win.setFrame(f, display: true)
    }

    func windowDidMove(_ notification: Notification) {
        guard let f = window?.frame, !stock.code.isEmpty else { return }
        UserDefaults.standard.set(NSStringFromRect(f), forKey: Self.frameKey(stock.code))
    }
}

/// 钉窗内容视图：接管全部点击（点=详情，右键=菜单，拖=移动窗口）
final class HUDContentView: NSView {
    var onClick: (() -> Void)?
    var onMenu: (() -> NSMenu)?
    /// 液态玻璃胶囊背景（SwiftUI 自绘，折射桌面）；文字层叠在其上。
    private let glassHost = NSHostingView(rootView: HUDGlassBackground())
    private var dragStartScreen: NSPoint?
    private var lastDragScreen: NSPoint?
    private var didDrag = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        glassHost.frame = bounds
        glassHost.autoresizingMask = [.width, .height]
        addSubview(glassHost, positioned: .below, relativeTo: nil)
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    override func draw(_ dirtyRect: NSRect) {
        // 背景交给 glassHost 的液态玻璃胶囊；这里不再画实底，保持玻璃通透。
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        if getenv("GUPIAO_DEBUG") != nil { NSLog("gupiao: HUD mouseDown") }
        let p = NSEvent.mouseLocation
        dragStartScreen = p
        lastDragScreen = p
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let win = window, let start = dragStartScreen, let last = lastDragScreen else { return }
        let cur = NSEvent.mouseLocation
        if !didDrag && hypot(cur.x - start.x, cur.y - start.y) < 3 {
            return
        }
        didDrag = true
        let dx = cur.x - last.x
        let dy = cur.y - last.y
        lastDragScreen = cur
        var origin = win.frame.origin
        origin.x += dx
        origin.y += dy
        // 吸附屏幕边缘（距离 <= 12pt 时自动贴齐 8pt 边距）
        if let vf = (win.screen ?? NSScreen.main)?.visibleFrame {
            let margin: CGFloat = 8
            let snap: CGFloat = 12
            let w = win.frame.width
            let h = win.frame.height
            if abs(origin.x - (vf.minX + margin)) <= snap { origin.x = vf.minX + margin }
            else if abs((origin.x + w) - (vf.maxX - margin)) <= snap { origin.x = vf.maxX - margin - w }
            if abs(origin.y - (vf.minY + margin)) <= snap { origin.y = vf.minY + margin }
            else if abs((origin.y + h) - (vf.maxY - margin)) <= snap { origin.y = vf.maxY - margin - h }
        }
        win.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        let dragged = didDrag
        dragStartScreen = nil
        lastDragScreen = nil
        didDrag = false
        if getenv("GUPIAO_DEBUG") != nil {
            NSLog("gupiao: HUD mouseUp clickCount=\(event.clickCount) dragged=\(dragged) onClick=\(onClick != nil ? "set" : "nil")")
        }
        guard !dragged, event.clickCount == 1 else { return }
        onClick?()
    }

    // 无障碍：支持 AXPress（VoiceOver/自动化触发）
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { "桌面钉窗，点按查看详情" }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func rightMouseUp(with event: NSEvent) {
        if let m = onMenu?() {
            NSMenu.popUpContextMenu(m, with: event, for: self)
        }
    }
}

/// 钉窗液态玻璃胶囊背景：与详情浮窗同一套玻璃语言（折射桌面）。
/// 背景底色透明度实时跟随全局背景不透明度设置（文字始终保持清晰）。
private struct HUDGlassBackground: View {
    @ObservedObject private var state = AppAppearanceState.shared
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let opacity = min(max(state.bgOpacity, 0), 1)
        let isDark = colorScheme == .dark
        let solidBase = isDark
            ? Color(red: 0.11, green: 0.11, blue: 0.12)
            : Color(red: 0.96, green: 0.96, blue: 0.97)
        let isFullSolid = opacity >= 0.98
        let tintAlpha = isFullSolid ? 1.0 : AppAppearanceState.smoothTintAlpha(for: opacity)
        let blurWeight = AppAppearanceState.smoothBlurWeight(for: opacity)
        ZStack {
            if !isFullSolid {
                if #available(macOS 26.0, *) {
                    Capsule().fill(Color.clear).glassEffect(.clear, in: Capsule())
                    if blurWeight > 0.005 {
                        Capsule().fill(Color.clear).glassEffect(.regular, in: Capsule())
                            .opacity(blurWeight)
                    }
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            if tintAlpha > 0.005 {
                Capsule()
                    .fill(solidBase.opacity(tintAlpha))
            }
            Capsule()
                .stroke(Color(NSColor.labelColor).opacity(0.12 + opacity * 0.08), lineWidth: 1)
        }
    }
}
