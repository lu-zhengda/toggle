import AppKit
import SwiftUI

let args = CommandLine.arguments
let mode = args.count > 1 ? args[1] : "render"
let outDir = args.count > 2 ? args[2] : "out"

@MainActor func renderPNG<V: View>(_ v: V, name: String) {
    let r = ImageRenderer(content: v)
    r.scale = 2
    guard let cg = r.cgImage else { print("fail \(name)"); return }
    try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: "\(outDir)/\(name).png"))
    print("ok \(name) \(cg.width)x\(cg.height)")
}

final class KeyWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class GradientView: NSView {
    var dark = false
    override func makeBackingLayer() -> CALayer { CAGradientLayer() }
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() {
        guard let g = layer as? CAGradientLayer else { return }
        g.colors = (dark
            ? [NSColor(red: 0.30, green: 0.15, blue: 0.42, alpha: 1), NSColor(red: 0.15, green: 0.20, blue: 0.48, alpha: 1),
               NSColor(red: 0.10, green: 0.32, blue: 0.42, alpha: 1), NSColor(red: 0.42, green: 0.26, blue: 0.20, alpha: 1)]
            : [NSColor(red: 0.96, green: 0.62, blue: 0.78, alpha: 1), NSColor(red: 0.66, green: 0.72, blue: 0.96, alpha: 1),
               NSColor(red: 0.56, green: 0.86, blue: 0.86, alpha: 1), NSColor(red: 0.98, green: 0.86, blue: 0.55, alpha: 1)]).map { $0.cgColor }
        g.startPoint = CGPoint(x: 0, y: 1); g.endPoint = CGPoint(x: 1, y: 0)
    }
}

@MainActor
final class PanelDelegate: NSObject, NSApplicationDelegate {
    var keep: [NSWindow] = []
    let dark: Bool
    init(dark: Bool) { self.dark = dark }
    func applicationDidFinishLaunching(_ n: Notification) {
        let (c, p) = Seed.make(view: .grid, hidden: Array(Sample.hidden))
        let ap = NSAppearance(named: dark ? .darkAqua : .aqua)
        let screenH = NSScreen.screens[0].frame.height
        let bw: CGFloat = 440, bh: CGFloat = 780
        let back = KeyWindow(contentRect: NSRect(x: 100, y: screenH - 4 - bh, width: bw, height: bh), styleMask: [.borderless], backing: .buffered, defer: false)
        back.appearance = ap; back.level = .popUpMenu
        let gv = GradientView(frame: NSRect(x: 0, y: 0, width: bw, height: bh)); gv.dark = dark; gv.wantsLayer = true
        back.contentView = gv; back.hasShadow = false
        back.makeKeyAndOrderFront(nil)
        let hv = NSHostingView(rootView: ContentView(controller: c, panel: p, isInteractive: false, maxScrollHeight: 2000).background(PanelCorners()))
        let w = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 340, height: 600), styleMask: [.borderless], backing: .buffered, defer: false)
        w.appearance = ap; w.isOpaque = false; w.backgroundColor = .clear; w.hasShadow = false; w.level = .popUpMenu
        w.contentView = hv
        back.addChildWindow(w, ordered: .above)
        w.makeKeyAndOrderFront(nil)
        keep = [back, w]
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let fit = hv.fittingSize
            w.setFrame(NSRect(x: back.frame.minX + 50, y: back.frame.maxY - 50 - fit.height, width: fit.width, height: fit.height), display: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let f = w.frame
                try? "\(Int(f.minX)),\(Int(screenH - f.maxY)),\(Int(f.width)),\(Int(f.height))".write(toFile: "\(outDir)/panel-\(self.dark ? "dark" : "light").rect", atomically: true, encoding: .utf8)
            }
        }
        NSApp.activate(ignoringOtherApps: true)
    }
}

if mode == "panel-light" || mode == "panel-dark" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let d = MainActor.assumeIsolated { PanelDelegate(dark: mode == "panel-dark") }
    app.delegate = d
    app.run()
} else {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        func img(_ n: String) -> NSImage { NSImage(contentsOfFile: "\(outDir)/\(n).png") ?? NSImage(size: NSSize(width: 340, height: 700)) }
        for dark in [false, true] {
            let s = dark ? "dark" : "light"
            let p = img("panel-\(s)")
            renderPNG(VariantA(tab: .toggles, dark: dark, preview: p), name: "A-\(s)")
            renderPNG(VariantB(item: .toggles, dark: dark, preview: p), name: "B-\(s)")
            renderPNG(VariantC(dark: dark, preview: p), name: "C-\(s)")
        }
        let p = img("panel-light")
        renderPNG(VariantA(tab: .general, dark: false, preview: p), name: "A-general-light")
        renderPNG(VariantA(tab: .keepAwake, dark: false, preview: p), name: "A-keepawake-light")
        renderPNG(VariantB(item: .keepAwake, dark: false, preview: p), name: "B-keepawake-light")
        renderPNG(VariantB(item: .general, dark: false, preview: p), name: "B-general-light")
    }
}
