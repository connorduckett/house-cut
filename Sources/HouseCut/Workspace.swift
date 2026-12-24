import SwiftUI
import HouseCutKit

enum Panel: String, Codable, CaseIterable, Identifiable { case media, text, inspector, color, sound, cameras, scopes
    var id: String { rawValue }
    var title: String { switch self { case .media: "Media"; case .text: "Text"; case .inspector: "Clip"; case .color: "Color"; case .sound: "Mixer"; case .cameras: "Cameras"; case .scopes: "Scopes" } }
    var icon: String { switch self { case .media: "square.grid.2x2"; case .text: "text.quote"; case .inspector: "slider.horizontal.3"; case .color: "camera.filters"; case .sound: "slider.vertical.3"; case .cameras: "rectangle.split.2x2"; case .scopes: "waveform" } }
}
enum Area: String, Codable, CaseIterable { case left, right, bottom
    var title: String { switch self { case .left: "Left side"; case .right: "Right side"; case .bottom: "Beside the timeline" } }
}
struct Workspace: Codable, Identifiable, Equatable {
    var id: String { name }; var name = "", panels: [String: [Panel]] = [:], front: [String: Panel] = [:], sizes: [String: Double] = ["left": 300, "right": 300, "bottom": 230, "timeline": 330]
    var videoHeights: [Double]?, audioHeights: [Double]?, patchVideo: Int?, patchAudio: Int?, savesPatch = false, shortcuts: [String: String]?
    static func make(_ n: String, _ l: [Panel], _ r: [Panel], _ b: [Panel], _ s: [String: Double] = [:], v: [Double]? = nil, a: [Double]? = nil) -> Workspace {
        var w = Workspace(); w.name = n; w.panels = ["left": l, "right": r, "bottom": b]; w.sizes.merge(s) { $1 }; w.videoHeights = v; w.audioHeights = a; for (k, p) in w.panels { w.front[k] = p.first }; return w }
    static let builtIn = [
        make("Editing", [.media, .text], [.inspector, .color], [.sound, .scopes], v: [56], a: [56]),
        make("Text", [.text], [.inspector, .media], [], ["left": 520, "timeline": 240], v: [44], a: [44]),
        make("Multicam", [.media, .text], [.cameras, .inspector], [], ["right": 260, "timeline": 280], v: [56], a: [44]),
        make("Color", [.media], [.color, .inspector], [.scopes], ["left": 220, "right": 340, "timeline": 300, "bottom": 380], v: [56], a: [36]),
        make("Audio", [.text, .media], [.inspector], [.sound], ["bottom": 420, "timeline": 460], v: [36], a: [84]),
    ]
}

