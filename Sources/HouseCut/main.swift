import AppKit
import SwiftUI
import HouseCutKit

let args = CommandLine.arguments
if args.count > 1, args[1] == "ctl" {   // HouseCut ctl '<json>', or the JSON on standard input
    do { let d = args.count > 2 ? Data(args[2].utf8) : FileHandle.standardInput.readDataToEndOfFile(); guard let j = try? JSONSerialization.jsonObject(with: d), let one = try? JSONSerialization.data(withJSONObject: j) else { throw Problem("That isn't JSON.") }; let r = try Link.send(one), o = try? JSONSerialization.jsonObject(with: r) as? [String: Any]
        if let h = o?["help"] as? String { print(h) } else { FileHandle.standardOutput.write(r) }; exit(o?["error"] == nil ? 0 : 1) } catch { FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8)); exit(1) }
}
if args.count > 1, args[1] == "mcp" { Link.mcp(version: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1"); exit(0) }

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuItemValidation {
    static var updating = false, listening = false; static weak var shared: AppDelegate?
    var window: NSWindow!, prefs: NSWindow?; let ui = UI.shared
    func applicationDidFinishLaunching(_ n: Notification) {
        Self.shared = self; NSApp.appearance = NSAppearance(named: .darkAqua); let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: min(1560, screen.width * 0.92), height: min(980, screen.height * 0.92)), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true; window.titleVisibility = .hidden; window.title = "House Cut"; window.isReleasedWhenClosed = false; window.delegate = self; window.backgroundColor = NSColor(hex: 0x141014); window.contentView = NSHostingView(rootView: Root()); window.center(); window.setFrameAutosaveName("main"); window.makeKeyAndOrderFront(nil)
        menus(); ui.rebuildMenu = { [weak self] in self?.menus() }; NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e) ?? e }
        let back = UserDefaults.standard.bool(forKey: "reopen"), path = UserDefaults.standard.string(forKey: "reopenPath"); UserDefaults.standard.removeObject(forKey: "reopen"); UserDefaults.standard.removeObject(forKey: "reopenPath")
        if pending == nil { if ui.store.recover() { if !back { ui.store.notice = "Brought back unsaved work from last time." } } else if back, let path { try? ui.store.open(URL(fileURLWithPath: path)) } }; if let u = pending { pending = nil; ui.open(u) }
        if ui.claude { Link.serve(ui.commands) }; DispatchQueue.main.async { self.ui.timeline?.fit() }; Task { await Updater.shared.check(quiet: true) }; NSApp.activate()
    }
    private var pending: URL?
    func application(_ a: NSApplication, open urls: [URL]) { let p = urls.first { $0.pathExtension == "housecut" }, m = urls.filter { $0.pathExtension != "housecut" }; if let p { if window == nil { pending = p } else { ui.open(p) } }; if !m.isEmpty { Task { await ui.store.add(m) } } }
    func applicationShouldTerminateAfterLastWindowClosed(_ a: NSApplication) -> Bool { true }
    func windowShouldClose(_ w: NSWindow) -> Bool { NSApp.terminate(nil); return false }
    func applicationShouldTerminate(_ a: NSApplication) -> NSApplication.TerminateReply { if Self.updating { return .terminateNow }; if ui.store.jobs.contains(where: { $0.error == nil && $0.title.hasPrefix("Exporting") }) { let q = NSAlert(); q.messageText = "An export is still running."; q.informativeText = "Quitting now stops it."; q.addButton(withTitle: "Keep Exporting"); q.addButton(withTitle: "Quit"); if q.runModal() == .alertFirstButtonReturn { return .terminateCancel } }; guard ui.settleChanges() else { return .terminateCancel }; ui.store.clearRecovery(); return .terminateNow }
    func applicationWillTerminate(_ n: Notification) { Link.stop() }

    /// Single-key shortcuts, except while typing.
    private func key(_ e: NSEvent) -> NSEvent? {
        guard !Self.listening, e.window === window, window.attachedSheet == nil else { return e }; let k = Keys.name(e), script = window.firstResponder as? ScriptView
        if let t = window.firstResponder as? NSText, script == nil, t.isEditable { return e }
        if let script { if ["delete", "fwddelete"].contains(k) { if !e.isARepeat { script.deleteBackward(nil) }; return nil }; if k == "cmd+c", script.hasPick { script.copy(nil); return nil }; if k == "cmd+x", script.hasPick { script.cut(nil); return nil }; if k == "cmd+v", script.canPaste { script.paste(nil); return nil }; if k == "cmd+a" { script.selectAll(nil); return nil }; if k == "cmd+f" { let i = NSMenuItem(); i.tag = NSTextFinder.Action.showFindInterface.rawValue; script.performTextFinderAction(i); return nil } }
        if k == "esc" { if ui.masking { ui.masking = false; return nil }; if ui.bare { ui.bare = false; return nil } }
        if k.count == 1, let n = Int(k), n > 0, ui.store.line.video.contains(where: { $0.clips.contains { $0.multicamID != nil } }) { ui.store.camera(n - 1); return nil }
        if let a = Action.allCases.first(where: { ui.keys[$0] == k }) { ui.run(a); return nil }; return e
    }
    private func menus() {
        let bar = NSMenu(); func top(_ t: String) -> NSMenu { let i = NSMenuItem(), m = NSMenu(title: t); i.submenu = m; bar.addItem(i); return m }
        let app = top("House Cut"); app.addItem(withTitle: "About House Cut", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""); app.addItem(.separator()); let s = app.addItem(withTitle: "Settings…", action: #selector(settings), keyEquivalent: ","); s.target = self; let u = app.addItem(withTitle: "Check for Updates…", action: #selector(updates), keyEquivalent: ""); u.target = self; app.addItem(.separator()); app.addItem(withTitle: "Hide House Cut", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"); app.addItem(withTitle: "Quit House Cut", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        for (t, list) in Action.menus { let m = top(t); for a in list { guard let a else { m.addItem(.separator()); continue }; let i = NSMenuItem(title: a.label, action: #selector(act(_:)), keyEquivalent: ""); i.target = self; i.representedObject = a.rawValue; if let k = ui.keys[a], !k.isEmpty { i.badge = NSMenuItemBadge(string: Keys.pretty(k)) }; m.addItem(i) } }
        let ws = top("Workspace"); for (i, x) in (Workspace.builtIn + ui.saved).enumerated() { let m = NSMenuItem(title: x.name, action: #selector(space(_:)), keyEquivalent: i < 9 ? "\(i + 1)" : ""); m.keyEquivalentModifierMask = [.option, .command]; m.target = self; m.representedObject = x.name; ws.addItem(m) }
        ws.addItem(.separator()); let sv = ws.addItem(withTitle: "Save Workspace…", action: #selector(saveSpace), keyEquivalent: ""); sv.target = self; ws.addItem(.separator()); for p in Panel.allCases { let m = NSMenuItem(title: p.title, action: #selector(panel(_:)), keyEquivalent: ""); m.target = self; m.representedObject = p.rawValue; ws.addItem(m) }
        let w = top("Window"); w.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: ""); w.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: ""); NSApp.windowsMenu = w; NSApp.mainMenu = bar
    }
    @objc private func act(_ i: NSMenuItem) { guard let a = (i.representedObject as? String).flatMap(Action.init) else { return }; if window.attachedSheet == nil { if let t = window.firstResponder as? NSText, t.isEditable { switch a { case .copy: t.copy(nil); return; case .cut: t.cut(nil); return; case .paste: t.paste(nil); return; case .selectAll: t.selectAll(nil); return; default: break } }
        if let t = window.firstResponder as? ScriptView { switch a { case .delete, .rippleDelete: t.deleteBackward(nil); return; case .copy: if t.hasPick { t.copy(nil); return }; case .cut: if t.hasPick { t.cut(nil); return }; case .paste: if t.canPaste { t.paste(nil); return }; case .selectAll: t.selectAll(nil); return; default: break } }
        ui.run(a) } }
    @objc private func space(_ i: NSMenuItem) { if let w = (Workspace.builtIn + ui.saved).first(where: { $0.name == i.representedObject as? String }) { ui.apply(w) } }
    @objc private func saveSpace() { ui.sheet = .saveWorkspace }
    @objc private func panel(_ i: NSMenuItem) { guard let p = (i.representedObject as? String).flatMap(Panel.init) else { return }; if ui.space.panels.values.contains(where: { $0.contains(p) }) { ui.move(p, to: nil) } else { ui.show(p) } }
    func validateMenuItem(_ i: NSMenuItem) -> Bool { let s = ui.store
        if i.action == #selector(space(_:)) { i.state = i.representedObject as? String == ui.space.name ? .on : .off; return true }
        if i.action == #selector(panel(_:)) { let p = (i.representedObject as? String).flatMap(Panel.init); i.state = ui.space.panels.values.contains { v in p.map(v.contains) ?? false } ? .on : .off; return true }
        switch (i.representedObject as? String).flatMap(Action.init) { case .undo: i.title = s.undoName.map { "Undo \($0)" } ?? "Undo"; return s.undoName != nil; case .redo: i.title = s.redoName.map { "Redo \($0)" } ?? "Redo"; return s.redoName != nil; case .export, .reframe: return s.line.duration > 0; case .enhance, .isolate, .delete, .copy, .cut, .link: return !s.selection.isEmpty || (window.firstResponder as? ScriptView)?.hasPick == true; case .snap: i.state = s.snapping ? .on : .off; return true; default: return true } }
    @objc func settings() { if prefs == nil { let w = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false); w.title = "Settings"; w.isReleasedWhenClosed = false; w.contentView = NSHostingView(rootView: SettingsView()); w.setContentSize(NSSize(width: 560, height: 480)); w.center(); prefs = w }; prefs?.makeKeyAndOrderFront(nil) }
    @objc private func updates() { settings(); Task { await Updater.shared.check() } }
}
MainActor.assumeIsolated { let app = NSApplication.shared, d = AppDelegate(); app.delegate = d; app.setActivationPolicy(.regular); withExtendedLifetime(d) { app.run() } }
