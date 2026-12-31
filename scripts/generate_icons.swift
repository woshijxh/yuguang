import AppKit
import CoreGraphics
import Foundation

let fm = FileManager.default
let root = URL(fileURLWithPath: fm.currentDirectoryPath)
let assetsDir = root.appendingPathComponent("Assets")
let iconsetDir = assetsDir.appendingPathComponent("AppIcon.iconset")
try? fm.createDirectory(at: iconsetDir, withIntermediateDirectories: true)

// MARK: - Helpers

func makeBitmap(width: Int, height: Int) -> (NSBitmapImageRep, CGContext) {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: width,
        pixelsHigh: height,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!.cgContext
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    ctx.interpolationQuality = .high
    return (rep, ctx)
}

func savePNG(_ rep: NSBitmapImageRep, to url: URL) {
    let data = rep.representation(using: .png, properties: [:])!
    try! data.write(to: url, options: .atomic)
}

func color(_ hex: UInt32, alpha: CGFloat = 1.0) -> CGColor {
    let r = CGFloat((hex >> 16) & 0xFF) / 255.0
    let g = CGFloat((hex >> 8) & 0xFF) / 255.0
    let b = CGFloat(hex & 0xFF) / 255.0
    return CGColor(srgbRed: r, green: g, blue: b, alpha: alpha)
}

func drawLinearGradient(_ ctx: CGContext, colors: [CGColor], locations: [CGFloat], start: CGPoint, end: CGPoint) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let grad = CGGradient(colorsSpace: cs, colors: colors as CFArray, locations: locations)!
    ctx.drawLinearGradient(grad, start: start, end: end, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
}