/// Everything a keyboard shortcut or menu can do.
enum Action: String, CaseIterable, Identifiable {
    case new, open, save, saveAs, importMedia, export, undo, redo, selectAll, deselect, copy, cut, paste, delete, rippleDelete
    case play, back, forward, stepBack, stepForward, jumpBack, jumpForward, previousEdit, nextEdit, start, end
    case markIn, markOut, clearMarks, cutMarks, insert, overwrite, marker
    case split, trimStart, trimEnd, select, blade, snap, link, nudgeLeft, nudgeRight, dissolve, title
    case zoomIn, zoomOut, fit, fullViewer, enhance, isolate, mask, autoColor, reframe, multicam
    var id: String { rawValue }
    var label: String { switch self {
        case .new: "New Project"; case .open: "Open…"; case .save: "Save"; case .saveAs: "Save As…"; case .importMedia: "Import Media…"; case .export: "Export…"; case .undo: "Undo"; case .redo: "Redo"; case .selectAll: "Select All"; case .deselect: "Deselect All"; case .copy: "Copy"; case .cut: "Cut"; case .paste: "Paste"; case .delete: "Delete and Leave Gap"; case .rippleDelete: "Delete and Close Gap"
        case .play: "Play or Pause"; case .back: "Play Backward (faster each press)"; case .forward: "Play Forward (faster each press)"; case .stepBack: "Back One Frame"; case .stepForward: "Forward One Frame"; case .jumpBack: "Back One Second"; case .jumpForward: "Forward One Second"; case .previousEdit: "Previous Cut"; case .nextEdit: "Next Cut"; case .start: "Go to Start"; case .end: "Go to End"
        case .markIn: "Mark In"; case .markOut: "Mark Out"; case .clearMarks: "Clear In and Out"; case .cutMarks: "Cut Marked Range"; case .insert: "Insert from Source"; case .overwrite: "Overwrite from Source"; case .marker: "Add Marker"
        case .split: "Split at Playhead"; case .trimStart: "Trim Start to Playhead"; case .trimEnd: "Trim End to Playhead"; case .select: "Selection Tool"; case .blade: "Blade Tool"; case .snap: "Snapping"; case .link: "Link or Unlink Picture and Sound"; case .nudgeLeft: "Nudge Left One Frame"; case .nudgeRight: "Nudge Right One Frame"; case .dissolve: "Add or Remove Dissolve"; case .title: "Add Title"
        case .zoomIn: "Zoom In"; case .zoomOut: "Zoom Out"; case .fit: "Fit Timeline"; case .fullViewer: "Viewer Only"; case .enhance: "Enhance Speech"; case .isolate: "Isolate Voice"; case .mask: "Mask an Object…"; case .autoColor: "Auto Color"; case .reframe: "Auto Reframe…"; case .multicam: "Make Multicam from Selected Media…" } }
    static let menus: [(String, [Action?])] = [
        ("File", [.new, .open, nil, .save, .saveAs, nil, .importMedia, .export]), ("Edit", [.undo, .redo, nil, .cut, .copy, .paste, nil, .delete, .rippleDelete, nil, .selectAll, .deselect]),
        ("Clip", [.split, .trimStart, .trimEnd, nil, .dissolve, .link, .nudgeLeft, .nudgeRight, nil, .title, nil, .enhance, .isolate, .mask, .autoColor]),
        ("Mark", [.markIn, .markOut, .clearMarks, .cutMarks, nil, .marker, nil, .insert, .overwrite]), ("Timeline", [.reframe, .multicam, nil, .select, .blade, .snap, nil, .zoomIn, .zoomOut, .fit]),
        ("Playback", [.play, .back, .forward, nil, .stepBack, .stepForward, .jumpBack, .jumpForward, nil, .previousEdit, .nextEdit, .start, .end])]
}

