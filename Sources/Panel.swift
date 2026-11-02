import AppKit
import WebKit

protocol DeckBridgeDelegate: AnyObject {
    func bridge(_ action: String, payload: [String: Any], from: DeckWindowController)
}

enum DeckMode { case full, mini }

/// Schwebendes Panel ohne Titelleiste, das Tastatur annimmt, ohne die App zu aktivieren.
final class DeckPanel: NSPanel {
    var wantsKey = true
    override var canBecomeKey: Bool { wantsKey }
    override var canBecomeMain: Bool { false }
}

/// Unsichtbarer Griff ueber dem Kopf der Mini-Karte: ziehen verschiebt, Klick klappt zu, Rechtsklick zeigt das Menue.
final class DragHandleView: NSView {
    var onClick: (() -> Void)?
    var onMenu: ((NSEvent) -> Void)?
    override func mouseDown(with event: NSEvent) {
        let start = window?.frame.origin ?? .zero
        // performDrag kehrt erst nach dem Loslassen zurueck; hat sich nichts bewegt, war es ein Klick.
        window?.performDrag(with: event)
        if let w = window, abs(w.frame.origin.x - start.x) < 2, abs(w.frame.origin.y - start.y) < 2 { onClick?() }
    }
    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
}

final class DeckWindowController: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
    let mode: DeckMode
    let panel: DeckPanel
    let webView: WKWebView
    weak var delegate: DeckBridgeDelegate?
    private var ready = false
    private var pendingJS: [String] = []
    private var clickMonitor: Any?
    private let width: CGFloat
    private var contentHeight: CGFloat = 320
    private(set) var handle: DragHandleView?
    var onMoved: ((NSPoint) -> Void)?      // Mini: unten rechts als Ankerpunkt

    // Mini-Widget: Das Fenster ist durchsichtig und reicht vom Anker bis zum oberen Bildschirmrand.
    // Die Karte sitzt unten darin und waechst per CSS-Animation, das Fenster selbst aendert sich nicht.
    // Ausserhalb der Karte ignoriert das Fenster die Maus, Klicks gehen an die Fenster dahinter.
    private var anchor: NSPoint?
    private var cardTop: CGFloat = 0        // Abstand der Kartenoberkante vom oberen Fensterrand (Punkte)
    private let margin: CGFloat = 12        // Schattenrand um die Karte
    private var mouseMonitors: [Any] = []
    private var programmaticMove = false
    private var refitWork: DispatchWorkItem?

    init(mode: DeckMode, width: CGFloat, uiURL: URL, anchor: NSPoint?) {
        self.mode = mode
        self.width = width
        self.anchor = anchor
        panel = DeckPanel(contentRect: NSRect(x: 0, y: 0, width: width, height: mode == .mini ? 400 : 320),
                          styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
                          backing: .buffered, defer: false)
        panel.wantsKey = mode == .full
        panel.level = mode == .mini ? .statusBar : .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = mode == .full   // Mini: Schatten zeichnet die Karte selbst
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = mode == .mini
            ? [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            : [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.animationBehavior = mode == .mini ? .none : .utilityWindow
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.acceptsMouseMovedEvents = true

        let cfg = WKWebViewConfiguration()
        cfg.preferences.setValue(true, forKey: "developerExtrasEnabled")
        let ucc = WKUserContentController()
        cfg.userContentController = ucc
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: 400), configuration: cfg)
        webView.setValue(false, forKey: "drawsBackground")
        webView.autoresizingMask = [.width, .height]

        if mode == .mini {
            let container = NSView(frame: NSRect(x: 0, y: 0, width: width, height: 400))
            container.wantsLayer = true
            container.layer?.backgroundColor = NSColor.clear.cgColor
            container.addSubview(webView)
            let h = DragHandleView(frame: .zero)
            container.addSubview(h)
            handle = h
            panel.contentView = container
        } else {
            let effect = NSVisualEffectView(frame: panel.contentView!.bounds)
            effect.autoresizingMask = [.width, .height]
            effect.material = .popover
            effect.blendingMode = .behindWindow
            effect.state = .active
            // Rundung als Maske auf der Glasflaeche selbst, sonst bleibt an den Ecken ein Rest des Rechtecks sichtbar.
            let radius: CGFloat = 24
            let mask = NSImage(size: NSSize(width: radius * 2 + 1, height: radius * 2 + 1), flipped: false) { rect in
                NSColor.black.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
                return true
            }
            mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
            mask.resizingMode = .stretch
            effect.maskImage = mask
            effect.wantsLayer = true
            effect.layer?.cornerRadius = radius
            effect.layer?.cornerCurve = .continuous
            effect.layer?.masksToBounds = true
            webView.frame = effect.bounds
            effect.addSubview(webView)
            panel.contentView = effect
        }

        super.init()
        ucc.add(self, name: "deck")
        webView.navigationDelegate = self
        var comps = URLComponents(url: uiURL, resolvingAgainstBaseURL: false)!
        comps.query = mode == .mini ? "mode=mini" : nil
        webView.loadFileURL(comps.url!, allowingReadAccessTo: uiURL.deletingLastPathComponent())
        if mode == .mini {
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: NSWindow.didMoveNotification, object: panel)
            NotificationCenter.default.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        }
    }

    // MARK: Sichtbarkeit
    var isVisible: Bool { panel.isVisible }
    func toggle() { isVisible ? hide() : show() }

    func show() {
        position()
        if mode == .mini {
            panel.orderFrontRegardless()
            installMouseTracking()
            eval("Deck.shown()")
            return
        }
        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            panel.animator().alphaValue = 1
        }
        eval("Deck.shown()")
        installClickMonitor()
    }

    func hide() {
        removeClickMonitor()
        if mode == .mini { removeMouseTracking(); panel.orderOut(nil); return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            self?.panel.orderOut(nil)
        })
    }

    private func screenForMouse() -> NSScreen {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main ?? NSScreen.screens[0]
    }

    private func screen(containing p: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSPointInRect(p, $0.frame) }
    }

    private func position() {
        if mode == .mini { fitMini(); return }
        let vf = screenForMouse().visibleFrame
        let maxH = floor(vf.height * 0.78)
        let h = min(contentHeight, maxH)
        let x = vf.midX - width / 2
        let y = vf.maxY - h - floor(vf.height * 0.11)
        panel.setFrame(NSRect(x: x, y: max(vf.minY, y), width: width, height: h), display: true)
    }

    // MARK: Mini: Fenster vom Anker bis oben
    private func fitMini() {
        var a = anchor
        if let p = a, screen(containing: NSPoint(x: p.x - 20, y: p.y + 20)) == nil { a = nil }
        if a == nil {
            let vf = (NSScreen.main ?? NSScreen.screens[0]).visibleFrame
            a = NSPoint(x: vf.maxX - 2, y: vf.minY + 2)   // Karte sitzt 14 px vom Rand (12 px Schattenrand)
        }
        let scr = screen(containing: NSPoint(x: a!.x - 20, y: a!.y + 20)) ?? NSScreen.main ?? NSScreen.screens[0]
        let vf = scr.visibleFrame
        var x = a!.x - width
        x = min(max(x, vf.minX), vf.maxX - width)
        let y = min(max(a!.y, vf.minY), vf.maxY - 80)
        anchor = NSPoint(x: x + width, y: y)
        let frame = NSRect(x: x, y: y, width: width, height: vf.maxY - y)
        programmaticMove = true
        panel.setFrame(frame, display: true)
        programmaticMove = false
        layoutHandle()
    }

    @objc private func moved() {
        guard mode == .mini, !programmaticMove else { return }
        // Nach dem Ziehen: neuen Anker merken und das Fenster wieder bis oben aufspannen.
        let f = panel.frame
        anchor = NSPoint(x: f.maxX, y: f.minY)
        refitWork?.cancel()
        let w = DispatchWorkItem { [weak self] in
            guard let self = self, let a = self.anchor else { return }
            self.fitMini()
            self.onMoved?(a)
        }
        refitWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }

    @objc private func screensChanged() { if panel.isVisible { fitMini() } }

    /// Die Karte meldet ihre Oberkante, der native Griff liegt genau ueber ihrem Kopf.
    private func layoutHandle() {
        guard let h = handle, let c = panel.contentView else { return }
        let top = cardTop > 0 ? cardTop : max(0, c.bounds.height - 60)
        h.frame = NSRect(x: margin, y: c.bounds.height - top - 34, width: width - 2 * margin, height: 34)
    }

    /// Bereich der Karte in Bildschirmkoordinaten.
    private var cardRectOnScreen: NSRect {
        let f = panel.frame
        let top = cardTop > 0 ? cardTop : f.height - 60
        return NSRect(x: f.minX + margin, y: f.minY + margin, width: width - 2 * margin, height: max(0, f.height - top - margin))
    }

    private func updateMousePassThrough(_ p: NSPoint = NSEvent.mouseLocation) {
        let inside = NSPointInRect(p, cardRectOnScreen.insetBy(dx: -2, dy: -2))
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
    }

    private func installMouseTracking() {
        guard mouseMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.updateMousePassThrough() }) { mouseMonitors.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.updateMousePassThrough(); return e }) { mouseMonitors.append(l) }
        updateMousePassThrough()
    }

    private func removeMouseTracking() {
        for m in mouseMonitors { NSEvent.removeMonitor(m) }
        mouseMonitors.removeAll()
    }

    // MARK: Grosses Deck: Hoehe folgt dem Inhalt
    func setContentHeight(_ h: CGFloat) {
        contentHeight = max(140, h)
        guard panel.isVisible else { return }
        let old = panel.frame
        let screen = panel.screen ?? NSScreen.main!
        let newH = min(contentHeight, floor(screen.visibleFrame.height * 0.78))
        let frame = NSRect(x: old.minX, y: old.maxY - newH, width: old.width, height: newH)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
        }
    }

    private func installClickMonitor() {
        removeClickMonitor()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            self?.hide()
        }
    }
    private func removeClickMonitor() {
        if let m = clickMonitor { NSEvent.removeMonitor(m); clickMonitor = nil }
    }

    func snapshot(to url: URL) {
        let cfg = WKSnapshotConfiguration()
        cfg.rect = webView.bounds
        if mode == .mini, cardTop > 0 {
            // nur die Karte samt Schattenrand aufnehmen
            let y = max(0, cardTop - margin)
            cfg.rect = NSRect(x: 0, y: y, width: webView.bounds.width, height: webView.bounds.height - y)
        }
        webView.takeSnapshot(with: cfg) { img, _ in
            guard let img = img, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else { return }
            try? png.write(to: url)
        }
    }

    // MARK: Bruecke Swift -> JS
    func eval(_ js: String) {
        guard ready else { pendingJS.append(js); return }
        webView.evaluateJavaScript(js) { _, _ in }
    }

    func render(_ json: String) { eval("Deck.render(\(json))") }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        for js in pendingJS { webView.evaluateJavaScript(js) { _, _ in } }
        pendingJS.removeAll()
    }

    // MARK: Bruecke JS -> Swift
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let action = body["a"] as? String else { return }
        if action == "size" {
            if mode == .mini {
                if let top = body["top"] as? Double { cardTop = CGFloat(top); layoutHandle(); updateMousePassThrough() }
            } else if let h = body["h"] as? Double {
                setContentHeight(CGFloat(h))
            }
            return
        }
        delegate?.bridge(action, payload: body, from: self)
    }
}