func drawRadialGlow(_ ctx: CGContext, center: CGPoint, radius: CGFloat, hex: UInt32, alpha: CGFloat) {
    let cs = CGColorSpace(name: CGColorSpace.sRGB)!
    let grad = CGGradient(
        colorsSpace: cs,
        colors: [color(hex, alpha: alpha), color(hex, alpha: 0.0)] as CFArray,
        locations: [0.0, 1.0]
    )!
    ctx.drawRadialGradient(grad, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
}

func continuousRoundedRect(_ rect: CGRect, radius: CGFloat) -> CGPath {
    // Use NSBezierPath roundedRect approximating macOS continuous squircle cleanly
    let path = CGMutablePath()
    let x = rect.minX, y = rect.minY, w = rect.width, h = rect.height
    let r = min(radius, min(w, h) * 0.5)
    // Superellipse-inspired corner control factor (~1.15 feels smoother like Apple squircle)
    let k: CGFloat = r * 1.12
    let c: CGFloat = r * 0.36

    path.move(to: CGPoint(x: x + k, y: y))
    path.addLine(to: CGPoint(x: x + w - k, y: y))
    path.addCurve(to: CGPoint(x: x + w, y: y + k),
                  control1: CGPoint(x: x + w - c, y: y),
                  control2: CGPoint(x: x + w, y: y + c))
    path.addLine(to: CGPoint(x: x + w, y: y + h - k))
    path.addCurve(to: CGPoint(x: x + w - k, y: y + h),
                  control1: CGPoint(x: x + w, y: y + h - c),
                  control2: CGPoint(x: x + w - c, y: y + h))
    path.addLine(to: CGPoint(x: x + k, y: y + h))
    path.addCurve(to: CGPoint(x: x, y: y + h - k),
                  control1: CGPoint(x: x + c, y: y + h),
                  control2: CGPoint(x: x, y: y + h - c))
    path.addLine(to: CGPoint(x: x, y: y + k))
    path.addCurve(to: CGPoint(x: x + k, y: y),
                  control1: CGPoint(x: x, y: y + c),
                  control2: CGPoint(x: x + c, y: y))
    path.closeSubpath()
    return path
}

func capsulePath(_ rect: CGRect, radius: CGFloat? = nil) -> CGPath {
    let r = radius ?? min(rect.width, rect.height) * 0.5
    return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
}

// MARK: - App Icon Drawing (1024x1024 macOS logical coordinates, y-up)

func drawAppIcon(size: Int) -> NSBitmapImageRep {
    let s = CGFloat(size)
    let scale = s / 1024.0
    let (rep, ctx) = makeBitmap(width: size, height: size)
    ctx.clear(CGRect(x: 0, y: 0, width: s, height: s))
    ctx.scaleBy(x: scale, y: scale)

    // macOS standard safe icon rect: 824x824 centered in 1024x1024
    let iconRect = CGRect(x: 100, y: 100, width: 824, height: 824)
    let squircle = continuousRoundedRect(iconRect, radius: 185)

    // Soft outer drop shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 28 * scale, color: color(0x000000, alpha: 0.30))
    ctx.addPath(squircle)
    ctx.setFillColor(color(0x0F141F, alpha: 1.0))
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle for all interior artwork
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Base obsidian-indigo glass gradient
    drawLinearGradient(
        ctx,
        colors: [color(0x1E2638), color(0x111723), color(0x0A0E16)],
        locations: [0.0, 0.52, 1.0],
        start: CGPoint(x: 240, y: 924),
        end: CGPoint(x: 780, y: 100)
    )

    // Subtle ambient glows behind hero accents
    drawRadialGlow(ctx, center: CGPoint(x: 690, y: 660), radius: 390, hex: 0xF43F5E, alpha: 0.24)
    drawRadialGlow(ctx, center: CGPoint(x: 320, y: 310), radius: 350, hex: 0x10B981, alpha: 0.16)
    drawRadialGlow(ctx, center: CGPoint(x: 512, y: 860), radius: 420, hex: 0x93C5FD, alpha: 0.10)

    // Very subtle diagonal top glass sheen
    ctx.saveGState()
    let sheen = CGMutablePath()
    sheen.move(to: CGPoint(x: 100, y: 924))
    sheen.addLine(to: CGPoint(x: 924, y: 924))
    sheen.addLine(to: CGPoint(x: 924, y: 640))
    sheen.addQuadCurve(to: CGPoint(x: 100, y: 500), control: CGPoint(x: 490, y: 590))
    sheen.closeSubpath()
    ctx.addPath(sheen)
    ctx.clip()
    drawLinearGradient(
        ctx,
        colors: [color(0xFFFFFF, alpha: 0.085), color(0xFFFFFF, alpha: 0.0)],
        locations: [0.0, 1.0],
        start: CGPoint(x: 512, y: 924),
        end: CGPoint(x: 512, y: 520)
    )
    ctx.restoreGState()

    // Subtle horizontal grid horizon lines (ultra light, architectural)
    ctx.saveGState()
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.055))
    ctx.setLineWidth(2.0)
    for y in [345.0, 512.0, 679.0] {
        ctx.move(to: CGPoint(x: 228, y: CGFloat(y)))
        ctx.addLine(to: CGPoint(x: 796, y: CGFloat(y)))
    }
    ctx.strokePath()
    ctx.restoreGState()

    // Three minimalist rounded candlestick bars rising left -> right
    struct Candle {
        let cx: CGFloat
        let bottom: CGFloat
        let top: CGFloat
        let wickBottom: CGFloat
        let wickTop: CGFloat
        let width: CGFloat
        let topHex: UInt32
        let bottomHex: UInt32
        let wickHex: UInt32
        let glowHex: UInt32?
    }

    let candles: [Candle] = [
        // Left: calm emerald-teal candle (dip/base)
        Candle(cx: 332, bottom: 296, top: 444, wickBottom: 244, wickTop: 508, width: 88,
               topHex: 0x34D399, bottomHex: 0x059669, wickHex: 0x6EE7B7, glowHex: nil),
        // Middle: frosted silver-blue candle (balance/bridge)
        Candle(cx: 512, bottom: 382, top: 586, wickBottom: 320, wickTop: 646, width: 88,
               topHex: 0xF8FAFC, bottomHex: 0x94A3B8, wickHex: 0xE2E8F0, glowHex: nil),
        // Right: tall coral-vermilion hero candle (A-share up / red)
        Candle(cx: 692, bottom: 468, top: 736, wickBottom: 406, wickTop: 796, width: 88,
               topHex: 0xFF7B7B, bottomHex: 0xE11D48, wickHex: 0xFDA4AF, glowHex: 0xF43F5E),
    ]

    for c in candles {
        // Optional soft candle halo
        if let g = c.glowHex {
            drawRadialGlow(ctx, center: CGPoint(x: c.cx, y: (c.bottom + c.top) * 0.55), radius: 190, hex: g, alpha: 0.28)
        }

        // Wick
        ctx.saveGState()
        let wickRect = CGRect(x: c.cx - 8, y: c.wickBottom, width: 16, height: c.wickTop - c.wickBottom)
        ctx.addPath(capsulePath(wickRect))
        ctx.setFillColor(color(c.wickHex, alpha: 0.42))
        ctx.fillPath()
        ctx.restoreGState()

        // Body shadow
        let bodyRect = CGRect(x: c.cx - c.width * 0.5, y: c.bottom, width: c.width, height: c.top - c.bottom)
        let bodyPath = capsulePath(bodyRect, radius: 28)
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 26 * scale, color: color(0x000000, alpha: 0.42))
        ctx.addPath(bodyPath)
        ctx.setFillColor(color(c.bottomHex))
        ctx.fillPath()
        ctx.restoreGState()

        // Body gradient fill
        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()
        drawLinearGradient(
            ctx,
            colors: [color(c.topHex), color(c.bottomHex)],
            locations: [0.0, 1.0],
            start: CGPoint(x: c.cx, y: c.top),
            end: CGPoint(x: c.cx, y: c.bottom)
        )
        // Subtle inner top specular edge
        ctx.addPath(bodyPath)
        ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.34))
        ctx.setLineWidth(4.0)
        ctx.strokePath()
        ctx.restoreGState()
    }

    // Sweeping luminous "glimpse" horizon/trend arc across the bars
    let arcPath = CGMutablePath()
    arcPath.move(to: CGPoint(x: 212, y: 286))
    arcPath.addCurve(
        to: CGPoint(x: 792, y: 742),
        control1: CGPoint(x: 382, y: 282),
        control2: CGPoint(x: 548, y: 690)
    )

    // Soft glow under the glimpse arc
    ctx.saveGState()
    ctx.setShadow(offset: .zero, blur: 20 * scale, color: color(0xFFFFFF, alpha: 0.55))
    ctx.addPath(arcPath)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.88))
    ctx.setLineWidth(14)
    ctx.setLineCap(.round)
    ctx.strokePath()
    ctx.restoreGState()

    // Glowing apex bead at the crest (the "glimpse" glint)
    let crest = CGPoint(x: 792, y: 742)
    drawRadialGlow(ctx, center: crest, radius: 74, hex: 0xFFFFFF, alpha: 0.50)
    ctx.saveGState()
    ctx.addEllipse(in: CGRect(x: crest.x - 21, y: crest.y - 21, width: 42, height: 42))
    ctx.setFillColor(color(0xFFFFFF, alpha: 0.98))
    ctx.fillPath()
    ctx.restoreGState()

    // Crisp dark rim + delicate white top bevel inside the squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.setStrokeColor(color(0xFFFFFF, alpha: 0.22))
    ctx.setLineWidth(4.5)
    ctx.strokePath()
    ctx.restoreGState()

    ctx.restoreGState() // End squircle clip

    return rep
}