enum Keys {
    static let standard: [Action: String] = [.new: "cmd+n", .open: "cmd+o", .save: "cmd+s", .saveAs: "shift+cmd+s", .importMedia: "cmd+i", .export: "cmd+e", .undo: "cmd+z", .redo: "shift+cmd+z", .selectAll: "cmd+a", .deselect: "shift+cmd+a", .copy: "cmd+c", .cut: "cmd+x", .paste: "cmd+v", .delete: "shift+delete", .rippleDelete: "delete",
        .play: "space", .back: "j", .forward: "l", .stepBack: "left", .stepForward: "right", .jumpBack: "shift+left", .jumpForward: "shift+right", .previousEdit: "up", .nextEdit: "down", .start: "home", .end: "end", .markIn: "i", .markOut: "o", .clearMarks: "opt+x", .cutMarks: "x", .insert: ",", .overwrite: ".", .marker: "m",
        .split: "s", .trimStart: "q", .trimEnd: "w", .select: "v", .blade: "b", .snap: "n", .link: "cmd+l", .nudgeLeft: "opt+left", .nudgeRight: "opt+right", .dissolve: "cmd+t", .title: "t", .zoomIn: "=", .zoomOut: "-", .fit: "shift+z", .fullViewer: "`", .enhance: "shift+e", .autoColor: "shift+c", .mask: "shift+m", .multicam: "shift+cmd+m", .reframe: "shift+cmd+r"]
    static let presets: [(String, [Action: String])] = [("House Cut", standard),
        ("Premiere Pro", standard.merging([.export: "cmd+m", .delete: "delete", .rippleDelete: "shift+delete", .split: "cmd+k", .blade: "c", .cutMarks: "'", .snap: "s", .zoomIn: "=", .zoomOut: "-", .fit: "\\", .dissolve: "cmd+d", .title: "cmd+t", .link: "cmd+l", .clearMarks: "shift+cmd+x"]) { $1 }),
        ("Final Cut Pro", standard.merging([.blade: "b", .select: "a", .split: "cmd+b", .trimStart: "opt+[", .trimEnd: "opt+]", .insert: "w", .overwrite: "d", .fit: "shift+z", .zoomIn: "cmd+=", .zoomOut: "cmd+-", .title: "ctrl+t", .cutMarks: "opt+delete", .nudgeLeft: ",", .nudgeRight: "."]) { $1 })]
    private static let codes: [UInt16: String] = [49: "space", 51: "delete", 117: "fwddelete", 123: "left", 124: "right", 125: "down", 126: "up", 115: "home", 119: "end", 36: "return", 53: "esc", 48: "tab"]
    static func name(_ e: NSEvent) -> String {
        var m = ""; let f = e.modifierFlags; if f.contains(.control) { m += "ctrl+" }; if f.contains(.option) { m += "opt+" }; if f.contains(.shift) { m += "shift+" }; if f.contains(.command) { m += "cmd+" }
        return m + (codes[e.keyCode] ?? (e.characters(byApplyingModifiers: []) ?? e.charactersIgnoringModifiers ?? "").lowercased())
    }
    static func pretty(_ k: String) -> String {
        guard !k.isEmpty else { return "" }; var p = k.components(separatedBy: "+"); if k.hasSuffix("+") { p = [String(k.dropLast()), "+"].filter { !$0.isEmpty } }; let last = p.removeLast()
        return p.map { ["ctrl": "⌃", "opt": "⌥", "shift": "⇧", "cmd": "⌘"][$0] ?? $0 }.joined() + (["space": "Space", "delete": "⌫", "fwddelete": "⌦", "left": "←", "right": "→", "up": "↑", "down": "↓", "home": "Home", "end": "End", "return": "↩", "esc": "Esc", "tab": "⇥"][last] ?? last.uppercased())
    }
}

