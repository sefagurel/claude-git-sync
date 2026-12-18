import AppKit
import SwiftUI

struct SyncApp: App {
    static let windowID = "claude-git-sync"
    static let windowSize = NSSize(width: 927, height: 785)
    static var demo: String?
    static var demoPage = Page.sessions
    static var quietLaunch = false

    @StateObject private var model = SyncApp.demo.map(AppModel.sample) ?? AppModel()

    init() {
        Theme.stored.apply()
        if SyncApp.quietLaunch {
            DispatchQueue.main.async { NSApp.setActivationPolicy(.accessory) }
        }
    }

    var body: some Scene {
        Window("Claude Git Sync", id: SyncApp.windowID) {
            MainWindow(model: model, start: SyncApp.demoPage)
                // Closing the window leaves only the menu bar item; the Dock icon comes back with the window.
                .onAppear { NSApp.setActivationPolicy(.regular) }
                .onDisappear { NSApp.setActivationPolicy(.accessory) }
        }
        .defaultSize(width: SyncApp.windowSize.width, height: SyncApp.windowSize.height)
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .restorationBehavior(.disabled)
        .defaultLaunchBehavior(SyncApp.quietLaunch ? .suppressed : .presented)
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(nsImage: MenuIcon.image(model.menuState))
        }
        .menuBarExtraStyle(.window)
    }
}

enum MenuIcon {
    enum State {
        case idle
        case syncing
        case attention
    }

    private static let images: [State: NSImage] = [.idle: draw(.idle), .syncing: draw(.syncing), .attention: draw(.attention)]

    static func image(_ state: State) -> NSImage {
        images[state] ?? NSImage()
    }

    private static func symbol(_ name: String, _ size: CGFloat, _ weight: NSFont.Weight) -> NSImage? {
        NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: size, weight: weight))
    }

    private static func inner(_ state: State) -> NSImage? {
        switch state {
        case .idle: return nil
        case .syncing: return symbol("arrow.up.arrow.down", 7, .bold)
        case .attention: return symbol("exclamationmark", 8, .heavy)
        }
    }

    private static func draw(_ state: State) -> NSImage {
        guard let shell = symbol(state == .syncing ? "bubble.left.fill" : "bubble.left", 15, .medium) else { return NSImage() }
        let size = NSSize(width: shell.size.width.rounded(.up), height: shell.size.height.rounded(.up))
        let frame = NSRect(x: (size.width - shell.size.width) / 2, y: (size.height - shell.size.height) / 2,
                           width: shell.size.width, height: shell.size.height)
        let image = NSImage(size: size)
        for scale in [1, 2] {
            guard let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale, pixelsHigh: Int(size.height) * scale,
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { continue }
            rep.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            shell.draw(in: frame)
            if let mark = inner(state) {
                let spot = NSRect(x: frame.midX - mark.size.width / 2 + 0.5, y: frame.midY - mark.size.height / 2 + 1.4,
                                  width: mark.size.width, height: mark.size.height)
                mark.draw(in: spot, from: .zero, operation: state == .syncing ? .destinationOut : .sourceOver, fraction: 1)
            }
            NSGraphicsContext.restoreGraphicsState()
            image.addRepresentation(rep)
        }
        image.isTemplate = true
        image.accessibilityDescription = "Claude Git Sync"
        return image
    }
}

enum IconMaker {
    private static let side: CGFloat = 1024