// MARK: - Menu Bar Icon Preview Drawing (identical geometry to SharedUI.swift BarIcon)

func drawBarIcon(_ name: String, size: CGFloat, color ink: NSColor) {
    let sx = size / 16.0
    let sy = size / 16.0
    let xf = NSAffineTransform()
    xf.scaleX(by: sx, yBy: sy)

    NSGraphicsContext.saveGraphicsState()
    xf.concat()
    ink.setStroke()
    ink.setFill()

    switch name {
    case "glimpse":
        // 余光品牌图标：极简弧形眼眸轮廓 + 上扬微光圆点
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

        // 内部三点式上升余光脉冲
        NSBezierPath(roundedRect: NSRect(x: 5.3, y: 8.1, width: 1.5, height: 2.5), xRadius: 0.75, yRadius: 0.75).fill()
        NSBezierPath(roundedRect: NSRect(x: 7.4, y: 6.7, width: 1.5, height: 3.9), xRadius: 0.75, yRadius: 0.75).fill()
        NSBezierPath(roundedRect: NSRect(x: 9.5, y: 5.2, width: 1.5, height: 5.4), xRadius: 0.75, yRadius: 0.75).fill()

    case "chart":
        // 三根圆角 K 线蜡烛（精致比例 + 圆端影线）
        let candles: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
            // x, bodyY, bodyH, wickTop, wickBottom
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
        // 从鱼嘴出发顺时针绕背、尾柄、分叉尾鳍、腹部回鱼嘴
        fish.move(to: NSPoint(x: 1.4, y: 8.0))
        // 上背部优雅弧线到尾柄
        fish.curve(to: NSPoint(x: 10.6, y: 7.2),
                   controlPoint1: NSPoint(x: 3.2, y: 3.8),
                   controlPoint2: NSPoint(x: 8.0, y: 3.9))
        // 尾鳍上叶
        fish.curve(to: NSPoint(x: 14.3, y: 4.5),
                   controlPoint1: NSPoint(x: 11.9, y: 6.4),
                   controlPoint2: NSPoint(x: 13.4, y: 4.7))
        // 尾鳍叉口
        fish.curve(to: NSPoint(x: 12.7, y: 8.0),
                   controlPoint1: NSPoint(x: 14.6, y: 5.5),
                   controlPoint2: NSPoint(x: 13.4, y: 7.1))
        // 尾鳍下叶
        fish.curve(to: NSPoint(x: 14.3, y: 11.5),
                   controlPoint1: NSPoint(x: 13.4, y: 8.9),
                   controlPoint2: NSPoint(x: 14.6, y: 10.5))
        // 回到尾柄下缘
        fish.curve(to: NSPoint(x: 10.6, y: 8.8),
                   controlPoint1: NSPoint(x: 13.4, y: 11.3),
                   controlPoint2: NSPoint(x: 11.9, y: 9.6))
        // 腹部弧线回鱼嘴
        fish.curve(to: NSPoint(x: 1.4, y: 8.0),
                   controlPoint1: NSPoint(x: 8.0, y: 12.1),
                   controlPoint2: NSPoint(x: 3.2, y: 12.2))
        fish.close()
        // 镂空眼睛：用 evenOdd 而不是涂白！
        fish.appendOval(in: NSRect(x: 3.6, y: 6.4, width: 1.7, height: 1.7))
        fish.windingRule = .evenOdd
        fish.fill()

    case "wave":
        // 微澜（极简双波浪，极致低调摸鱼）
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
        NSBezierPath(ovalIn: NSRect(x: 5.0, y: 5.0, width: 6.0, height: 6.0)).fill()

    default:
        break
    }

    NSGraphicsContext.restoreGraphicsState()
}

