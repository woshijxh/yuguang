import AppKit
import SwiftUI

// MARK: - 管理自选股窗口（内嵌搜索添加）

/// 管理窗整窗液态玻璃底：SwiftUI 画玻璃，AppKit 表格/搜索控件透明叠在其上。
fileprivate struct ManageGlassBackground: View {
    var body: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .windowGlassSurface()
    }
}

/// 管理窗自绘标题条（关闭 + 标题 + 拖动），与详情浮窗标题条一致。
fileprivate struct ManageTitleBar: View {
    let title: String
    var onClose: () -> Void
    var onDrag: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .liquidGlassCapsule(interactive: true)
            }
            .buttonStyle(.plain)
            .help("关闭（ESC）")
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
        }
        .padding(.leading, 10)
        .padding(.trailing, 14)
        .frame(maxWidth: .infinity)
        .frame(height: 40)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 2)
                .onChanged { _ in onDrag() }
        )
    }
}

final class ManageWindowController: NSWindowController, NSWindowDelegate, NSSearchFieldDelegate,
                                     NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
    private weak var appDelegate: AppDelegate?
    private var tableView: NSTableView!
    private var searchTableView: NSTableView!
    private var searchField: NSSearchField!
    private var keepSearchCheck: NSButton!
    private var statusLabel: NSTextField!
    private var stocks: [Stock] = []
    private var bar: Set<String> = []
    private var results: [SearchResult] = []
    private var debounce: Timer?
    private var keyMonitor: Any?
    private var widthFiller: ListWidthFiller?
    private var searchWidthFiller: ListWidthFiller?
    private var groupPopUp: NSPopUpButton!
    private var catalogMode = false
    private var catalogQuotes: [String: Quote] = [:]
    /// 管理窗口内部拖拽排序用的粘贴板类型
    private static let dragType = NSPasteboard.PasteboardType("dev.gupiao.stockrow")

    init(appDelegate: AppDelegate) {
        self.appDelegate = appDelegate
        // 与详情窗一致的液态玻璃无边框浮窗（标题条改由 SwiftUI 自绘）
        let (win, content) = FloatingPanel.make(title: "管理自选股", width: 1240, height: 480,
                                                showsTitle: false, liquidGlass: true)
        super.init(window: win)
        win.delegate = self
        win.level = .normal          // 1240 宽管理窗不强制置顶，避免切去浏览器查代码时遮挡
        // 玻璃底：SwiftUI 画整窗玻璃，AppKit 表格/搜索透明叠在其上
        let glass = NSHostingView(rootView: ManageGlassBackground())
        glass.frame = content.bounds
        glass.autoresizingMask = [.width, .height]
        content.addSubview(glass)
        NotificationCenter.default.addObserver(self, selector: #selector(editEnded(_:)),
                                               name: NSControl.textDidEndEditingNotification, object: nil)
        buildUI(in: content, height: 480)
        // 自绘标题条：关闭 + 标题 + 拖动（无边框窗无原生红绿灯）
        let titleBar = NSHostingView(rootView: ManageTitleBar(
            title: "管理自选股",
            onClose: { [weak self] in self?.closeManage() },
            onDrag: { [weak self] in
                guard let win = self?.window, let ev = NSApp.currentEvent else { return }
                win.performDrag(with: ev)
            }
        ))
        titleBar.frame = NSRect(x: 0, y: 480 - 40, width: 1240, height: 40)
        titleBar.autoresizingMask = [.width, .minYMargin]
        content.addSubview(titleBar)
        reloadFromConfig()
    }

    required init?(coder: NSCoder) { fatalError("unsupported") }

    /// 自绘关闭按钮用（无边框窗无原生红绿灯）；ESC 仍走 keyMonitor。
    func closeManage() {
        debounce?.invalidate()
        debounce = nil
        window?.orderOut(nil)
    }

    override func showWindow(_ sender: Any?) {
        present(focusingSearch: false)
    }

    func showSearchPane() {
        present(focusingSearch: true)
    }

    private func present(focusingSearch: Bool) {
        installKeyMonitor()
        reloadFromConfig()
        refreshCatalogQuotes()
        window?.center()
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window?.makeFirstResponder(focusingSearch ? searchField : tableView)
    }

    private func buildUI(in content: NSView, height: CGFloat) {
        // 左列：搜索 / 热门标的行情板。搜索与当前分组管理在同一个窗口里完成。
        searchField = NSSearchField(frame: NSRect(x: 16, y: height - 88, width: 224, height: 26))
        searchField.placeholderString = "名称 / 拼音 / 代码"
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchSubmitted)
        searchField.sendsWholeSearchString = false
        searchField.sendsSearchStringImmediately = true
        content.addSubview(searchField)

        keepSearchCheck = NSButton(checkboxWithTitle: "连续加", target: nil, action: nil)
        keepSearchCheck.frame = NSRect(x: 246, y: height - 85, width: 70, height: 20)
        keepSearchCheck.font = .systemFont(ofSize: 11)
        keepSearchCheck.toolTip = "添加后保留搜索关键词，方便连续添加多只相关标的"
        content.addSubview(keepSearchCheck)

        let batchBtn = NSButton(title: "批量", target: self, action: #selector(batchAddClicked))
        batchBtn.bezelStyle = .rounded
        batchBtn.frame = NSRect(x: 320, y: height - 88, width: 64, height: 26)
        batchBtn.toolTip = "批量粘贴代码一次添加（如：600519 00700 AAPL）"
        content.addSubview(batchBtn)

        let searchScroll = NSScrollView(frame: NSRect(x: 16, y: 44, width: 368, height: height - 144))
        searchScroll.autoresizingMask = .height
        searchScroll.hasVerticalScroller = true
        searchScroll.scrollerStyle = .overlay
        searchScroll.automaticallyAdjustsContentInsets = false
        searchScroll.drawsBackground = false
        searchScroll.borderType = .noBorder
        searchTableView = NSTableView()
        searchTableView.backgroundColor = .clear
        searchTableView.usesAlternatingRowBackgroundColors = false
        searchTableView.rowHeight = 30
        searchTableView.intercellSpacing = NSSize(width: 4, height: 0)
        searchTableView.columnAutoresizingStyle = .noColumnAutoresizing
        let searchColumns: [(String, String, CGFloat, NSTextAlignment)] = [
            ("name", "名称", 100, .left),
            ("code", "代码", 90, .left),
            ("kind", "类型", 64, .center),
            ("state", "状态", 82, .right),
        ]
        for (id, title, width, align) in searchColumns {
            searchTableView.addTableColumn(ListStyle.column(id, title, width: width, align: align,
                                                             minWidth: id == "name" ? 80 : width))
        }
        searchTableView.dataSource = self
        searchTableView.delegate = self
        searchTableView.doubleAction = #selector(rowDoubleClicked)
        searchTableView.target = self
        searchScroll.documentView = searchTableView
        content.addSubview(searchScroll)
        searchWidthFiller = ListWidthFiller(searchTableView, flexColumn: "name")

        let divider = NSBox()
        divider.boxType = .separator
        divider.frame = NSRect(x: 386, y: 76, width: 1, height: height - 116)
        divider.autoresizingMask = .height
        content.addSubview(divider)

        // 右列：当前分组的自选管理表。
        let scroll = NSScrollView(frame: NSRect(x: 400, y: 76, width: 824, height: height - 116))
        scroll.autoresizingMask = .height
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        tableView = NSTableView()
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.rowHeight = 30
        tableView.intercellSpacing = NSSize(width: 4, height: 0)
        tableView.columnAutoresizingStyle = .noColumnAutoresizing
        let definitions: [(String, String, CGFloat, NSTextAlignment)] = [
            ("bar", "状态栏", 48, .center),
            ("alias", "名称", 116, .left),
            ("price", "现价", 80, .right), ("change", "涨跌额", 72, .right), ("pct", "涨跌幅", 72, .right),
            ("holding", "持仓", 68, .right), ("cost", "成本价", 68, .right),
            ("alertPrice", "止盈价", 66, .right), ("alertPriceLow", "止损价", 66, .right),
            ("code", "代码", 96, .left),
        ]
        for (id, title, width, align) in definitions {
            tableView.addTableColumn(ListStyle.column(id, title, width: width, align: align,
                                                       minWidth: id == "alias" ? 100 : width))
        }
        tableView.dataSource = self
        tableView.delegate = self
        tableView.registerForDraggedTypes([Self.dragType])
        tableView.setDraggingSourceOperationMask(.move, forLocal: true)
        let ctxMenu = NSMenu()
        ctxMenu.delegate = self
        tableView.menu = ctxMenu
        scroll.documentView = tableView
        content.addSubview(scroll)
        widthFiller = ListWidthFiller(tableView, flexColumn: "alias")

        let hint = NSTextField(labelWithString: "拖动排序 · 双击改名/填持仓提醒 · 右键详情/备注/移组 · 勾选上状态栏 · ⌫ 删除")
        hint.frame = NSRect(x: 400, y: 50, width: 824, height: 14)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = .secondaryLabelColor
        hint.lineBreakMode = .byTruncatingTail
        content.addSubview(hint)

        statusLabel = NSTextField(labelWithString: "")
        statusLabel.alignment = .center
        statusLabel.frame = NSRect(x: 16, y: 17, width: 368, height: 18)
        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        content.addSubview(statusLabel)
        showCatalog()

        let delBtn = NSButton(title: "移除", target: self, action: #selector(removeClicked))
        delBtn.bezelStyle = .rounded
        delBtn.frame = NSRect(x: 400, y: 12, width: 88, height: 26)
        content.addSubview(delBtn)

        let upBtn = NSButton(title: "上移", target: self, action: #selector(moveSelUp))
        upBtn.bezelStyle = .rounded
        upBtn.frame = NSRect(x: 496, y: 12, width: 88, height: 26)
        content.addSubview(upBtn)

        let downBtn = NSButton(title: "下移", target: self, action: #selector(moveSelDown))
        downBtn.bezelStyle = .rounded
        downBtn.frame = NSRect(x: 592, y: 12, width: 88, height: 26)
        content.addSubview(downBtn)

        let editHoldingBtn = NSButton(title: "持仓/提醒", target: self, action: #selector(editSelectedHoldingClicked))
        editHoldingBtn.bezelStyle = .rounded
        editHoldingBtn.frame = NSRect(x: 688, y: 12, width: 92, height: 26)
        editHoldingBtn.toolTip = "一次编辑选中股票的持仓股数、成本价、止盈价、止损价与备注"
        content.addSubview(editHoldingBtn)

        // 分组：切换 / 新建 / 重命名 / 删除（每组各自的自选列表与状态栏勾选）
        let groupLabel = NSTextField(labelWithString: "分组")
        groupLabel.frame = NSRect(x: 790, y: 17, width: 30, height: 16)
        groupLabel.font = .systemFont(ofSize: 11)
        groupLabel.textColor = .secondaryLabelColor
        content.addSubview(groupLabel)

        groupPopUp = NSPopUpButton(frame: NSRect(x: 822, y: 11, width: 150, height: 28), pullsDown: false)
        groupPopUp.target = self
        groupPopUp.action = #selector(groupChanged)
        groupPopUp.font = .systemFont(ofSize: 12)
        content.addSubview(groupPopUp)

        let newGroupBtn = NSButton(title: "＋ 分组", target: self, action: #selector(newGroupClicked))
        newGroupBtn.bezelStyle = .rounded
        newGroupBtn.frame = NSRect(x: 980, y: 12, width: 74, height: 26)
        content.addSubview(newGroupBtn)

        let renameGroupBtn = NSButton(title: "重命名", target: self, action: #selector(renameGroupClicked))
        renameGroupBtn.bezelStyle = .rounded
        renameGroupBtn.frame = NSRect(x: 1060, y: 12, width: 74, height: 26)
        content.addSubview(renameGroupBtn)

        let deleteGroupBtn = NSButton(title: "删除组", target: self, action: #selector(deleteGroupClicked))
        deleteGroupBtn.bezelStyle = .rounded
        deleteGroupBtn.frame = NSRect(x: 1140, y: 12, width: 74, height: 26)
        content.addSubview(deleteGroupBtn)
    }

    // MARK: 左侧搜索添加

    /// 搜索框为空时展示热门大盘 / 行业 / 概念 / 海外标的。
    private func showCatalog() {
        catalogMode = true
        results = SectorCatalog.entries.map { SearchResult(code: $0.code, name: $0.name, kind: $0.group) }
        statusLabelShow("热门标的　↑↓ 选择 · ⏎/双击加入当前分组", color: .secondaryLabelColor)
        searchTableView.reloadData()
        let codes = results.map(\.code).filter { catalogQuotes[$0] == nil }
        guard !codes.isEmpty else { return }
        Market.fetchQuotes(codes) { [weak self] parsed in
            guard let self else { return }
            self.catalogQuotes.merge(parsed) { _, new in new }
            if self.catalogMode { self.searchTableView.reloadData() }
        }
    }

    func refreshCatalogQuotes() {
        catalogQuotes.removeAll()
        if catalogMode { showCatalog() }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(moveDown(_:)), #selector(moveUp(_:)):
            guard !results.isEmpty else { return true }
            let delta = commandSelector == #selector(moveDown(_:)) ? 1 : -1
            let current = searchTableView.selectedRow >= 0 ? searchTableView.selectedRow : (delta > 0 ? -1 : 0)
            let target = min(max(current + delta, 0), results.count - 1)
            searchTableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
            searchTableView.scrollRowToVisible(target)
            return true
        default:
            return false
        }
    }

    func controlTextDidChange(_ obj: Notification) {
        guard let field = obj.object as? NSSearchField, field === searchField else { return }
        debounce?.invalidate()
        let q = field.stringValue.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            showCatalog()
            return
        }
        catalogMode = false
        debounce = makeCommonTimer(interval: 0.3, repeats: false) { [weak self] in
            guard let self, !self.searchField.stringValue.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self.statusLabelShow("搜索中…", color: .secondaryLabelColor)
            let query = self.searchField.stringValue
            StockSearch.fetch(query) { [weak self] res in
                guard let self, self.window?.isVisible == true,
                      query == self.searchField.stringValue else { return }
                self.results = res
                self.searchTableView.reloadData()
                if res.isEmpty {
                    self.statusLabelShow("没有找到「\(query)」", color: .secondaryLabelColor)
                } else {
                    self.statusLabelShow("\(res.count) 条结果，回车或双击添加", color: .secondaryLabelColor)
                }
            }
        }
    }

    @objc func searchSubmitted() {
        let row = searchTableView.selectedRow >= 0 ? searchTableView.selectedRow : 0
        guard results.indices.contains(row) else { return }
        add(results[row])
    }

    @objc func rowDoubleClicked() {
        guard results.indices.contains(searchTableView.clickedRow) else { return }
        add(results[searchTableView.clickedRow])
    }

    private func add(_ r: SearchResult) {
        if appDelegate?.manageStocks().contains(where: { $0.code == r.code }) == true {
            statusLabelShow("「\(r.name)」已在当前自选中", color: .systemOrange)
            return
        }
        statusLabelShow("验证 \(r.code)…", color: .secondaryLabelColor)
        StockSearch.verify(r.code) { [weak self] ok in
            guard let self, self.window?.isVisible == true else { return }
            guard ok else {
                self.statusLabelShow("「\(r.name)」(\(r.code)) 行情接口无此代码，已跳过", color: .systemOrange)
                return
            }
            self.appDelegate?.manageAddStock(Stock(code: r.code, alias: r.name))
            self.reloadFromConfig()
            if self.keepSearchCheck.state != .on {
                self.searchField.stringValue = ""
                self.showCatalog()
            }
            self.statusLabelShow("✓ 已添加 \(r.name)（\(r.code)）", color: .systemGreen)
            self.window?.makeFirstResponder(self.searchField)
        }
    }

    @objc private func batchAddClicked() {
        guard let ad = appDelegate,
              let raw = ad.promptBatchCodes() else { return }
        let tokens = raw
            .components(separatedBy: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ",，;；、")))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let codes = Array(NSOrderedSet(array: tokens.compactMap { Self.normalizeCode($0) })) as? [String] ?? []
        guard !codes.isEmpty else {
            statusLabelShow("未识别到有效股票代码", color: .systemOrange)
            return
        }
        let existing = Set(ad.manageStocks().map(\.code))
        let candidates = codes.filter { !existing.contains($0) }
        guard !candidates.isEmpty else {
            statusLabelShow("这些代码都已在当前分组里", color: .systemOrange)
            return
        }
        statusLabelShow("正在验证 \(candidates.count) 只代码…", color: .secondaryLabelColor)
        let chunks = stride(from: 0, to: candidates.count, by: 50).map {
            Array(candidates[$0..<min($0 + 50, candidates.count)])
        }
        var validNames: [String: String] = [:]
        let group = DispatchGroup()
        for batch in chunks {
            group.enter()
            Market.fetchQuotesWithNames(batch) { names in
                validNames.merge(names) { _, new in new }
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            guard let self, let ad = self.appDelegate else { return }
            var added = 0
            for code in candidates {
                if let name = validNames[code] {
                    ad.manageAddStock(Stock(code: code, alias: name.isEmpty ? code : name))
                    added += 1
                }
            }
            self.reloadFromConfig()
            let skipped = candidates.count - added
            if added > 0 {
                self.statusLabelShow("✓ 批量添加 \(added) 只" + (skipped > 0 ? "，跳过无效 \(skipped) 只" : ""),
                                     color: .systemGreen)
            } else {
                self.statusLabelShow("未能验证通过任何代码（跳过 \(skipped) 只）", color: .systemOrange)
            }
        }
    }

    /// 把常见裸代码规整成腾讯行情代码：600519→sh600519，000001/300750→sz，00700→hk00700，AAPL→usAAPL
    static func normalizeCode(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return nil }
        let lower = t.lowercased()
        for prefix in ["sh", "sz", "hk", "us", "jj", "pt"] where lower.hasPrefix(prefix) && t.count > prefix.count {
            if prefix == "us" { return "us" + t.dropFirst(2).uppercased() }
            return prefix + t.dropFirst(prefix.count)
        }
        let digitsOnly = t.allSatisfy(\.isNumber)
        if digitsOnly {
            if t.count == 6 {
                if t.hasPrefix("6") || t.hasPrefix("5") { return "sh" + t }
                if t.hasPrefix("0") || t.hasPrefix("3") || t.hasPrefix("1") { return "sz" + t }
            }
            if t.count == 5 { return "hk" + t }
            return nil
        }
        if t.range(of: #"^[A-Za-z][A-Za-z0-9.]*$"#, options: .regularExpression) != nil {
            return "us" + t.uppercased()
        }
        return nil
    }

    // MARK: 右侧表右键菜单（NSMenuDelegate）

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let row = tableView.clickedRow >= 0 ? tableView.clickedRow : tableView.selectedRow
        guard stocks.indices.contains(row), let ad = appDelegate else { return }
        tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        let s = stocks[row]

        let detail = NSMenuItem(title: "查看详情", action: #selector(ctxOpenDetail(_:)), keyEquivalent: "")
        detail.target = self; detail.representedObject = s
        menu.addItem(detail)

        let hasNote = !ad.manageNote(code: s.code).isEmpty
        let note = NSMenuItem(title: hasNote ? "编辑备注…" : "添加备注…", action: #selector(ctxEditNote(_:)), keyEquivalent: "")
        note.target = self; note.representedObject = s
        menu.addItem(note)

        let holding = NSMenuItem(title: "编辑持仓 / 止盈止损…", action: #selector(ctxEditHolding(_:)), keyEquivalent: "")
        holding.target = self; holding.representedObject = s
        menu.addItem(holding)

        let pinned = ad.isPinned(s.code)
        let pin = NSMenuItem(title: pinned ? "取消桌面钉窗" : "钉在桌面", action: #selector(ctxTogglePin(_:)), keyEquivalent: "")
        pin.target = self; pin.representedObject = s
        menu.addItem(pin)

        let copy = NSMenuItem(title: "复制代码 (\(s.code))", action: #selector(ctxCopyCode(_:)), keyEquivalent: "")
        copy.target = self; copy.representedObject = s.code
        menu.addItem(copy)

        let activeGroup = ad.manageActiveGroupName()
        let others = ad.manageGroupNames().filter { $0 != activeGroup }
        if !others.isEmpty {
            menu.addItem(.separator())
            let moveSub = NSMenu()
            let copySub = NSMenu()
            for name in others {
                let mItem = NSMenuItem(title: name, action: #selector(ctxMoveToGroup(_:)), keyEquivalent: "")
                mItem.target = self; mItem.representedObject = (s, name)
                moveSub.addItem(mItem)
                let cItem = NSMenuItem(title: name, action: #selector(ctxCopyToGroup(_:)), keyEquivalent: "")
                cItem.target = self; cItem.representedObject = (s, name)
                copySub.addItem(cItem)
            }
            let moveParent = NSMenuItem(title: "移动到分组", action: nil, keyEquivalent: "")
            moveParent.submenu = moveSub
            menu.addItem(moveParent)
            let copyParent = NSMenuItem(title: "复制到分组", action: nil, keyEquivalent: "")
            copyParent.submenu = copySub
            menu.addItem(copyParent)
        }

        menu.addItem(.separator())
        let del = NSMenuItem(title: "从当前分组移除", action: #selector(removeClicked), keyEquivalent: "")
        del.target = self
        menu.addItem(del)
    }

    @objc private func ctxOpenDetail(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Stock else { return }
        appDelegate?.openDetail(s)
    }
    @objc private func ctxEditNote(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Stock else { return }
        appDelegate?.promptEditNote(for: s)
    }
    @objc private func ctxEditHolding(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Stock else { return }
        promptEditHoldingDialog(for: s)
    }
    @objc private func editSelectedHoldingClicked() {
        let row = tableView.selectedRow
        guard stocks.indices.contains(row) else {
            statusLabelShow("请先在右侧列表选中一只股票", color: .secondaryLabelColor)
            return
        }
        promptEditHoldingDialog(for: stocks[row])
    }

    /// 集中编辑持仓、成本、止盈、止损与备注，避免在表格小格里反复双击
    private func promptEditHoldingDialog(for s: Stock) {
        guard let ad = appDelegate else { return }
        let alert = NSAlert()
        alert.messageText = "编辑持仓与提醒 · \(s.alias) (\(s.code))"
        alert.informativeText = "留空或填 0 表示清除该项；按 Tab 在各输入框间切换。"
        alert.addButton(withTitle: "保存")
        alert.addButton(withTitle: "取消")

        func numStr(_ v: Double) -> String {
            guard v > 0 else { return "" }
            return v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)
        }

        let container = NSView(frame: NSRect(x: 0, y: 0, width: 290, height: 158))
        let specs: [(label: String, value: String, placeholder: String)] = [
            ("持仓股数", numStr(ad.manageHolding(code: s.code)), "如 100"),
            ("成本价", numStr(ad.manageCost(code: s.code)), "如 12.50"),
            ("止盈价", numStr(ad.manageAlertPrice(code: s.code)), "上穿提醒"),
            ("止损价", numStr(ad.manageAlertPriceLow(code: s.code)), "下穿提醒"),
            ("备注", ad.manageNote(code: s.code), "可选交易计划"),
        ]
        var fields: [NSTextField] = []
        for (idx, spec) in specs.enumerated() {
            let y = CGFloat(specs.count - 1 - idx) * 31 + 4
            let lbl = NSTextField(labelWithString: spec.label)
            lbl.frame = NSRect(x: 0, y: y + 4, width: 62, height: 18)
            lbl.alignment = .right
            lbl.font = .systemFont(ofSize: 12)
            lbl.textColor = .secondaryLabelColor
            container.addSubview(lbl)

            let tf = NSTextField(frame: NSRect(x: 70, y: y, width: 214, height: 24))
            tf.stringValue = spec.value
            tf.placeholderString = spec.placeholder
            tf.font = idx < 4 ? .monospacedDigitSystemFont(ofSize: 12, weight: .regular) : .systemFont(ofSize: 12)
            container.addSubview(tf)
            fields.append(tf)
        }
        for i in 0..<(fields.count - 1) {
            fields[i].nextKeyView = fields[i + 1]
        }
        alert.accessoryView = container
        alert.window.initialFirstResponder = fields[0]
        guard ad.presentModalAlert(alert) == .alertFirstButtonReturn else { return }

        if let h = Self.parseEditableNumber(fields[0].stringValue) { ad.manageSetHolding(code: s.code, shares: h) }
        if let c = Self.parseEditableNumber(fields[1].stringValue) { ad.manageSetCost(code: s.code, cost: c) }
        if let up = Self.parseEditableNumber(fields[2].stringValue) { ad.manageSetAlertPrice(code: s.code, price: up) }
        if let low = Self.parseEditableNumber(fields[3].stringValue) { ad.manageSetAlertPriceLow(code: s.code, price: low) }
        ad.manageSetNote(code: s.code, note: fields[4].stringValue)
        tableView.reloadData()
        statusLabelShow("✓ 已保存「\(s.alias)」的持仓与提醒", color: .systemGreen)
    }

    /// 容错解析表格/弹窗里的数值输入：空串或破折号视为 0（清除），允许逗号与货币符号
    private static func parseEditableNumber(_ raw: String) -> Double? {
        let cleaned = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: ",", with: "")
            .replacingOccurrences(of: "，", with: "")
            .replacingOccurrences(of: "¥", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "—", with: "")
            .replacingOccurrences(of: "–", with: "")
        if cleaned.isEmpty || cleaned == "-" { return 0 }
        guard let v = Double(cleaned), v >= 0 else { return nil }
        return v
    }
    @objc private func ctxTogglePin(_ sender: NSMenuItem) {
        guard let s = sender.representedObject as? Stock else { return }
        appDelegate?.togglePin(s)
    }
    @objc private func ctxCopyCode(_ sender: NSMenuItem) {
        guard let code = sender.representedObject as? String else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(code, forType: .string)
        statusLabelShow("已复制代码 \(code)", color: .secondaryLabelColor)
    }
    @objc private func ctxMoveToGroup(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? (Stock, String) else { return }
        appDelegate?.manageMoveStock(payload.0, toGroup: payload.1)
        reloadFromConfig()
        statusLabelShow("已将「\(payload.0.alias)」移动到「\(payload.1)」", color: .systemGreen)
    }
    @objc private func ctxCopyToGroup(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? (Stock, String) else { return }
        let ok = appDelegate?.manageCopyStock(payload.0, toGroup: payload.1) ?? false
        statusLabelShow(ok ? "已将「\(payload.0.alias)」复制到「\(payload.1)」" : "「\(payload.1)」中已存在该标的",
                        color: ok ? .systemGreen : .systemOrange)
    }
    private func statusLabelShow(_ text: String, color: NSColor) {
        statusLabel.stringValue = text
        // 黑白模式：AppKit 状态栏文字不经过 SwiftUI saturation，需手动映射为灰阶
        if AppAppearanceState.shared.monoMode {
            statusLabel.textColor = color == .systemGreen ? .labelColor : .secondaryLabelColor
        } else {
            statusLabel.textColor = color
        }
    }

    // MARK: 右侧自选与分组

    /// 关窗时会移除监听，所以每次打开都要重新装（不然第二次打开后 ⌫ 删除就失效了）
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] ev in
            guard let self, ev.window === self.window else { return ev }
            if ev.keyCode == 53 {                  // ESC 关窗
                if self.window?.firstResponder is NSTextView { return ev }   // 正在编辑时 ESC 先取消编辑
                self.closeManage()
                return nil
            }
            // ⌘F/⌘E：左搜索区与右自选列表之间跳转（工具栏提示承诺的快捷键）
            let cmdOnly = ev.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command
            if cmdOnly, ev.keyCode == 3 {          // F
                self.window?.makeFirstResponder(self.searchField)
                return nil
            }
            if cmdOnly, ev.keyCode == 14 {         // E
                self.window?.makeFirstResponder(self.tableView)
                return nil
            }
            guard ev.keyCode == 51 /* 退格 */ else { return ev }
            if self.window?.firstResponder is NSTextView { return ev }   // 正在编辑名称
            if self.window?.firstResponder === self.searchTableView { return ev } // 搜索结果不使用 ⌫ 删除自选
            guard self.tableView.selectedRow >= 0 else { return ev }
            self.removeSelected()
            return nil
        }
    }

    func reloadFromConfig() {
        guard let ad = appDelegate else { return }
        stocks = ad.manageStocks()
        bar = ad.manageBarSet()
        reloadGroupPopUp()
        tableView.reloadData()
        searchTableView.reloadData()
    }

    private func reloadGroupPopUp() {
        guard let ad = appDelegate, groupPopUp != nil else { return }
        let names = ad.manageGroupNames()
        groupPopUp.removeAllItems()
        groupPopUp.addItems(withTitles: names)
        let active = ad.manageActiveGroupName()
        if names.contains(active) { groupPopUp.selectItem(withTitle: active) }
        groupPopUp.toolTip = "当前分组：\(active)（每组有各自的自选与状态栏勾选）"
    }

    @objc private func groupChanged() {
        guard let name = groupPopUp.titleOfSelectedItem else { return }
        appDelegate?.manageSelectGroup(name)
        reloadFromConfig()
    }

    @objc private func newGroupClicked() {
        appDelegate?.manageNewGroup()
        reloadFromConfig()
    }

    @objc private func renameGroupClicked() {
        appDelegate?.manageRenameGroup()
        reloadFromConfig()
    }

    @objc private func deleteGroupClicked() {
        appDelegate?.manageDeleteGroup()
        reloadFromConfig()
    }

    // MARK: 拖拽排序（组内顺序即菜单与状态栏顺序）

    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard tableView === self.tableView, stocks.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(String(row), forType: Self.dragType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo,
                   proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard tableView === self.tableView else { return [] }
        if dropOperation == .on {
            tableView.setDropRow(row, dropOperation: .above)
        }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo,
                   row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard tableView === self.tableView,
              let raw = info.draggingPasteboard.pasteboardItems?.first?.string(forType: Self.dragType),
              let from = Int(raw), stocks.indices.contains(from) else { return false }
        var to = row
        if from < to { to -= 1 }
        guard from != to else { return false }
        let moved = stocks.remove(at: from)
        stocks.insert(moved, at: min(max(to, 0), stocks.count))
        commit()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: min(max(to, 0), stocks.count - 1)),
                                   byExtendingSelection: false)
        return true
    }

    /// 行情刷新后更新列表里的实时涨跌显示。
    /// 正在编辑单元格时不能 reloadData：cell view 是每次新建的，换出层级会强制结束编辑，
    /// 让 editEnded 把「输了一半的数字」提交进配置（曾经可能把持仓改成 10 股甚至删掉）
    func refreshQuotes() {
        guard window?.isVisible == true else { return }
        guard !(window?.firstResponder is NSTextView) else { return }
        tableView.reloadData()
        searchTableView.reloadData()
    }

    private func commit() {
        appDelegate?.manageApply(stocks: stocks, bar: bar)
    }

    private func removeSelected() {
        let row = tableView.selectedRow
        guard row >= 0 else { return }
        stocks.remove(at: row)
        commit()
        tableView.reloadData()
        searchTableView.reloadData()   // 同步更新左侧「✓ 已添加」状态
        if !stocks.isEmpty {
            let next = min(row, stocks.count - 1)
            tableView.selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        }
    }

    @objc private func removeClicked() { removeSelected() }

    @objc private func moveSelUp() { moveSelected(-1) }
    @objc private func moveSelDown() { moveSelected(1) }

    private func moveSelected(_ delta: CGFloat) {
        let row = tableView.selectedRow
        guard row >= 0 else { return }
        let target = row + Int(delta)
        guard stocks.indices.contains(target) else { return }
        stocks.swapAt(row, target)
        commit()
        tableView.reloadData()
        tableView.selectRowIndexes(IndexSet(integer: target), byExtendingSelection: false)
    }

    @objc private func toggleBar(_ sender: NSButton) {
        let row = tableView.row(for: sender)
        guard stocks.indices.contains(row) else { return }
        if sender.state == .on {
            bar.insert(stocks[row].code)
        } else {
            bar.remove(stocks[row].code)
        }
        commit()
    }

    /// 右侧可编辑列结束编辑后的提交。左侧搜索框的 notification 在 row(for:) 找不到行，会自然忽略。
    @objc private func editEnded(_ note: Notification) {
        guard window?.isVisible == true else { return }
        guard let ctl = note.object as? NSControl else { return }
        let row = tableView.row(for: ctl)
        guard row >= 0, stocks.indices.contains(row) else { return }
        let colIdx = tableView.column(for: ctl)
        guard colIdx >= 0 else { return }
        let colId = tableView.tableColumns[colIdx].identifier.rawValue
        let s = stocks[row]
        let raw = ctl.stringValue.trimmingCharacters(in: .whitespaces)

        switch colId {
        case "alias":
            let newName = raw
            guard !newName.isEmpty, newName != s.alias else {
                refreshSingleCell(row: row, col: colIdx)
                return
            }
            stocks[row].alias = newName
            commit()
        case "holding":
            guard let v = Self.parseEditableNumber(raw) else {
                statusLabelShow("持仓请输入有效非负数字", color: .systemOrange)
                refreshSingleCell(row: row, col: colIdx)
                return
            }
            appDelegate?.manageSetHolding(code: s.code, shares: v)
        case "cost":
            guard let v = Self.parseEditableNumber(raw) else {
                statusLabelShow("成本价请输入有效非负数字", color: .systemOrange)
                refreshSingleCell(row: row, col: colIdx)
                return
            }
            appDelegate?.manageSetCost(code: s.code, cost: v)
        case "alertPrice":
            guard let v = Self.parseEditableNumber(raw) else {
                statusLabelShow("止盈价请输入有效非负数字", color: .systemOrange)
                refreshSingleCell(row: row, col: colIdx)
                return
            }
            appDelegate?.manageSetAlertPrice(code: s.code, price: v)
        case "alertPriceLow":
            guard let v = Self.parseEditableNumber(raw) else {
                statusLabelShow("止损价请输入有效非负数字", color: .systemOrange)
                refreshSingleCell(row: row, col: colIdx)
                return
            }
            appDelegate?.manageSetAlertPriceLow(code: s.code, price: v)
        default:
            return
        }
        // 仅刷新当前单元格（异步推迟，避免用户点击下一格或按 Tab 时把新的焦点中断）
        refreshSingleCell(row: row, col: colIdx)
        statusLabelShow("✓ 已保存「\(s.alias)」", color: .systemGreen)
    }

    private func refreshSingleCell(row: Int, col: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window?.isVisible == true,
                  self.stocks.indices.contains(row),
                  self.tableView.tableColumns.indices.contains(col) else { return }
            if self.tableView.editedRow == row && self.tableView.editedColumn == col { return }
            self.tableView.reloadData(forRowIndexes: IndexSet(integer: row),
                                      columnIndexes: IndexSet(integer: col))
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        debounce?.invalidate()
        debounce = nil
    }

    // MARK: NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int {
        tableView === searchTableView ? results.count : stocks.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        if tableView === searchTableView {
            guard results.indices.contains(row) else { return nil }
            let r = results[row]
            let exists = appDelegate?.manageStocks().contains { $0.code == r.code } == true
            switch tableColumn?.identifier.rawValue {
            case "code":
                return ListStyle.cell(r.code, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                      color: .secondaryLabelColor)
            case "kind":
                return ListStyle.cell(r.kind, align: .center, font: ListStyle.noteFont,
                                      color: AppAppearanceState.shared.monoMode ? .secondaryLabelColor : .controlAccentColor)
            case "state":
                if exists {
                    return ListStyle.cell("✓ 已添加", align: .right, font: ListStyle.noteFont,
                                          color: .secondaryLabelColor)
                }
                if catalogMode, let quote = catalogQuotes[r.code], let ad = appDelegate {
                    return ListStyle.cell(ad.pctTextPublic(quote), align: .right,
                                          font: ListStyle.noteFont, color: ad.pctColorPublic(quote))
                }
                return ListStyle.cell("", font: ListStyle.noteFont, color: .secondaryLabelColor)
            default:
                return ListStyle.cell(r.name, font: exists ? .systemFont(ofSize: 13) : ListStyle.nameFont,
                                      color: exists ? .secondaryLabelColor : .labelColor)
            }
        }

        guard stocks.indices.contains(row) else { return nil }
        let s = stocks[row]
        switch tableColumn?.identifier.rawValue {
        case "bar":
            let cell = NSTableCellView()
            let btn = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleBar(_:)))
            btn.state = bar.contains(s.code) ? .on : .off
            btn.font = ListStyle.noteFont
            btn.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(btn)
            NSLayoutConstraint.activate([
                btn.centerXAnchor.constraint(equalTo: cell.centerXAnchor),
                btn.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        case "alias":
            let cell = ListStyle.cell(s.alias, align: .left, font: ListStyle.nameFont, editable: true)
            let note = appDelegate?.manageNote(code: s.code) ?? ""
            cell.toolTip = note.isEmpty ? "双击改名" : "备注：\(note)"
            return cell
        case "holding", "cost", "alertPrice", "alertPriceLow":
            let colId = tableColumn?.identifier.rawValue ?? ""
            let v: Double
            switch colId {
            case "holding": v = appDelegate?.manageHolding(code: s.code) ?? 0
            case "cost": v = appDelegate?.manageCost(code: s.code) ?? 0
            case "alertPrice": v = appDelegate?.manageAlertPrice(code: s.code) ?? 0
            default: v = appDelegate?.manageAlertPriceLow(code: s.code) ?? 0
            }
            let display = v > 0 ? (v == v.rounded() ? String(format: "%.0f", v) : String(format: "%.2f", v)) : ""
            let cell = ListStyle.cell(display,
                                      align: .right, font: ListStyle.numberFont,
                                      color: .labelColor, editable: true)
            if let tf = cell.textField {
                tf.placeholderString = "—"
                tf.toolTip = "双击直接输入数字（留空或填 0 可清除）"
            }
            return cell
        case "price", "change", "pct":
            var value = "—"
            var color: NSColor = .secondaryLabelColor
            if let ad = appDelegate, let quote = ad.currentQuote(s.code) {
                switch tableColumn?.identifier.rawValue {
                case "price": value = ad.fmtPublic(quote.price, code: s.code)
                case "change": value = ad.chgTextPublic(quote)
                default: value = ad.pctTextPublic(quote)
                }
                color = tableColumn?.identifier.rawValue == "price" ? .labelColor : ad.pctColorPublic(quote)
            }
            return ListStyle.cell(value, align: .right, font: ListStyle.numberFont, color: color)
        default:
            return ListStyle.cell(s.code, font: ListStyle.numberFont, color: .secondaryLabelColor)
        }
    }

    func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool {
        tableView === self.tableView &&
        ["alias", "holding", "cost", "alertPrice", "alertPriceLow"].contains(tableColumn?.identifier.rawValue ?? "")
    }
}