/// Interface state: layout, tools, shortcuts and what's open.
@MainActor final class UI: ObservableObject {
    static let shared = UI(); let store = Store(); lazy var commands = Commands(store); let source = SourceModel()
    @Published var space = Workspace.builtIn[0] { didSet { if space != oldValue { persist() } } }
    @Published var saved: [Workspace] = [] { didSet { rebuildMenu?() } }
    @Published var keys = Keys.standard { didSet { persist(); rebuildMenu?() } }
    @Published var blade = false
    @Published var showSource = false
    @Published var masking = false
    @Published var bare = false
    @Published var sheet: Sheet?
    @Published var linked = true
    @Published var claude = UserDefaults.standard.object(forKey: "claude") as? Bool ?? true { didSet { UserDefaults.standard.set(claude, forKey: "claude"); claude ? Link.serve(commands) : Link.stop() } }
    @Published var transcribe = UserDefaults.standard.object(forKey: "transcribe") as? Bool ?? true { didSet { UserDefaults.standard.set(transcribe, forKey: "transcribe"); store.autoTranscribe = transcribe } }
    @Published var language = UserDefaults.standard.string(forKey: "language") ?? "en-US" { didSet { UserDefaults.standard.set(language, forKey: "language"); store.language = language } }
    enum Sheet: String, Identifiable { case export, reframe, multicam, saveWorkspace, timeline; var id: String { rawValue } }
    var rebuildMenu: (() -> Void)?; weak var timeline: TimelineCanvas?; var clipboard: [(TrackRef, Clip)] = []
    private var loading = true; private static var file: URL { Folder.sub("Workspaces").appendingPathComponent("workspaces.json") }
    private struct Disk: Codable { var current: Workspace, saved: [Workspace], keys: [String: String] }
    private init() {
        if let d = try? Data(contentsOf: Self.file), let k = try? JSONDecoder().decode(Disk.self, from: d) { space = k.current; saved = k.saved; keys = Self.decode(k.keys) }
        store.autoTranscribe = transcribe; store.language = language; loading = false
    }
    private static func decode(_ k: [String: String]) -> [Action: String] { var out = Keys.standard; for (a, s) in k { if let a = Action(rawValue: a) { out[a] = s } }; return out }
    private func persist() { guard !loading else { return }; if let d = try? JSONEncoder().encode(Disk(current: space, saved: saved, keys: Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0.rawValue, keys[$0] ?? "") }))) { try? d.write(to: Self.file, options: .atomic) } }

    func apply(_ w: Workspace) {
        space = w; bare = false; if w.savesPatch { store.patchVideo = w.patchVideo; store.patchAudio = w.patchAudio }; if let k = w.shortcuts { keys = Self.decode(k) }; store.multicamMode = w.panels.values.contains { $0.contains(.cameras) } && w.front.values.contains(.cameras)
        store.adjust { l in for (tracks, h) in [(\Timeline.video, w.videoHeights), (\Timeline.audio, w.audioHeights)] { if let h, let last = h.last { for i in l[keyPath: tracks].indices { l[keyPath: tracks][i].height = i < h.count ? h[i] : last } } } }
    }
    func saveWorkspace(_ n: String, layout: Bool, heights: Bool, patch: Bool, shortcuts: Bool) {
        var w = layout ? space : (saved.first { $0.name == n } ?? space); w.name = n; w.videoHeights = heights ? store.line.video.map(\.height) : nil; w.audioHeights = heights ? store.line.audio.map(\.height) : nil; w.savesPatch = patch; w.patchVideo = store.patchVideo; w.patchAudio = store.patchAudio
        w.shortcuts = shortcuts ? Dictionary(uniqueKeysWithValues: Action.allCases.map { ($0.rawValue, keys[$0] ?? "") }) : nil; saved.removeAll { $0.name == n }; saved.append(w); space = w; persist()
    }
    func removeWorkspace(_ n: String) { saved.removeAll { $0.name == n }; persist() }
    func show(_ p: Panel) { for a in Area.allCases where space.panels[a.rawValue]?.contains(p) == true { space.front[a.rawValue] = p; return }; move(p, to: .right) }
    func move(_ p: Panel, to a: Area?) { var w = space; for k in Area.allCases.map(\.rawValue) { w.panels[k]?.removeAll { $0 == p }; if w.front[k] == p { w.front[k] = w.panels[k]?.first } }; if let a { w.panels[a.rawValue, default: []].append(p); w.front[a.rawValue] = p }; space = w }

    // MARK: Doing things

    private func warn(_ e: Error) { store.notice = e.localizedDescription }
    /// True if it's fine to replace the open project.
    func settleChanges() -> Bool {
        guard store.dirty, store.project != Project() else { return true }; let a = NSAlert(); a.messageText = "Save changes to \(store.title)?"; a.informativeText = "Your changes will be lost if you don't save them."; for b in ["Save", "Cancel", "Don't Save"] { a.addButton(withTitle: b) }
        switch a.runModal() { case .alertFirstButtonReturn: return save(); case .alertThirdButtonReturn: return true; default: return false }
    }
    @discardableResult func save(as ask: Bool = false) -> Bool {
        var u = ask ? nil : store.url; if u == nil { let p = NSSavePanel(); p.allowedContentTypes = [.init(filenameExtension: "housecut")!]; p.nameFieldStringValue = store.title; guard p.runModal() == .OK, let x = p.url else { return false }; u = x }
        do { try store.save(to: u); return true } catch { warn(error); return false }
    }
    func open(_ u: URL) { guard settleChanges() else { return }; do { try store.open(u); timeline?.fit() } catch { warn(error) } }
    func importFiles() { let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = true; p.prompt = "Import"; p.message = "Choose video, audio or picture files, or whole folders."; if p.runModal() == .OK { Task { await store.add(p.urls) } } }
    func place(insert: Bool) {
        let id: UUID, a: Double?, b: Double?; if showSource, let m = source.item { (id, a, b) = (m.id, source.markIn, source.markOut) } else if store.picked.count == 1, let p = store.picked.first { (id, a, b) = (p, nil, nil) } else { store.notice = "Select something in the media bin first."; return }
        do { let ids = try store.place(id, at: store.time, from: a, to: b, video: store.patchVideo, audio: store.patchAudio, insert: insert); if let e = ids.compactMap({ store.line.find($0)?.clip.end }).max() { store.player.seek(e) }; showSource = false } catch { warn(error) }
    }
    func run(_ a: Action) {
        let s = store, p = s.player, t = s.time, l = s.line; let src = showSource && source.item != nil
        switch a {
        case .new: if settleChanges() { s.new() }
        case .open: let o = NSOpenPanel(); o.allowedContentTypes = [.init(filenameExtension: "housecut")!]; if o.runModal() == .OK, let u = o.url { open(u) }
        case .save: save(); case .saveAs: save(as: true); case .importMedia: importFiles(); case .export: sheet = .export
        case .undo: s.undo(); case .redo: s.redo(); case .selectAll: s.selection = Set(l.refs.flatMap { l[$0].clips.map(\.id) }); case .deselect: s.selection = []
        case .copy, .cut: let ids = s.selection; guard !ids.isEmpty else { return }; let c = l.refs.flatMap { r in l[r].clips.filter { ids.contains($0.id) }.map { (r, $0) } }, z = c.map { $0.1.start }.min() ?? 0; clipboard = c.map { r, x in var x = x; x.start -= z; return (r, x) }; if a == .cut { s.delete(ripple: false) }
        case .paste: guard !clipboard.isEmpty else { return }; var ids: Set<UUID> = []; s.editLine("Paste") { ids = $0.paste(clipboard, at: t, ripple: false) }; s.selection = ids; p.seek(t + (clipboard.map { $0.1.end }.max() ?? 0))
        case .delete: s.delete(ripple: false); case .rippleDelete: if s.selection.isEmpty, let g = timeline?.pickedGap { s.editLine("Close gap") { $0.extract(g.0, g.1) }; timeline?.pickedGap = nil } else { s.delete(ripple: true) }
        case .play: src ? source.toggle() : p.toggle(); case .back: src ? source.shuttle(-1) : p.shuttle(-1); case .forward: src ? source.shuttle(1) : p.shuttle(1)
        case .stepBack: src ? source.seek(source.time - 1 / 30) : { p.pause(); p.seek(l.snap(t - l.frame)) }(); case .stepForward: src ? source.seek(source.time + 1 / 30) : { p.pause(); p.seek(min(l.duration, l.snap(t + l.frame))) }()
        case .jumpBack: src ? source.seek(source.time - 1) : p.seek(l.snap(t - 1)); case .jumpForward: src ? source.seek(source.time + 1) : p.seek(min(l.duration, l.snap(t + 1)))
        case .previousEdit: p.seek(l.edges.filter { $0 < t - 1e-4 }.max() ?? 0); case .nextEdit: p.seek(l.edges.filter { $0 > t + 1e-4 }.min() ?? l.duration); case .start: src ? source.seek(0) : p.seek(0); case .end: src ? source.seek(source.item?.duration ?? 0) : p.seek(l.duration)
        case .markIn: if src { source.markIn = source.time; if let o = source.markOut, o <= source.time { source.markOut = nil } } else { s.markIn = l.snap(t); if let o = s.markOut, o <= t { s.markOut = nil } }
        case .markOut: if src { source.markOut = source.time; if let i = source.markIn, i >= source.time { source.markIn = nil } } else { s.markOut = l.snap(t); if let i = s.markIn, i >= t { s.markIn = nil } }
        case .clearMarks: if src { source.markIn = nil; source.markOut = nil } else { s.markIn = nil; s.markOut = nil }; case .cutMarks: s.extractMarks(); case .insert: place(insert: true); case .overwrite: place(insert: false); case .marker: s.marker()
        case .split: s.split(); case .trimStart: s.trimToPlayhead(.leading); case .trimEnd: s.trimToPlayhead(.trailing); case .select: blade = false; case .blade: blade = true; case .snap: s.snapping.toggle()
        case .link: let ids = l.linked(s.selection); guard !ids.isEmpty else { return }; let on = ids.contains { l.find($0)?.clip.linkID != nil }, n = UUID(); s.set(ids, on ? "Unlink" : "Link") { $0.linkID = on ? nil : n }
        case .nudgeLeft, .nudgeRight: let ids = l.linked(s.selection); if !ids.isEmpty { s.editLine("Nudge", merge: "nudge") { $0.move(ids, by: a == .nudgeLeft ? -l.frame : l.frame, tracks: 0) } }
        case .dissolve: let ids = l.linked(s.selection); guard !ids.isEmpty else { s.notice = "Select the clip that comes after the cut, then add a dissolve."; return }; let on = ids.contains { (l.find($0)?.clip.dissolve ?? 0) > 0 }; s.set(ids, on ? "Remove dissolve" : "Dissolve") { $0.dissolve = on ? 0 : min(1, $0.duration / 2) }
        case .title: s.addTitle(TitleSettings(), at: t); show(.inspector); showSource = false
        case .zoomIn: timeline?.zoom(1.5); case .zoomOut: timeline?.zoom(1 / 1.5); case .fit: timeline?.fit(); case .fullViewer: bare.toggle()
        case .enhance: s.voice(s.selection, VoiceSettings(mode: .enhance)); case .isolate: s.voice(s.selection, VoiceSettings(mode: .isolate)); case .mask: startMask(); case .autoColor: Task { await s.autoColor(picture) }
        case .reframe: if l.duration > 0 { sheet = .reframe }; case .multicam: if s.picked.count > 1 { sheet = .multicam } else { s.notice = "Select two or more recordings in the media bin first. Hold Command to select several." }
        }
    }
    var picture: Set<UUID> { let l = store.line, all = l.linked(store.selection); return Set(l.video.flatMap(\.clips).filter { all.contains($0.id) }.map(\.id)) }
    func startMask() {
        let l = store.line, t = store.time; if picture.count != 1 { if let c = l.video.reversed().flatMap(\.clips).first(where: { $0.title == nil && $0.start <= t && $0.end > t }) { store.selection = [c.id] } else { store.notice = "Put the playhead on a video clip first."; return } }
        if let id = picture.first, let c = l.find(id)?.clip, t < c.start || t >= c.end { store.player.seek(c.start) }; store.player.pause(); showSource = false; masking = true
    }
}

