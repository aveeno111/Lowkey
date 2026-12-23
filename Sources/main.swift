import AppKit
import SwiftUI

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = AppModel(demo: CommandLine.arguments.contains("--demo"))
    private var window: NSWindow?
    private var status: NSStatusItem?
    private lazy var panel = MenuPanel(model: model) { [weak self] in self?.showWindow() }

    func applicationDidFinishLaunching(_ n: Notification) {
        buildMainMenu(); model.dress()
        let s = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        s.button?.image = LowMark.menuIcon
        s.button?.toolTip = "Lowkey"; s.button?.target = self; s.button?.action = #selector(iconPressed)
        s.button?.sendAction(on: [.leftMouseDown, .rightMouseDown]); status = s
        showWindow()
    }

    @objc func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1120, height: 720),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
            w.title = "Lowkey"; w.isReleasedWhenClosed = false; w.delegate = self
            w.contentView = NSHostingView(rootView: RootView(model: model))
            w.contentMinSize = NSSize(width: 900, height: 600)
            w.center(); w.setFrameAutosaveName("main")
            // A size remembered from an earlier version may be too small.
            if let v = w.contentView?.frame.size, v.width < 900 || v.height < 600 { w.setContentSize(NSSize(width: max(900, v.width), height: max(600, v.height))) }
            window = w
        }
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Closing the window drops the whole interface; music and Discord carry on.
    func windowWillClose(_ n: Notification) {
        let w = window; window = nil
        DispatchQueue.main.async { w?.contentView = nil }
    }
    func applicationWillTerminate(_ n: Notification) { model.remember() }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { false }
    func applicationShouldHandleReopen(_ a: NSApplication, hasVisibleWindows f: Bool) -> Bool {
        if window?.isVisible != true { showWindow() }       // the player's own invisible window doesn't count
        return true
    }

    @objc func iconPressed() { if let b = status?.button { panel.toggle(from: b) } }
    @objc func goBack() { model.goBack() }
    @objc func foldSidebar() { model.sidebarFolded.toggle() }
    @objc func showLyrics() { if model.signedIn { model.lyricsOpen.toggle() } }

    private func buildMainMenu() {
        let main = NSMenu()
        func sub(_ title: String, _ items: [(String, Selector, String)]) {
            let m = NSMenu(title: title)
            for (t, a, k) in items { m.addItem(withTitle: t, action: a, keyEquivalent: k) }
            let i = NSMenuItem(); i.submenu = m; main.addItem(i)
        }
        sub("Lowkey", [("Hide Lowkey", #selector(NSApplication.hide(_:)), "h"), ("Quit Lowkey", #selector(NSApplication.terminate(_:)), "q")])
        sub("Edit", [("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"),
                     ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        sub("View", [("Back", #selector(goBack), "["), ("Show or Hide Sidebar", #selector(foldSidebar), "b"), ("Show or Hide Lyrics", #selector(showLyrics), "l")])
        sub("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
}