    static func write(to url: URL) throws {
        guard let canvas = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(side), pixelsHigh: Int(side), bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: canvas) else {
            throw Failure(say("The icon couldn't be drawn", "simge çizilemedi"))
        }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let flip = NSAffineTransform()
        flip.translateX(by: 0, yBy: side)
        flip.scaleX(by: 1, yBy: -1)
        flip.concat()
        draw()
        NSGraphicsContext.restoreGraphicsState()
        guard let data = canvas.representation(using: .png, properties: [:]) else {
            throw Failure(say("The icon couldn't be written", "simge yazılamadı"))
        }
        try data.write(to: url)
    }

    private static func tone(_ hex: UInt32, _ alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func shade(_ path: NSBezierPath, _ top: UInt32, _ bottom: UInt32, from: CGFloat, to: CGFloat) {
        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        NSGradient(starting: tone(top), ending: tone(bottom))?
            .draw(from: NSPoint(x: 0, y: from), to: NSPoint(x: 0, y: to), options: [.drawsBeforeStartingLocation, .drawsAfterEndingLocation])
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func arrow(_ start: CGFloat, _ finish: CGFloat) {
        let (centerX, centerY, radius, width): (CGFloat, CGFloat, CGFloat, CGFloat) = (512, 456, 134, 42)
        let point = { (angle: CGFloat) in NSPoint(x: centerX + radius * cos(angle * .pi / 180), y: centerY + radius * sin(angle * .pi / 180)) }
        let end = finish - width * 1.25 / radius * 180 / .pi
        let arc = NSBezierPath()
        arc.move(to: point(start))
        var angle = start
        while angle < end {
            angle = min(angle + 2, end)
            arc.line(to: point(angle))
        }
        arc.lineWidth = width
        arc.lineCapStyle = .round
        arc.lineJoinStyle = .round
        arc.stroke()
        let radians = end * .pi / 180
        let (along, across) = (NSPoint(x: -sin(radians), y: cos(radians)), NSPoint(x: cos(radians), y: sin(radians)))
        let base = point(end)
        let head = NSBezierPath()
        head.move(to: NSPoint(x: base.x + along.x * width * 1.9, y: base.y + along.y * width * 1.9))
        head.line(to: NSPoint(x: base.x + across.x * width * 1.25, y: base.y + across.y * width * 1.25))
        head.line(to: NSPoint(x: base.x - across.x * width * 1.25, y: base.y - across.y * width * 1.25))
        head.close()
        head.lineWidth = width * 0.28
        head.lineJoinStyle = .round
        head.fill()
        head.stroke()
    }

    private static func draw() {
        shade(NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186), 0xFFFFFF, 0xE3E8F0, from: 100, to: 924)
        let edge = NSBezierPath(roundedRect: NSRect(x: 102, y: 102, width: 820, height: 820), xRadius: 184, yRadius: 184)
        edge.lineWidth = 4
        tone(0x0B1F3F, 0.12).setStroke()
        edge.stroke()

        let tail = NSBezierPath()
        tail.move(to: NSPoint(x: 476, y: 668))
        tail.line(to: NSPoint(x: 290.8, y: 790.4))
        tail.line(to: NSPoint(x: 327, y: 668))
        tail.close()
        for part in [NSBezierPath(roundedRect: NSRect(x: 196, y: 236, width: 632, height: 440), xRadius: 118, yRadius: 118), tail] {
            shade(part, 0x4096FB, 0x0A5CD8, from: 236, to: 790)
        }

        NSColor.white.set()
        arrow(-56, 84)
        arrow(124, 264)
        let (x, y, reach): (CGFloat, CGFloat, CGFloat) = (512, 456, 54)
        let pinch = reach * 0.17
        let spark = NSBezierPath()
        spark.move(to: NSPoint(x: x, y: y - reach))
        spark.curve(to: NSPoint(x: x + reach, y: y), controlPoint: NSPoint(x: x + pinch, y: y - pinch))
        spark.curve(to: NSPoint(x: x, y: y + reach), controlPoint: NSPoint(x: x + pinch, y: y + pinch))
        spark.curve(to: NSPoint(x: x - reach, y: y), controlPoint: NSPoint(x: x - pinch, y: y + pinch))
        spark.curve(to: NSPoint(x: x, y: y - reach), controlPoint: NSPoint(x: x - pinch, y: y - pinch))
        spark.close()
        spark.lineWidth = reach * 0.09
        spark.lineJoinStyle = .round
        spark.fill()
        spark.stroke()
    }
}