/// The clip being previewed before it goes on the timeline.
import AVFoundation
@MainActor final class SourceModel: ObservableObject {
    let av = AVPlayer(); @Published var item: MediaItem?; @Published var time = 0.0; @Published var playing = false; @Published var markIn: Double?; @Published var markOut: Double?; private var watch: Any?
    init() { watch = av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in MainActor.assumeIsolated { guard let s = self else { return }; if s.playing { s.time = t.seconds; if s.av.rate == 0 { s.playing = false } } } } }
    func load(_ m: MediaItem) { av.pause(); playing = false; item = m; time = 0; markIn = nil; markOut = nil; av.replaceCurrentItem(with: m.kind == .image ? nil : AVPlayerItem(asset: Media.asset(m.url))) }
    func seek(_ t: Double) { time = min(max(0, t), item?.duration ?? 0); av.seek(to: Time.cm(time), toleranceBefore: .zero, toleranceAfter: .zero) }
    func toggle() { playing ? { av.pause(); playing = false }() : shuttle(1) }
    func shuttle(_ d: Float) { let r = playing && av.rate * d > 0 ? min(8, abs(av.rate) * 2) * d : d; if time >= (item?.duration ?? 0) - 0.05, d > 0 { seek(0) }; av.rate = r; playing = true }
}
