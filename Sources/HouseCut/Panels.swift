import SwiftUI
import HouseCutKit

// MARK: Media

struct MediaPanel: View { @EnvironmentObject var store: Store; @ObservedObject var ui = UI.shared; @State private var find = ""; @State private var folder = ""; @State private var anchor: UUID?
    private var folders: [String] { Array(Set(store.project.media.map(\.folder))).filter { !$0.isEmpty }.sorted() }
    private var items: [MediaItem] { store.project.media.filter { m in (folder.isEmpty || m.folder == folder) && (find.isEmpty || m.name.localizedCaseInsensitiveContains(find) || (m.words?.map(\.text).joined(separator: " ").localizedCaseInsensitiveContains(find) ?? false)) } }
    private var cams: [Multicam] { folder.isEmpty ? store.project.multicams.filter { find.isEmpty || $0.name.localizedCaseInsensitiveContains(find) } : [] }
    var body: some View { VStack(spacing: 0) {
        HStack(spacing: 6) { Button("Import") { ui.importFiles() }.buttonStyle(Soft()); TextField("Search names and words", text: $find).textFieldStyle(.plain).font(.system(size: 12)).padding(.horizontal, 8).padding(.vertical, 5).background(Theme.raised, in: .rect(cornerRadius: 6)); if !folders.isEmpty { Picker("Folder", selection: $folder) { Text("All").tag(""); ForEach(folders, id: \.self) { Text($0).tag($0) } }.labelsHidden().fixedSize().controlSize(.small) } }.padding(8)
        if store.project.media.isEmpty { Hint(icon: "film.stack", title: "No media yet", text: "Drop video, audio, pictures or whole folders here. Speech is transcribed as it comes in.") }
        else { ScrollView { LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 8)], spacing: 8) { ForEach(cams) { c in Card(id: c.id, name: c.name, detail: "\(c.angles.count) angles", length: c.duration, media: c.angles.compactMap { store.project.item($0.mediaID) }.first { $0.hasVideo }, cam: true, pick: pick) }; ForEach(items) { m in Card(id: m.id, name: m.name, detail: detail(m), length: m.kind == .image ? nil : m.duration, media: m, cam: false, pick: pick) } }.padding(8) }.contentShape(.rect).onTapGesture { store.picked = [] } }
        if store.picked.count > 1 { HStack { Text("\(store.picked.count) selected").font(.system(size: 12)).foregroundStyle(Theme.soft); Spacer(); Button("Make multicam") { ui.sheet = .multicam }.buttonStyle(Soft()) }.padding(8).background(Theme.raised.opacity(0.5)) }
    }.dropDestination(for: URL.self) { u, _ in Task { await store.add(u) }; return true } }
    private func detail(_ m: MediaItem) -> String { !m.online ? "Missing" : m.kind == .audio ? "Audio" : m.kind == .image ? "Picture" : "\(m.height)p \(String(format: "%g", (m.fps * 100).rounded() / 100))" }
    private func pick(_ id: UUID) { let f = NSEvent.modifierFlags, all = cams.map(\.id) + items.map(\.id); if f.contains(.command) { store.picked.formSymmetricDifference([id]) } else if f.contains(.shift), let a = anchor.flatMap(all.firstIndex), let b = all.firstIndex(of: id) { store.picked.formUnion(all[min(a, b)...max(a, b)]) } else { store.picked = [id] }; anchor = id }
}
private struct Card: View { let id: UUID, name, detail: String, length: Double?, media: MediaItem?, cam: Bool, pick: (UUID) -> Void
    @EnvironmentObject var store: Store; @State private var image: CGImage?; private var on: Bool { store.picked.contains(id) }
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ZStack(alignment: .bottomTrailing) { Rectangle().fill(Theme.ground); if let image { Image(decorative: image, scale: 1).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: .infinity) } else { Image(systemName: media?.kind == .audio ? "waveform" : "film").font(.system(size: 22)).foregroundStyle(Theme.tone).frame(maxWidth: .infinity, maxHeight: .infinity) }
                if let length { Text(Time.short(length)).font(.system(size: 10).monospacedDigit()).padding(.horizontal, 4).padding(.vertical, 1).background(.black.opacity(0.65), in: .rect(cornerRadius: 3)).padding(4) } }.aspectRatio(16 / 9, contentMode: .fit).clipShape(.rect(cornerRadius: 5)).overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(on ? Theme.tint : Theme.line, lineWidth: on ? 2 : 1))
            Text(name).font(.system(size: 11.5, weight: .medium)).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) { if cam { Image(systemName: "rectangle.split.2x2").font(.system(size: 9)) } else if media?.words != nil { Image(systemName: "text.quote").font(.system(size: 9)).help("Transcribed") }; Text(detail).font(.system(size: 10.5)) }.foregroundStyle(media?.online == false ? Theme.warn : Theme.soft)
        }.foregroundStyle(Theme.text).overlay { Touch(label: "\(name), \(detail)", tip: media?.path ?? name, ids: { on ? [id] + store.picked.subtracting([id]) : [id] }, pick: { pick(id) }, keep: on, open: open, menu: menu) }
            .task(id: media?.path) { if let media { image = await Media.thumbnail(media, at: min(2, media.duration / 3), height: 160) } }
    }
    private func open() { if let media { UI.shared.source.load(media); UI.shared.showSource = true } }
    private func menu() -> NSMenu { let m = NSMenu(); if !on { pick(id) }
        m.addItem(Item("Insert at Playhead") { store.picked = [id]; UI.shared.showSource = false; UI.shared.place(insert: true) }); if store.picked.count > 1 { m.addItem(Item("Make Multicam…") { UI.shared.sheet = .multicam }) }
        if let media, !cam { if media.hasAudio { m.addItem(Item(media.words == nil ? "Transcribe" : "Transcribe Again") { store.transcribe(id) }) }; m.addItem(Item("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: media.path)]) }); m.addItem(Item("Relink…") { let p = NSOpenPanel(); if p.runModal() == .OK, let u = p.url { Task { do { try await store.relink(id, to: u) } catch { store.notice = error.localizedDescription } } } }) }
        m.addItem(.separator()); m.addItem(Item("Remove from Project") { store.removeMedia(on ? store.picked : [id]) }); return m }
}

/// Mouse handling for a card in the bin: click, double-click, right-click, and dragging one or several to the timeline.
private struct Touch: NSViewRepresentable { let label, tip: String, ids: () -> [UUID], pick: () -> Void, keep: Bool, open: () -> Void, menu: () -> NSMenu
    final class V: NSView, NSDraggingSource { var t: Touch?; private var down: NSEvent?, late = false
        override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
        // A click on one of several selected cards waits for mouse-up, so the whole selection can be dragged.
        override func mouseDown(with e: NSEvent) { down = e; late = t?.keep == true; if !late || !e.modifierFlags.intersection([.command, .shift]).isEmpty { late = false; t?.pick() }; if e.clickCount == 2 { t?.open() } }
        override func mouseUp(with e: NSEvent) { if late, down != nil { t?.pick() }; down = nil }
        override func mouseDragged(with e: NSEvent) { guard let d = down, let t, hypot(e.locationInWindow.x - d.locationInWindow.x, e.locationInWindow.y - d.locationInWindow.y) > 4 else { return }; down = nil
            let i = NSDraggingItem(pasteboardWriter: "housecut:\(t.ids().map(\.uuidString).joined(separator: ","))" as NSString); let p = convert(e.locationInWindow, from: nil), img = window.flatMap { w in w.contentView.flatMap { c in let r = convert(bounds, to: c); return c.bitmapImageRepForCachingDisplay(in: r).map { b in c.cacheDisplay(in: r, to: b); let o = NSImage(size: r.size); o.addRepresentation(b); return o } } }
            i.setDraggingFrame(CGRect(x: p.x - bounds.width * 0.35, y: p.y - bounds.height * 0.35, width: bounds.width * 0.7, height: bounds.height * 0.7), contents: img); beginDraggingSession(with: [i], event: d, source: self) }
        func draggingSession(_ s: NSDraggingSession, sourceOperationMaskFor c: NSDraggingContext) -> NSDragOperation { c == .withinApplication ? .copy : [] }
        override func menu(for e: NSEvent) -> NSMenu? { t?.menu() }
        override func isAccessibilityElement() -> Bool { true }; override func accessibilityRole() -> NSAccessibility.Role? { .button }; override func accessibilityLabel() -> String? { t?.label }; override func accessibilityPerformPress() -> Bool { t?.pick(); return true }; override func accessibilityPerformShowMenu() -> Bool { guard let m = t?.menu() else { return false }; m.popUp(positioning: nil, at: .zero, in: self); return true }
    }
    func makeNSView(context: Context) -> V { V() }; func updateNSView(_ v: V, context: Context) { v.t = self; v.toolTip = tip }
}

// MARK: Clip settings

struct InspectorPanel: View { @EnvironmentObject var store: Store; @ObservedObject var ui = UI.shared
    private var ids: Set<UUID> { store.line.linked(store.selection) }
    private func split(_ l: Lane) -> [Clip] { let t = l == .video ? store.line.video : store.line.audio; return t.flatMap(\.clips).filter { ids.contains($0.id) } }
    private func bind<T: Equatable>(_ c: [Clip], _ k: WritableKeyPath<Clip, T>, _ n: String) -> Binding<T> { let s = Set(c.map(\.id)), v = c[0][keyPath: k]; return Binding { c.first?[keyPath: k] ?? v } set: { x in store.set(s, n, merge: "\(n)\(c[0].id)") { $0[keyPath: k] = x } } }
    var body: some View { let v = split(.video), a = split(.audio); let end = store.endMerge
        if v.isEmpty && a.isEmpty { Hint(icon: "slider.horizontal.3", title: "Nothing selected", text: "Click a clip on the timeline to change its size, sound, speed and masks.") }
        else { ScrollView { VStack(spacing: 0) {
            if let t = v.first?.title { TitleEditor(id: v[0].id, title: t) }
            if let c = v.first { Section_(title: "Picture") {
                Dial(name: "Scale", value: bind(v, \.scale, "Scale"), range: 0.05...4, reset: 1, unit: "%", done: end); Dial(name: "Left to right", value: bind(v, \.x, "Position"), range: -1...1, digits: 1, done: end); Dial(name: "Up and down", value: bind(v, \.y, "Position"), range: -1...1, digits: 1, done: end); Dial(name: "Rotation", value: bind(v, \.rotation, "Rotation"), range: -180...180, scale: 1, unit: "°", digits: 1, done: end); Dial(name: "Opacity", value: bind(v, \.opacity, "Opacity"), range: 0...1, reset: 1, unit: "%", done: end)
                if c.title == nil { HStack { Toggle("Fill the frame", isOn: bind(v, \.fill, "Fill")); Toggle("Mirror", isOn: bind(v, \.flip, "Mirror")) }.toggleStyle(.checkbox).font(.system(size: 12))
                    if c.reframe != nil { HStack { Text("Following the speaker").font(.system(size: 12)).foregroundStyle(Theme.soft); Spacer(); Button("Stop following") { store.set(Set(v.map(\.id)), "Stop following") { $0.reframe = nil; $0.fill = true } }.buttonStyle(Soft()) } }
                    DisclosureGroup("Crop") { VStack(spacing: 8) { Dial(name: "Left", value: bind(v, \.cropLeft, "Crop"), range: 0...0.9, unit: "%", done: end); Dial(name: "Right", value: bind(v, \.cropRight, "Crop"), range: 0...0.9, unit: "%", done: end); Dial(name: "Top", value: bind(v, \.cropTop, "Crop"), range: 0...0.9, unit: "%", done: end); Dial(name: "Bottom", value: bind(v, \.cropBottom, "Crop"), range: 0...0.9, unit: "%", done: end) }.padding(.top, 6) }.font(.system(size: 12)) } }
                MoveEditor(clips: v)
                if c.title == nil, store.project.source(c)?.media.kind == .video { MaskEditor(clips: v) } }
            if let c = a.first { VoiceEditor(clip: c, ids: ids)
                Section_(title: "Sound") { Dial(name: "Volume", value: bind(a, \.gain, "Volume"), range: -48...24, scale: 1, unit: " dB", digits: 1, done: end); Dial(name: "Pan", value: bind(a, \.pan, "Pan"), done: end); Picker("Channels", selection: bind(a, \.channelMode, "Channels")) { ForEach(ChannelMode.allCases, id: \.self) { Text($0.title).tag($0) } }.font(.system(size: 12)).controlSize(.small).help("Use Left or Right when the microphone is only on one side of the camera") } }
            let all = v + a; Section_(title: "Timing") { Dial(name: "Fade in", value: bind(all, \.fadeIn, "Fade"), range: 0...min(10, all[0].duration), scale: 1, unit: " s", digits: 2, done: end); Dial(name: "Fade out", value: bind(all, \.fadeOut, "Fade"), range: 0...min(10, all[0].duration), scale: 1, unit: " s", digits: 2, done: end); Dial(name: "Dissolve", value: bind(all, \.dissolve, "Dissolve"), range: 0...min(5, all[0].duration), scale: 1, unit: " s", digits: 2, done: end)
                if all[0].title == nil { Text("Speed").font(.system(size: 11.5)).foregroundStyle(Theme.soft).frame(maxWidth: .infinity, alignment: .leading); HStack(spacing: 4) { ForEach([0.5, 1, 1.25, 1.5, 2], id: \.self) { s in Button(String(format: "%g", s)) { store.editLine("Speed") { $0.setSpeed(ids, s) } }.buttonStyle(Soft(on: !all[0].ramped && abs(all[0].speed - s) < 0.001, wide: true)) } }; if store.project.source(all[0])?.media.kind != .image { RampEditor(clip: all[0], ids: ids) } } }
        } } } }
}
private struct TitleEditor: View { let id: UUID, title: TitleSettings; @EnvironmentObject var store: Store
    private func b<T>(_ k: WritableKeyPath<TitleSettings, T>) -> Binding<T> { Binding { store.line.find(id)?.clip.title?[keyPath: k] ?? title[keyPath: k] } set: { v in store.set([id], "Edit title", merge: "title\(id)") { $0.title?[keyPath: k] = v; $0.name = $0.title?.text.components(separatedBy: .newlines).first ?? "Title" } } }
    /// Shows the time House Cut picked until one is set. Double-clicking the name goes back to that.
    private func time(_ k: WritableKeyPath<TitleSettings, Double>, _ m: KeyPath<TitleSettings, TextMove>, _ out: Bool) -> Binding<Double> { Binding { let c = store.line.find(id)?.clip, t = c?.title ?? title; return t.time(t[keyPath: m], set: t[keyPath: k], in: c?.duration ?? 5, leaving: out) } set: { b(k).wrappedValue = $0 } }
    private func color(_ k: WritableKeyPath<TitleSettings, RGB>) -> Binding<Color> { Binding { let c = b(k).wrappedValue; return Color(.sRGB, red: c.r, green: c.g, blue: c.b) } set: { let n = NSColor($0).usingColorSpace(.sRGB) ?? .white; b(k).wrappedValue = RGB(n.redComponent, n.greenComponent, n.blueComponent) } }
    var body: some View { Section_(title: "Title") {
        TextField("Text", text: b(\.text), axis: .vertical).lineLimit(1...4).textFieldStyle(.roundedBorder); TextField("Second line", text: b(\.subtitle)).textFieldStyle(.roundedBorder)
        Picker("Style", selection: b(\.style)) { ForEach(TitleStyle.allCases, id: \.self) { Text($0.title).tag($0) } }; Picker("Font", selection: b(\.font)) { ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { Text($0).tag($0) } }; Dial(name: "Size", value: b(\.size), range: 0.02...0.3, reset: 0.08, digits: 1, done: store.endMerge)
        HStack { Toggle("Bold", isOn: b(\.bold)).toggleStyle(.checkbox); Spacer(); if title.style != .lowerThird { Picker("", selection: b(\.align)) { Image(systemName: "text.alignleft").tag(-1); Image(systemName: "text.aligncenter").tag(0); Image(systemName: "text.alignright").tag(1) }.pickerStyle(.segmented).labelsHidden().fixedSize() } }
        HStack { ColorPicker("Text", selection: color(\.color), supportsOpacity: false); if title.style != .plain { ColorPicker("Bar", selection: color(\.barColor), supportsOpacity: false) } }
        Picker("Animate in", selection: b(\.enter)) { ForEach(TextMove.allCases, id: \.self) { Text($0.title).tag($0) } }; if title.enter != .none { Dial(name: "Time in", value: time(\.enterTime, \.enter, false), range: 0.1...4, reset: 0, scale: 1, unit: " s", digits: 1, done: store.endMerge) }
        Picker("Animate out", selection: b(\.exit)) { ForEach(TextMove.allCases, id: \.self) { Text($0.title).tag($0) } }; if title.exit != .none { Dial(name: "Time out", value: time(\.exitTime, \.exit, true), range: 0.1...4, reset: 0, scale: 1, unit: " s", digits: 1, done: store.endMerge) }
    }.font(.system(size: 12)).controlSize(.small) }
}
private struct MoveEditor: View { let clips: [Clip]; @EnvironmentObject var store: Store
    private var ids: Set<UUID> { Set(clips.map(\.id)) }
    private func b(_ k: WritableKeyPath<Motion, Double>) -> Binding<Double> { let d = clips[0].motion?[keyPath: k] ?? 0; return Binding { clips.first?.motion?[keyPath: k] ?? d } set: { v in store.set(ids, "Movement", merge: "move\(clips[0].id)") { $0.motion?[keyPath: k] = v } } }
    private func framing(_ n: String, _ k: WritableKeyPath<Motion, Framing>) -> some View { VStack(spacing: 8) {
        Dial(name: "\(n) size", value: b(k.appending(path: \.scale)), range: 0.5...3, reset: 1, unit: "%", done: store.endMerge); Dial(name: "Left to right", value: b(k.appending(path: \.x)), range: -1...1, digits: 1, done: store.endMerge); Dial(name: "Up and down", value: b(k.appending(path: \.y)), range: -1...1, digits: 1, done: store.endMerge) } }
    var body: some View { Section_(title: "Movement") {
        HStack { Menu(clips[0].motion == nil ? "Add a slow move" : "Change move") { ForEach(Motion.Preset.allCases, id: \.self) { p in Button(p.title) { store.set(ids, p.title) { $0.motion = p.motion } } } }.fixedSize(); Spacer(); if clips[0].motion != nil { Button("Remove") { store.set(ids, "Remove movement") { $0.motion = nil } }.buttonStyle(Soft()) } }
        if clips[0].motion != nil { framing("Start", \.from); framing("End", \.to)
            Picker("Pace", selection: Binding { clips.first?.motion?.ease ?? .steady } set: { e in store.set(ids, "Movement") { $0.motion?.ease = e } }) { ForEach(Ease.allCases, id: \.self) { Text($0.title).tag($0) } } }
        else { Text("Zoom or drift gently across the whole clip.").font(.system(size: 11.5)).foregroundStyle(Theme.soft) }
    }.font(.system(size: 12)).controlSize(.small) }
}
private struct RampEditor: View { let clip: Clip, ids: Set<UUID>; @EnvironmentObject var store: Store
    private var points: [(Double, Double)] { (clip.ramp ?? []).map { (clip.start + clip.local(of: $0.t), $0.speed) } }
    private func put(_ r: [RampPoint], _ merge: String = "") { store.editLine("Speed ramp", merge: merge) { $0.retime(ids) { $0.speed = 1; $0.ramp = r.isEmpty ? nil : r } } }
    var body: some View { VStack(alignment: .leading, spacing: 8) {
        HStack { Menu(clip.ramped ? "Change ramp" : "Add a speed ramp") { ForEach(RampPreset.allCases, id: \.self) { p in Button(p.title) { store.editLine(p.title) { $0.setRamp(ids, p.points(clip, at: store.time)) } } } }.fixedSize(); Spacer(); if clip.ramped { Button("Remove") { put([]) }.buttonStyle(Soft()) } }
        if clip.ramped { let r = clip.ramp!
            ForEach(Array(r.enumerated()), id: \.offset) { i, p in HStack(spacing: 4) {
                Dial(name: Time.code(clip.start + clip.local(of: p.t), fps: store.line.fps), value: Binding { store.line.find(clip.id)?.clip.ramp.flatMap { $0.indices.contains(i) ? $0[i].speed : nil } ?? p.speed } set: { v in var n = store.line.find(clip.id)?.clip.ramp ?? r; guard n.indices.contains(i) else { return }; n[i].speed = v; put(n, "ramp\(clip.id)\(i)") }, range: 0.1...4, reset: 1, scale: 1, unit: "×", digits: 2, done: store.endMerge)
                IconButton(icon: "minus.circle", help: "Remove this point", size: 11) { var n = r; n.remove(at: i); put(n) }.disabled(r.count < 3) } }
            Button("Add a point at the playhead") { let l = store.time - clip.start; var n = r; n.append(RampPoint(t: clip.source(at: l), speed: clip.speed(at: l))); put(n.sorted { $0.t < $1.t }) }.buttonStyle(Soft()).disabled(store.time <= clip.start || store.time >= clip.end)
            if let m = store.project.source(clip)?.media, m.kind == .video, m.fps * clip.slowest < store.line.fps * 0.75 { Text("This was shot at \(Int(m.fps.rounded())) frames a second, so the slowest part repeats frames. 60 or more slows down smoothly.").font(.system(size: 11.5)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true) }
        }
    }.font(.system(size: 12)).controlSize(.small) }
}
private struct MaskEditor: View { let clips: [Clip]; @EnvironmentObject var store: Store; @ObservedObject var ui = UI.shared
    private func b<T>(_ k: WritableKeyPath<MaskSettings, T>, _ d: T) -> Binding<T> { Binding { clips.first?.mask?[keyPath: k] ?? d } set: { v in store.set(Set(clips.map(\.id)), "Mask", merge: "mask\(clips[0].id)") { $0.mask?[keyPath: k] = v } } }
    var body: some View { Section_(title: "Object mask") {
        if let m = clips[0].mask {
            Picker("Effect", selection: b(\.effect, .none)) { ForEach(MaskEffect.allCases, id: \.self) { Text($0.title).tag($0) } }.font(.system(size: 12)).controlSize(.small)
            if m.effect != .cutout && m.effect != .none { Dial(name: "Amount", value: b(\.amount, 0.5), range: 0...1, reset: 0.5, done: store.endMerge) }; Dial(name: "Soft edge", value: b(\.feather, 0.1), range: 0...1, reset: 0.1, done: store.endMerge); Dial(name: "Grow", value: b(\.grow, 0), done: store.endMerge); Toggle("Swap subject and background", isOn: b(\.invert, false)).toggleStyle(.checkbox).font(.system(size: 12))
            if let off = store.project.source(clips[0])?.offset, clips[0].inPoint + off < m.from - 0.05 || clips[0].outPoint + off > m.to + 0.05 { Text("This clip is now longer than its mask. Pick the subject again to cover all of it.").font(.system(size: 11.5)).foregroundStyle(Theme.warn) }
            HStack { Button("Pick again") { ui.startMask() }.buttonStyle(Soft()); Button("Remove") { store.set(Set(clips.map(\.id)), "Remove mask") { $0.mask = nil } }.buttonStyle(Soft()) }
        } else { Text("Follow a person or object through the shot, then blur, dim or cut out what's behind it.").font(.system(size: 11.5)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true); HStack { Button("Pick in the viewer") { ui.startMask() }.buttonStyle(Soft()); Button("All people") { store.mask(clips[0].id, point: nil, at: store.time) }.buttonStyle(Soft()) } }
    } }
}
private struct VoiceEditor: View { let clip: Clip, ids: Set<UUID>; @EnvironmentObject var store: Store; @State private var amount = 100.0
    var body: some View { Section_(title: "Voice") {
        HStack { ForEach(VoiceMode.allCases, id: \.self) { m in Button(m.title) { store.voice(ids, clip.voice?.mode == m ? nil : VoiceSettings(mode: m, amount: amount)) }.buttonStyle(Soft(on: clip.voice?.mode == m, wide: true)) } }
        Text(clip.voice?.mode == .isolate ? "Removes everything except the voice and leaves its level alone." : "Removes noise and room echo, then evens out the tone and level.").font(.system(size: 11.5)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
        if clip.voice != nil { Dial(name: "Amount", value: $amount, range: 10...100, reset: 100, scale: 1, unit: "%") { if let v = clip.voice, v.amount != amount.rounded() { store.voice(ids, VoiceSettings(mode: v.mode, amount: amount.rounded())) } } }
    }.onChange(of: clip.id, initial: true) { amount = clip.voice?.amount ?? 100 } }
}

// MARK: Colour

struct ColorPanel: View { @EnvironmentObject var store: Store; @ObservedObject var ui = UI.shared; @State private var copied: ColorSettings?
    private var clips: [Clip] { let i = ui.picture; return store.line.video.flatMap(\.clips).filter { i.contains($0.id) && $0.title == nil } }
    private func b<T>(_ k: WritableKeyPath<ColorSettings, T>) -> Binding<T> { let ids = Set(clips.map(\.id)), d = clips[0].color[keyPath: k]; return Binding { clips.first?.color[keyPath: k] ?? d } set: { v in store.set(ids, "Color", merge: "color\(clips.first?.id.uuidString ?? "")") { $0.color[keyPath: k] = v } } }
    var body: some View { if clips.isEmpty { Hint(icon: "camera.filters", title: "No video selected", text: "Select a clip to correct its color. Select several to change them together.") } else { let end = store.endMerge, ids = Set(clips.map(\.id)); ScrollView { VStack(spacing: 0) {
        HStack(spacing: 6) { Button("Auto") { ui.run(.autoColor) }.buttonStyle(Soft()).help("Balance exposure and white from the picture"); Button("Copy") { copied = clips[0].color }.buttonStyle(Soft()); Button("Paste") { if let c = copied { store.set(ids, "Paste color") { $0.color = c } } }.buttonStyle(Soft()).disabled(copied == nil); Spacer(); Toggle("On", isOn: b(\.enabled)).toggleStyle(.switch).controlSize(.mini).labelsHidden().help("Turn color correction on or off"); Button("Reset") { store.set(ids, "Reset color") { $0.color = ColorSettings() } }.buttonStyle(Soft()) }.padding(12)
        if clips.contains(where: { $0.mask != nil }) { Picker("Apply to", selection: b(\.target)) { Text("Everything").tag(ColorTarget.everything); Text("Subject").tag(ColorTarget.subject); Text("Background").tag(ColorTarget.background) }.pickerStyle(.segmented).padding(.horizontal, 12).padding(.bottom, 10).font(.system(size: 12)) }
        Section_(title: "Light") { Dial(name: "Exposure", value: b(\.exposure), range: -3...3, scale: 1, digits: 2, done: end); Dial(name: "Contrast", value: b(\.contrast), done: end); Dial(name: "Highlights", value: b(\.highlights), done: end); Dial(name: "Shadows", value: b(\.shadows), done: end) }
        Section_(title: "Balance") { Dial(name: "Temperature", value: b(\.temperature), done: end); Dial(name: "Tint", value: b(\.tint), done: end); Dial(name: "Saturation", value: b(\.saturation), done: end); Dial(name: "Vibrance", value: b(\.vibrance), done: end) }
        Section_(title: "Wheels") { HStack(alignment: .top, spacing: 10) { Wheel(name: "Shadows", color: b(\.lift), level: b(\.liftLevel), done: end); Wheel(name: "Midtones", color: b(\.gamma), level: b(\.gammaLevel), done: end); Wheel(name: "Highlights", color: b(\.gain), level: b(\.gainLevel), done: end) } }
        Section_(title: "Look file") { HStack { Text(clips[0].color.lut.isEmpty ? "None" : (clips[0].color.lut as NSString).lastPathComponent).font(.system(size: 12)).foregroundStyle(Theme.soft).lineLimit(1); Spacer(); if !clips[0].color.lut.isEmpty { Button("Remove") { b(\.lut).wrappedValue = ""; end() }.buttonStyle(Soft()) }; Button("Load .cube…") { let p = NSOpenPanel(); p.allowedContentTypes = [.init(filenameExtension: "cube")!]; if p.runModal() == .OK, let u = p.url { if Grade.cube(u.path) != nil { b(\.lut).wrappedValue = u.path; end() } else { store.notice = "\(u.lastPathComponent) isn't a 3D LUT House Cut can read." } } }.buttonStyle(Soft()) }; if !clips[0].color.lut.isEmpty { Dial(name: "Strength", value: b(\.lutAmount), range: 0...1, reset: 1, done: end) } }
    } } } }
}
private struct Wheel: View { let name: String; @Binding var color: RGB; @Binding var level: Double; let done: () -> Void
    private var puck: CGPoint { let x = color.r - (color.g + color.b) / 2, y = (color.g - color.b) * 0.866; return CGPoint(x: x, y: y) }
    var body: some View { VStack(spacing: 6) {
        GeometryReader { g in let r = min(g.size.width, g.size.height) / 2, c = CGPoint(x: g.size.width / 2, y: r)
            Circle().fill(AngularGradient(colors: [Color.red, .yellow, .green, .cyan, .blue, .purple, .red].map { $0.opacity(0.55) }, center: .center)).overlay(Circle().fill(RadialGradient(colors: [Theme.panel, Theme.panel.opacity(0.35)], center: .center, startRadius: 0, endRadius: r))).overlay(Circle().strokeBorder(Theme.line)).frame(width: r * 2, height: r * 2).position(c)
            Circle().fill(.white).frame(width: 9, height: 9).shadow(radius: 2).position(x: c.x + puck.x * r / 1.5, y: c.y + puck.y * r / 1.5)
            Color.clear.contentShape(.circle).gesture(DragGesture(minimumDistance: 0).onChanged { v in var x = (v.location.x - c.x) / r, y = (v.location.y - c.y) / r; let d = hypot(x, y); if d > 1 { x /= d; y /= d }; color = RGB(x, -x / 2 + y * 0.866, -x / 2 - y * 0.866) }.onEnded { _ in done() }).onTapGesture(count: 2) { color = RGB(); level = 0; done() }
        }.aspectRatio(1, contentMode: .fit).accessibilityLabel("\(name) color wheel").help("Drag to tint. Double-click to reset.")
        Slider(value: $level, in: -1...1) { if !$0 { done() } }.controlSize(.mini).tint(Theme.base).accessibilityLabel("\(name) level"); Text(name).font(.system(size: 11)).foregroundStyle(Theme.soft)
    }.frame(maxWidth: .infinity) }
}

// MARK: Mixer, cameras, scopes

struct MixerPanel: View { @EnvironmentObject var store: Store
    var body: some View { ScrollView(.horizontal) { HStack(alignment: .top, spacing: 8) { ForEach(Array(store.line.audio.enumerated()), id: \.element.id) { i, t in Strip(index: i, track: t) } }.padding(10) } }
}
@MainActor private final class Fall { var l: Float = -60, r: Float = -60; func step(_ p: (Float, Float)) -> (Float, Float) { func f(_ o: Float, _ n: Float) -> Float { max(20 * log10(max(n, 1e-5)), o - 1.4, -60) }; l = f(l, p.0); r = f(r, p.1); return (l, r) } }
private struct Strip: View { let index: Int, track: Track; @EnvironmentObject var store: Store
    private func set(_ n: String, merge: String = "", _ f: @escaping (inout Track) -> Void) { store.editLine(n, merge: merge) { if $0.audio.indices.contains(index) { f(&$0.audio[index]) } } }
    var body: some View { VStack(spacing: 6) {
        Text(track.name).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        HStack(spacing: 5) { VSlider(value: Binding { track.gain } set: { g in set("Track level", merge: "gain\(index)") { $0.gain = g } }, done: store.endMerge); Meters(index: index, player: store.player) }.frame(maxHeight: .infinity)
        Text(String(format: "%.1f", track.gain)).font(.system(size: 11).monospacedDigit()).foregroundStyle(Theme.soft)
        HStack(spacing: 4) { Button("M") { set("Mute") { $0.muted.toggle() } }.buttonStyle(Soft(on: track.muted)).accessibilityLabel("Mute \(track.name)"); Button("S") { set("Solo") { $0.solo.toggle() } }.buttonStyle(Soft(on: track.solo)).accessibilityLabel("Solo \(track.name)") }
    }.frame(width: 76).padding(.vertical, 8).background(Theme.raised.opacity(0.6), in: .rect(cornerRadius: 7)) }
}
/// Redraws only while something plays, plus long enough afterwards for the bars to fall.
private struct Meters: View { let index: Int; @ObservedObject var player: Player; @State private var fall = Fall(); @State private var live = false
    var body: some View { TimelineView(.animation(minimumInterval: 1 / 24, paused: !live)) { _ in let v = fall.step(player.meter(index)); HStack(spacing: 2) { Meter(db: v.0); Meter(db: v.1) } }.task(id: player.playing) { if player.playing { live = true } else if live { try? await Task.sleep(for: .seconds(2)); if !Task.isCancelled { live = false } } } }
}
private struct Meter: View { let db: Float
    var body: some View { GeometryReader { g in ZStack(alignment: .bottom) { Rectangle().fill(Theme.ground); Rectangle().fill(LinearGradient(stops: [.init(color: Theme.shade, location: 0), .init(color: Theme.base, location: 0.6), .init(color: Theme.tint, location: 0.85), .init(color: Color(hex: 0xFF6B5E), location: 0.98)], startPoint: .bottom, endPoint: .top)).mask(alignment: .bottom) { Rectangle().frame(height: g.size.height * CGFloat((db + 60) / 60)) } } }.frame(width: 6).clipShape(.rect(cornerRadius: 2)) }
}
private struct VSlider: View { @Binding var value: Double; let done: () -> Void; private let lo = -60.0, hi = 12.0
    var body: some View { GeometryReader { g in let h = g.size.height - 22, f = pow((value - lo) / (hi - lo), 2); ZStack(alignment: .top) { Capsule().fill(Theme.ground).frame(width: 4); RoundedRectangle(cornerRadius: 3).fill(Theme.tone).overlay(Rectangle().fill(.white).frame(height: 1)).frame(width: 22, height: 22).offset(y: h * (1 - f)) }.frame(maxWidth: .infinity).contentShape(.rect).gesture(DragGesture(minimumDistance: 0).onChanged { v in let p = min(max(1 - (v.location.y - 11) / max(1, h), 0), 1); value = ((lo + (hi - lo) * sqrt(p)) * 10).rounded() / 10 }.onEnded { _ in done() }).onTapGesture(count: 2) { value = 0; done() } }.frame(width: 28).accessibilityElement().accessibilityLabel("Track level").accessibilityValue("\(value) decibels").accessibilityAdjustableAction { value = min(hi, max(lo, value + ($0 == .increment ? 1 : -1))); done() } }
}
struct CamerasPanel: View { @EnvironmentObject var store: Store; @ObservedObject var ui = UI.shared; @ObservedObject var player = UI.shared.store.player
    var body: some View { let c = store.line.video.flatMap(\.clips).last { $0.multicamID != nil && $0.start <= player.time && $0.end > player.time }, m = store.project.multicam(c?.multicamID); VStack(alignment: .leading, spacing: 10) {
        Toggle("Show all cameras in the viewer", isOn: $store.multicamMode).toggleStyle(.switch).controlSize(.small).font(.system(size: 12))
        if let c, let m { Text(player.playing ? "Press a number to cut." : "Press play, then a number to cut live. While stopped, a number changes this clip's camera.").font(.system(size: 11.5)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(m.angles.enumerated()), id: \.offset) { i, a in if store.project.item(a.mediaID)?.hasVideo == true { Button { store.camera(i) } label: { HStack { Text("\(i + 1)").font(.system(size: 15, weight: .bold)).frame(width: 22); Text(a.name).lineLimit(1); Spacer() } }.buttonStyle(Soft(on: (store.liveAngle ?? c.angle) == i, wide: true)) } }
            Text("Sound: \(m.angles.indices.contains(m.audioAngle) ? m.angles[m.audioAngle].name : "none")").font(.system(size: 11.5)).foregroundStyle(Theme.soft)
        } else { Hint(icon: "rectangle.split.2x2", title: "No multicam here", text: "Select your camera files in the media bin and choose Make multicam. House Cut lines them up by their sound."); Button("Make multicam from selected media") { ui.run(.multicam) }.buttonStyle(Soft(wide: true)).disabled(store.picked.count < 2) }; Spacer(minLength: 0) }.padding(12) }
}
struct ScopesPanel: View { @State private var image: CGImage?; @AppStorage("scope") private var kind = 0
    var body: some View { VStack(spacing: 6) { Picker("", selection: $kind) { Text("Waveform").tag(0); Text("RGB").tag(1); Text("Vectorscope").tag(2) }.pickerStyle(.segmented).labelsHidden().controlSize(.small); ZStack { Theme.ground; if let image { if kind == 2 { Image(decorative: image, scale: 1).resizable().interpolation(.medium).scaledToFit() } else { Image(decorative: image, scale: 1).resizable().interpolation(.medium) } }; if kind == 2 { Circle().strokeBorder(Theme.line) } else { VStack { ForEach(0..<5) { i in Theme.line.frame(height: 0.5); if i < 4 { Spacer() } } } } }.clipShape(.rect(cornerRadius: 5)) }.padding(10).onAppear { start() }.onChange(of: kind) { start() }.onDisappear { Look.onScope = nil } }
    private func start() { let k = kind; Look.onScope = { px, w, h in let i = Self.plot(px, w, h, k); DispatchQueue.main.async { image = i } }; UI.shared.store.refresh() }
    nonisolated static func plot(_ px: [UInt8], _ w: Int, _ h: Int, _ kind: Int) -> CGImage? {
        let W = 256, H = kind == 2 ? 256 : 160; var a = [Float](repeating: 0, count: W * H * 3)
        for y in 0..<h { for x in 0..<w { let i = (y * w + x) * 4, r = Float(px[i]) / 255, g = Float(px[i + 1]) / 255, b = Float(px[i + 2]) / 255, l = r * 0.2126 + g * 0.7152 + b * 0.0722; func add(_ X: Int, _ Y: Int, _ c: (Float, Float, Float)) { guard X >= 0, X < W, Y >= 0, Y < H else { return }; let k = (Y * W + X) * 3; a[k] += c.0; a[k + 1] += c.1; a[k + 2] += c.2 }
            switch kind { case 0: add(x * W / w, Int((1 - l) * Float(H - 1)), (0.12, 0.09, 0.115)); case 1: let q = x * (W / 3) / w; add(q, Int((1 - r) * Float(H - 1)), (0.2, 0.04, 0.04)); add(q + W / 3, Int((1 - g) * Float(H - 1)), (0.04, 0.17, 0.05)); add(q + W * 2 / 3, Int((1 - b) * Float(H - 1)), (0.06, 0.09, 0.22)); default: add(128 + Int((b - l) / 1.8556 * 240), 128 - Int((r - l) / 1.5748 * 240), (0.06 + r * 0.1, 0.06 + g * 0.1, 0.06 + b * 0.1)) } } }
        var o = [UInt8](repeating: 255, count: W * H * 4); for i in 0..<(W * H) { for c in 0..<3 { o[i * 4 + c] = UInt8(min(255, 20 + a[i * 3 + c] * 200)) } }; return CGContext(data: &o, width: W, height: H, bitsPerComponent: 8, bytesPerRow: W * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)?.makeImage()
    }
}
