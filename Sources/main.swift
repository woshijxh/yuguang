// 余光 (Glimpse) —— macOS 菜单栏轻看盘
// 数据源: 腾讯行情 qt.gtimg.cn（免费，无需 key）

import AppKit

// MARK: - 入口

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // 不出现在 Dock
app.run()