// MARK: - Build Iconset & Preview Sheets

let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png"),
]

let master1024 = drawAppIcon(size: 1024)
var cacheBySize: [Int: NSBitmapImageRep] = [1024: master1024]
for (px, filename) in sizes {
    let rep: NSBitmapImageRep
    if let existing = cacheBySize[px] {
        rep = existing
    } else {
        rep = drawAppIcon(size: px)
        cacheBySize[px] = rep
    }
    savePNG(rep, to: iconsetDir.appendingPathComponent(filename))
}

// AppIcon Preview Sheet (1200x760)
let sheetW = 1200, sheetH = 640
let previewImg = NSImage(size: NSSize(width: sheetW, height: sheetH), flipped: false) { _ in
    NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: sheetW, height: sheetH).fill()

    // Left hero icon (512x512)
    let heroImg = NSImage(size: NSSize(width: 512, height: 512))
    heroImg.addRepresentation(cacheBySize[512]!)
    heroImg.draw(in: NSRect(x: 48, y: 64, width: 512, height: 512))

    // Title
    let titleAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 40, weight: .bold),
        .foregroundColor: NSColor(srgbRed: 0.10, green: 0.13, blue: 0.18, alpha: 1),
    ]
    ("余光 · Glimpse" as NSString).draw(at: NSPoint(x: 612, y: 492), withAttributes: titleAttrs)
    let subAttrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 18, weight: .regular),
        .foregroundColor: NSColor(srgbRed: 0.40, green: 0.45, blue: 0.54, alpha: 1),
    ]
    ("macOS 菜单栏看盘 · App Icon 多尺寸预览" as NSString).draw(at: NSPoint(x: 612, y: 452), withAttributes: subAttrs)

    // Light & dark strips with 128, 64, 32, 16
    let stripSpecs: [(String, CGFloat, NSColor, NSColor)] = [
        ("浅色背景", 248, .white, NSColor(white: 0.35, alpha: 1)),
        ("深色背景", 68, NSColor(srgbRed: 0.09, green: 0.11, blue: 0.15, alpha: 1), NSColor(white: 0.72, alpha: 1)),
    ]
    for (label, y, bg, fg) in stripSpecs {
        let r = NSRect(x: 612, y: y, width: 536, height: 154)
        bg.setFill()
        NSBezierPath(roundedRect: r, xRadius: 20, yRadius: 20).fill()
        NSColor.black.withAlphaComponent(0.08).setStroke()
        NSBezierPath(roundedRect: r, xRadius: 20, yRadius: 20).stroke()

        (label as NSString).draw(at: NSPoint(x: 632, y: y + 122), withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: fg,
        ])
        var x: CGFloat = 656
        for sz in [128, 64, 32, 16] {
            let im = NSImage(size: NSSize(width: sz, height: sz))
            im.addRepresentation(cacheBySize[sz]!)
            let drawSz = min(CGFloat(sz), 88)
            let drawY = y + 30 + (88 - drawSz) * 0.5
            im.draw(in: NSRect(x: x, y: drawY, width: drawSz, height: drawSz))
            ("\(sz)px" as NSString).draw(at: NSPoint(x: x + drawSz * 0.5 - 15, y: y + 10), withAttributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                .foregroundColor: fg,
            ])
            x += drawSz + 52
        }
    }
    return true
}
let previewRep = NSBitmapImageRep(data: previewImg.tiffRepresentation!)!
savePNG(previewRep, to: assetsDir.appendingPathComponent("appicon-preview.png"))

// Menu Bar Icons Preview Sheet (1200x480, flipped coordinates matching BarIcon)
let mbW = 1200, mbH = 440
let iconList: [(String, String)] = [
    ("glimpse", "余光 glimpse"),
    ("chart", "K 线 chart"),
    ("trend", "趋势 trend"),
    ("fish", "摸鱼 fish"),
    ("wave", "微澜 wave"),
    ("dot", "圆点 dot"),
]
let mbImg = NSImage(size: NSSize(width: mbW, height: mbH), flipped: true) { _ in
    NSColor(srgbRed: 0.94, green: 0.95, blue: 0.97, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: mbW, height: mbH).fill()

    ("菜单栏矢量模板图标预览（纯矢量 Alpha 镂空，无 Emoji）" as NSString).draw(
        at: NSPoint(x: 36, y: 24),
        withAttributes: [
            .font: NSFont.systemFont(ofSize: 22, weight: .semibold),
            .foregroundColor: NSColor(srgbRed: 0.12, green: 0.15, blue: 0.20, alpha: 1),
        ]
    )

    let rows: [(String, CGFloat, NSColor, NSColor)] = [
        ("浅色菜单栏", 76, .white, NSColor.black.withAlphaComponent(0.84)),
        ("深色菜单栏", 252, NSColor(srgbRed: 0.10, green: 0.12, blue: 0.16, alpha: 1), NSColor.white.withAlphaComponent(0.92)),
    ]

    for (title, y, bg, ink) in rows {
        let strip = NSRect(x: 36, y: y, width: CGFloat(mbW - 72), height: 152)
        bg.setFill()
        NSBezierPath(roundedRect: strip, xRadius: 18, yRadius: 18).fill()
        NSColor.black.withAlphaComponent(0.08).setStroke()
        NSBezierPath(roundedRect: strip, xRadius: 18, yRadius: 18).stroke()

        (title as NSString).draw(at: NSPoint(x: 56, y: y + 14), withAttributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium),
            .foregroundColor: ink.withAlphaComponent(0.65),
        ])

        let colW = CGFloat(mbW - 112) / CGFloat(iconList.count)
        for (i, item) in iconList.enumerated() {
            let cx = 56 + colW * CGFloat(i) + colW * 0.5
            // 64pt enlarged view
            NSGraphicsContext.saveGraphicsState()
            let t1 = NSAffineTransform()
            t1.translateX(by: cx - 32, yBy: y + 36)
            t1.concat()
            drawBarIcon(item.0, size: 64, color: ink)
            NSGraphicsContext.restoreGraphicsState()

            // Actual 16pt menu bar pill preview
            let pill = NSRect(x: cx - 22, y: y + 106, width: 44, height: 22)
            ink.withAlphaComponent(0.08).setFill()
            NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
            NSGraphicsContext.saveGraphicsState()
            let t2 = NSAffineTransform()
            t2.translateX(by: cx - 8, yBy: y + 109)
            t2.concat()
            drawBarIcon(item.0, size: 16, color: ink)
            NSGraphicsContext.restoreGraphicsState()

            let lbl = item.1 as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: ink.withAlphaComponent(0.75),
            ]
            let sz = lbl.size(withAttributes: attrs)
            lbl.draw(at: NSPoint(x: cx - sz.width * 0.5, y: y + 131), withAttributes: attrs)
        }
    }
    return true
}
let mbRep = NSBitmapImageRep(data: mbImg.tiffRepresentation!)!
savePNG(mbRep, to: assetsDir.appendingPathComponent("menubar-icons-preview.png"))

print("Generated AppIcon.iconset and previews in \(assetsDir.path)")
