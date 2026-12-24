import SwiftUI
import Combine
import HouseCutKit

struct TimelineArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TimelineCanvas { let v = TimelineCanvas(UI.shared); UI.shared.timeline = v; return v }
    func updateNSView(_ v: TimelineCanvas, context: Context) {}
}

/// The timeline: ruler, track headers and clips, drawn by hand so long edits stay quick.
final class TimelineCanvas: NSView {
    private let ui: UI, head = CALayer(), cap = CAShapeLayer(); private var bag: Set<AnyCancellable> = []
    private var store: Store { ui.store }; private var line: Timeline { preview ?? store.line }
    private let side = 176.0, ruler = 26.0
    private(set) var pps = 40.0; private var left = 0.0, top = 0.0, preview: Timeline?, snapAt: Double?, box: CGRect?, ghost: (Double, Double, Int?, Int?)?
    var pickedGap: (Double, Double)? { didSet { needsDisplay = true } }
    private enum Grab { case none, scrub, move(CGPoint, Set<UUID>, Bool), trim(HouseCutKit.Edge, Set<UUID>, Double, Bool), fade(HouseCutKit.Edge, UUID), box(CGPoint, Set<UUID>), height(TrackRef, Double, Double), gain(TrackRef), marks }
    private var grab = Grab.none
    private var thumbs: [String: CGImage] = [:], asked: Set<String> = []

    init(_ ui: UI) {
        self.ui = ui; super.init(frame: .zero); wantsLayer = true; layer?.masksToBounds = true; layerContentsRedrawPolicy = .onSetNeedsDisplay
        head.backgroundColor = NSColor(hex: 0xCCADC7).cgColor; cap.fillColor = head.backgroundColor; cap.path = { let p = CGMutablePath(); p.addLines(between: [CGPoint(x: -6, y: 0), CGPoint(x: 6, y: 0), CGPoint(x: 6, y: 7), CGPoint(x: 0, y: 14), CGPoint(x: -6, y: 7)]); p.closeSubpath(); return p }(); for l in [head, cap] { l.zPosition = 10; layer?.addSublayer(l) }
        for p in [store.objectWillChange.map { _ in () }.eraseToAnyPublisher(), ui.objectWillChange.map { _ in () }.eraseToAnyPublisher()] { p.receive(on: RunLoop.main).sink { [weak self] in self?.refit(); self?.needsDisplay = true; self?.placeHead() }.store(in: &bag) }
        store.player.$time.receive(on: RunLoop.main).sink { [weak self] _ in self?.follow(); self?.placeHead() }.store(in: &bag)
        registerForDraggedTypes([.fileURL, .string]); setAccessibilityElement(true); setAccessibilityRole(.group); setAccessibilityLabel("Timeline")
    }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }; override var acceptsFirstResponder: Bool { true }; override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func setFrameSize(_ s: NSSize) { super.setFrameSize(s); needsDisplay = true; placeHead() }

    // MARK: Geometry

    private func x(_ t: Double) -> Double { side + (t - left) * pps }
    private func time(_ x: Double) -> Double { max(0, left + (x - side) / pps) }
    private var rows: [(TrackRef, CGRect)] {
        let l = line, vh = l.video.reduce(0) { $0 + $1.height }, ah = l.audio.reduce(0) { $0 + $1.height }, room = bounds.height - ruler, total = vh + ah + 4
        var y = ruler + (total < room ? min(room - total, max(0, room / 2 - vh)) : -min(top, total - room)), out: [(TrackRef, CGRect)] = []
        for i in l.video.indices.reversed() { out.append((TrackRef(.video, i), CGRect(x: 0, y: y, width: bounds.width, height: l.video[i].height))); y += l.video[i].height }; y += 4
        for i in l.audio.indices { out.append((TrackRef(.audio, i), CGRect(x: 0, y: y, width: bounds.width, height: l.audio[i].height))); y += l.audio[i].height }; return out
    }
    private func row(_ y: Double) -> TrackRef? { rows.first { $0.1.minY <= y && $0.1.maxY > y }?.0 }
    private func rect(_ c: Clip, _ r: CGRect) -> CGRect { CGRect(x: x(c.start), y: r.minY + 1, width: max(1, c.duration * pps), height: r.height - 2) }
    private func hit(_ p: CGPoint) -> (TrackRef, Clip, CGRect)? { guard p.x > side, p.y > ruler else { return nil }; for (r, b) in rows where b.contains(p) { for c in line[r].clips.reversed() { let q = rect(c, b); if q.insetBy(dx: -1, dy: 0).contains(p) { return (r, c, q) } } }; return nil }
    private func placeHead() { CATransaction.begin(); CATransaction.setDisableActions(true); let p = x(store.player.time); head.frame = CGRect(x: p - 0.75, y: 0, width: 1.5, height: bounds.height); cap.position = CGPoint(x: p, y: 0); for l in [head, cap] { l.isHidden = p < side - 1 || p > bounds.width }; CATransaction.commit() }
    private func follow() { guard store.player.playing else { return }; let p = x(store.player.time); if p > bounds.width - 30 || p < side { left = max(0, store.player.time - 0.5 / pps * 100); needsDisplay = true } }
    func zoom(_ k: Double, at p: Double? = nil) { let p = p ?? min(max(x(store.time), side), bounds.width), t = time(p); pps = min(2400, max(0.2, pps * k)); left = max(0, t - (p - side) / pps); needsDisplay = true; placeHead() }
    private var fitted: UUID?
    /// Shows a whole timeline the first time it has something on it.
    private func refit() { let l = store.line; if l.duration == 0 { if fitted == l.id { fitted = nil } } else if fitted != l.id, bounds.width > side { fitted = l.id; fit() } }
    func fit() { let d = max(5, store.line.duration); pps = min(400, max(0.2, (bounds.width - side - 40) / d)); left = 0; needsDisplay = true; placeHead() }
    private func snap(_ t: Double, except: Set<UUID> = []) -> Double {
        snapAt = nil; let l = store.line; guard store.snapping, !NSEvent.modifierFlags.contains(.command) else { return l.snap(t) }
        let all = l.refs.flatMap { l[$0].clips.filter { !except.contains($0.id) }.flatMap { [$0.start, $0.end] } } + [0, store.time] + l.markers.map(\.time) + [store.markIn, store.markOut].compactMap { $0 }
        if let n = all.min(by: { abs($0 - t) < abs($1 - t) }), abs(n - t) * pps < 9 { snapAt = n; return n }; return l.snap(t)
    }

    // MARK: Drawing

    private func label(_ s: String, _ p: CGRect, _ size: CGFloat = 11, _ c: NSColor = NSColor(hex: 0xEFE8EE), bold: Bool = false) { let st = NSMutableParagraphStyle(); st.lineBreakMode = .byTruncatingTail; (s as NSString).draw(with: p, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .medium), .foregroundColor: c, .paragraphStyle: st]) }
    override func draw(_ dirty: NSRect) {
        guard let g = NSGraphicsContext.current?.cgContext else { return }; let l = line, rows = rows; NSColor(hex: 0x141014).setFill(); bounds.fill()
        for (r, b) in rows { NSColor(hex: r.lane == .video ? 0x1B161B : 0x191519).setFill(); b.insetBy(dx: 0, dy: 0.5).fill() }
        g.saveGState(); g.clip(to: CGRect(x: side, y: ruler, width: bounds.width - side, height: bounds.height - ruler)); let sel = store.selection
        if let a = store.markIn ?? store.markOut.map({ _ in 0 }), let b = store.markOut ?? store.markIn.map({ _ in l.duration }) { NSColor(hex: 0xCCADC7, 0.1).setFill(); CGRect(x: x(a), y: ruler, width: (b - a) * pps, height: bounds.height).fill() }
        for (r, b) in rows { let t = l[r], dim = t.muted || (r.lane == .audio && l.audio.contains(where: \.solo) && !t.solo); for (i, c) in t.clips.enumerated() { let q = rect(c, b); if q.maxX < side || q.minX > bounds.width { continue }; clip(g, c, r, q, sel.contains(c.id), dim, prev: i > 0 ? t.clips[i - 1] : nil) }; if t.locked { NSColor(hex: 0x141014, 0.45).setFill(); b.fill() } }
        if let p = pickedGap { NSColor(hex: 0xB361A6, 0.25).setFill(); CGRect(x: x(p.0), y: ruler, width: (p.1 - p.0) * pps, height: bounds.height).fill() }
        if let h = ghost { NSColor(hex: 0xB361A6, 0.45).setFill(); for (r, b) in rows where (r.lane == .video ? h.2 : h.3) == r.index { CGRect(x: x(h.0), y: b.minY + 1, width: h.1 * pps, height: b.height - 2).fill() } }
        if let s = snapAt { NSColor(hex: 0xF0B35A).setFill(); CGRect(x: x(s) - 0.5, y: ruler, width: 1, height: bounds.height).fill() }
        if let q = box { NSColor(hex: 0xCCADC7, 0.15).setFill(); q.fill(using: .sourceOver); NSColor(hex: 0xCCADC7).setStroke(); NSBezierPath(rect: q).stroke() }
        if l.duration == 0 { let s = "Drag media here, or select it in the bin and press \(Keys.pretty(ui.keys[.insert] ?? ""))" as NSString, a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(hex: 0xB5A8B3)], z = s.size(withAttributes: a); s.draw(at: CGPoint(x: side + (bounds.width - side - z.width) / 2, y: ruler + (bounds.height - ruler - z.height) / 2), withAttributes: a) }
        g.restoreGState(); drawRuler(l); headers(rows, l)
    }
    private func clip(_ g: CGContext, _ c: Clip, _ r: TrackRef, _ q: CGRect, _ on: Bool, _ dim: Bool, prev: Clip?) {
        let vis = q.intersection(CGRect(x: side - 4, y: 0, width: bounds.width - side + 8, height: bounds.height)); guard !vis.isEmpty else { return }
        let path = NSBezierPath(roundedRect: q.insetBy(dx: 0.5, dy: 0), xRadius: min(4, q.width / 3), yRadius: min(4, q.width / 3)); g.saveGState(); if !c.enabled || dim { g.setAlpha(0.4) }
        let m = store.project.source(c); (c.title != nil ? NSColor(hex: 0x5E4A66) : r.lane == .video ? NSColor(hex: 0x77376D) : NSColor(hex: 0x4A3A49)).setFill(); path.fill(); g.saveGState(); path.addClip()
        if r.lane == .video, c.title == nil, let (item, off) = m, q.height > 26 { film(g, c, item, off, q, vis) }
        if r.lane == .audio, let (item, off) = m { wave(c, item, off, q, vis) }
        if c.fadeIn > 0 || c.fadeOut > 0 { NSColor(hex: 0x141014, 0.6).setFill(); let p = NSBezierPath(); if c.fadeIn > 0 { p.move(to: q.origin); p.line(to: CGPoint(x: q.minX + c.fadeIn * pps, y: q.minY)); p.line(to: CGPoint(x: q.minX, y: q.maxY)); p.close() }; if c.fadeOut > 0 { p.move(to: CGPoint(x: q.maxX, y: q.minY)); p.line(to: CGPoint(x: q.maxX - c.fadeOut * pps, y: q.minY)); p.line(to: CGPoint(x: q.maxX, y: q.maxY)); p.close() }; p.fill() }
        if c.ramped, q.height > 30 {   // the speed drawn as a line, normal speed in the middle
            let p = NSBezierPath(), top = q.minY + 18, h = q.height - 22; var u = max(vis.minX, q.minX); while u <= min(vis.maxX, q.maxX) { let v = log(c.speed(at: Double(u - q.minX) / pps)) / log(10), at = CGPoint(x: u, y: top + h * (0.5 - v / 2)); if p.isEmpty { p.move(to: at) } else { p.line(to: at) }; u += 2 }
            p.lineWidth = 3; NSColor(hex: 0x141014, 0.6).setStroke(); p.stroke(); p.lineWidth = 1.5; NSColor(hex: 0xF4DDF0).setStroke(); p.stroke()
        }
        if c.dissolve > 0 { NSColor(hex: 0xCCADC7, 0.55).setFill(); let p = NSBezierPath(); p.move(to: CGPoint(x: q.minX, y: q.maxY)); p.line(to: CGPoint(x: q.minX + c.dissolve * pps, y: q.minY)); p.line(to: CGPoint(x: q.minX + c.dissolve * pps, y: q.maxY)); p.close(); p.fill() }
        if q.width > 24 { let bar = CGRect(x: vis.minX, y: q.minY, width: vis.width, height: 15); NSColor(hex: 0x141014, 0.5).setFill(); bar.fill(using: .sourceOver); var n = c.name; if let k = store.project.multicam(c.multicamID), k.angles.indices.contains(c.angle) { n = "\(c.angle + 1)  \(k.angles[c.angle].name)" }; if c.ramped { n += "  Ramp" } else if c.speed != 1 { n += "  \(Int((c.speed * 100).rounded()))%" }; if c.voice != nil { n = "✦ " + n }; if c.mask != nil { n = "◐ " + n }; if c.motion != nil { n = "⤢ " + n }; if m == nil && c.title == nil || m?.media.online == false { n = "Missing: " + n }; label(n, bar.insetBy(dx: store.selection.contains(c.id) ? 13 : 5, dy: 0.5), 10.5) }
        g.restoreGState(); if m?.media.online == false { NSColor(hex: 0xF0B35A).setStroke(); path.lineWidth = 1; path.stroke() }; if on { NSColor(hex: 0xF4DDF0).setStroke(); path.lineWidth = 2; path.stroke() } else { NSColor(hex: 0x141014).setStroke(); path.lineWidth = 1; path.stroke() }
        if on, q.width > 40, !line[r].locked { NSColor(hex: 0xF4DDF0).setFill(); for e in [q.minX + max(c.fadeIn * pps, 6), q.maxX - max(c.fadeOut * pps, 6)] { NSBezierPath(ovalIn: CGRect(x: e - 4, y: q.minY + 1, width: 8, height: 8)).fill() } }; g.restoreGState()
    }
    private func film(_ g: CGContext, _ c: Clip, _ m: MediaItem, _ off: Double, _ q: CGRect, _ vis: CGRect) {
        let w = max(24, q.height * Double(max(1, m.width)) / Double(max(1, m.height))), step = m.kind == .image ? 1e9 : pow(2, max(-1, ceil(log2(w / pps * (c.ramped ? (c.outPoint - c.inPoint) / c.duration : c.speed))))); var k = floor((vis.minX - q.minX) / w)
        while q.minX + k * w < vis.maxX { let at = q.minX + k * w, t = c.source(at: k * w / pps) + off, b = m.kind == .image ? 0 : max(0, (t / step).rounded(.down) * step), key = "\(m.id)|\(b)"
            if let i = thumbs[key] { g.saveGState(); g.translateBy(x: at, y: q.maxY); g.scaleBy(x: 1, y: -1); g.setAlpha(0.8); g.draw(i, in: CGRect(x: 0, y: 0, width: w, height: q.height)); g.restoreGState() } else if !asked.contains(key), asked.count < 24 { asked.insert(key); Task { let i = await Media.thumbnail(m, at: b, height: 90); asked.remove(key); if thumbs.count > 1500 { thumbs.removeAll() }; if let i { thumbs[key] = i; needsDisplay = true } else { thumbs[key] = nil } } }; k += 1 }
    }
    private func wave(_ c: Clip, _ m: MediaItem, _ off: Double, _ q: CGRect, _ vis: CGRect) {
        guard let p = store.peaks[m.id], !p.isEmpty else { return }; let mid = q.minY + 15 + (q.height - 15) / 2, half = max(2, (q.height - 17) / 2), amp = pow(10, c.gain / 20); (c.voice == nil ? NSColor(hex: 0xCCADC7) : NSColor(hex: 0xE59AD8)).setFill(); var bars: [CGRect] = []; var px = vis.minX.rounded(.down)
        while px < vis.maxX { let a = (c.source(at: (px - q.minX) / pps) + off) * Media.peakRate, b = a + max(1, Media.peakRate / pps * c.speed(at: (px - q.minX) / pps)), i = max(0, Int(a)), j = min(p.count, Int(b.rounded(.up))); if i < j { var v = 0.0; for k in stride(from: i, to: j, by: max(1, (j - i) / 64)) { v = max(v, Double(p[k])) }; let s = v / 255, h = min(half, max(0.5, half * min(1, sqrt(s * s * amp)))); bars.append(CGRect(x: px, y: mid - h, width: 1, height: h * 2)) }; px += 1 }
        bars.fill()
    }
    private func drawRuler(_ l: Timeline) {
        NSColor(hex: 0x1D181D).setFill(); CGRect(x: 0, y: 0, width: bounds.width, height: ruler).fill(); let steps = [l.frame, l.frame * 5, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600], s = steps.first { $0 * pps >= 74 } ?? 3600; var t = (left / s).rounded(.down) * s
        while x(t) < bounds.width { let p = x(t); if p >= side - 1 { NSColor(hex: 0x6B5F6A).setFill(); CGRect(x: p, y: ruler - 8, width: 1, height: 8).fill(); label(s < 1 ? Time.code(t, fps: l.fps) : Time.short(t + 0.001), CGRect(x: p + 4, y: 5, width: 90, height: 14), 10, NSColor(hex: 0xB5A8B3)) }; for k in 1..<5 { let q = x(t + s * Double(k) / 5); if q > side { NSColor(hex: 0x4A404A).setFill(); CGRect(x: q, y: ruler - 4, width: 1, height: 4).fill() } }; t += s }
        NSColor(hex: 0xCCADC7).setFill(); for (m, d) in [(store.markIn, 1.0), (store.markOut, -1.0)] { if let m, x(m) >= side { CGRect(x: x(m) - (d < 0 ? 2 : 0), y: 4, width: 2, height: ruler - 4).fill(); CGRect(x: x(m) - (d < 0 ? 6 : 0), y: 4, width: 6, height: 2).fill() } }
        for m in l.markers where x(m.time) >= side { NSColor(hex: 0xF0B35A).setFill(); let p = NSBezierPath(); p.appendOval(in: CGRect(x: x(m.time) - 4, y: ruler - 10, width: 8, height: 8)); p.fill() }
        NSColor(hex: 0x1D181D).setFill(); CGRect(x: 0, y: 0, width: side, height: ruler).fill(); label(l.name, CGRect(x: 10, y: 6, width: side - 20, height: 14), 11, bold: true)
    }
    /// Header buttons, left to right after the target chip.
    private func buttons(_ r: TrackRef, _ b: CGRect) -> [(String, String, CGRect, Bool)] {
        let t = line[r], y = b.minY + (b.height < 44 ? (b.height - 18) / 2 : b.height - 24); var out: [(String, String, Bool)] = r.lane == .video ? [("eye", t.muted ? "eye.slash" : "eye", t.muted)] : [("mute", "M", t.muted), ("solo", "S", t.solo)]; out += [("lock", t.locked ? "lock.fill" : "lock.open", t.locked), ("ripple", "link", t.ripple)]
        let x0 = b.height < 44 ? side - Double(out.count) * 21 - 6 : 38; return out.enumerated().map { i, o in (o.0, o.1, CGRect(x: x0 + Double(i) * 21, y: y, width: 19, height: 18), o.2) }
    }
    private func chip(_ b: CGRect) -> CGRect { CGRect(x: 6, y: b.minY + 4, width: 26, height: min(22, b.height - 8)) }
    private func headers(_ rows: [(TrackRef, CGRect)], _ l: Timeline) {
        NSGraphicsContext.saveGraphicsState(); NSBezierPath(rect: CGRect(x: 0, y: ruler, width: side, height: bounds.height - ruler)).addClip(); NSColor(hex: 0x1D181D).setFill(); CGRect(x: 0, y: ruler, width: side, height: bounds.height).fill()
        for (r, b) in rows { let t = l[r]; NSColor(hex: 0x3A313A).setFill(); CGRect(x: 0, y: b.maxY - 1, width: side, height: 1).fill(); let on = (r.lane == .video ? store.patchVideo : store.patchAudio) == r.index, k = chip(b)
            (on ? NSColor(hex: 0xB361A6) : NSColor(hex: 0x2A232A)).setFill(); NSBezierPath(roundedRect: k, xRadius: 4, yRadius: 4).fill(); label(r.name, CGRect(x: k.minX + 5, y: k.midY - 7, width: 24, height: 14), 11, on ? .white : NSColor(hex: 0xB5A8B3), bold: true)
            if b.height >= 44 { label(t.name == r.name ? (r.lane == .video ? "Video \(r.index + 1)" : "Audio \(r.index + 1)") : t.name, CGRect(x: 40, y: b.minY + 6, width: side - 90, height: 15), 11.5); if r.lane == .audio { label(String(format: "%.1f dB", t.gain), CGRect(x: side - 52, y: b.minY + 7, width: 50, height: 14), 10, NSColor(hex: 0xB5A8B3)) } }
            for (id, icon, q, lit) in buttons(r, b) { if lit && id != "ripple" { NSColor(hex: id == "solo" ? 0x8A6A2A : 0x77376D).setFill(); NSBezierPath(roundedRect: q, xRadius: 4, yRadius: 4).fill() }; let c = lit ? NSColor(hex: 0xF4DDF0) : NSColor(hex: 0x7C707B); if icon.count == 1 { label(icon, CGRect(x: q.minX + 5, y: q.minY + 2, width: 14, height: 14), 11, c, bold: true) } else if let i = NSImage(systemSymbolName: icon, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 10, weight: .medium).applying(.init(paletteColors: [c]))) { i.draw(in: CGRect(x: q.midX - i.size.width / 2, y: q.midY - i.size.height / 2, width: i.size.width, height: i.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) } } }
        NSColor(hex: 0x3A313A).setFill(); CGRect(x: side - 1, y: ruler, width: 1, height: bounds.height).fill(); NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Mouse

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil); pickedGap = nil; ui.showSource = false; if p.y < ruler { if p.x > side { store.player.pause(); grab = .scrub; scrub(p) }; return }
        if p.x < side { header(p, e); return }
        guard let (r, c, q) = hit(p) else { if e.clickCount == 1, let g = store.line.gap(at: time(p.x)), row(p.y) != nil { pickedGap = g }; if !e.modifierFlags.contains(.shift) { store.selection = [] }; grab = .box(p, store.selection); return }
        if store.line[r].locked { return }; let solo = !ui.linked || e.modifierFlags.contains(.option), set = solo ? Set([c.id]) : store.line.linked([c.id])
        if ui.blade { let t = snap(time(p.x)); store.editLine("Split") { $0.split(at: t, only: set) }; snapAt = nil; return }
        if store.selection.contains(c.id), q.width > 40, p.y < q.minY + 11 { if abs(p.x - (q.minX + max(c.fadeIn * pps, 6))) < 7 { grab = .fade(.leading, c.id); return }; if abs(p.x - (q.maxX - max(c.fadeOut * pps, 6))) < 7 { grab = .fade(.trailing, c.id); return } }
        if e.modifierFlags.contains(.shift) { if store.selection.contains(c.id) { store.selection.subtract(set) } else { store.selection.formUnion(set) } } else if !store.selection.contains(c.id) { store.selection = set }
        if e.clickCount == 2 { ui.show(.inspector); return }; let near = min(7, q.width / 4)
        if p.x < q.minX + near { grab = .trim(.leading, set, c.start, e.modifierFlags.contains(.control)) } else if p.x > q.maxX - near { grab = .trim(.trailing, set, c.end, e.modifierFlags.contains(.control)) } else { grab = .move(p, solo ? store.selection : store.line.linked(store.selection), false) }
    }
    private func scrub(_ p: CGPoint) { store.player.seek(min(store.line.duration, snap(time(min(max(p.x, side), bounds.width))))); needsDisplay = true }
    private func header(_ p: CGPoint, _ e: NSEvent) {
        for (r, b) in rows { if abs(p.y - (r.lane == .video ? b.minY : b.maxY)) < 4 { grab = .height(r, p.y, line[r].height); return } }
        guard let (r, b) = rows.first(where: { $0.1.contains(p) }) else { return }
        if chip(b).insetBy(dx: -4, dy: -4).contains(p) { if r.lane == .video { store.patchVideo = store.patchVideo == r.index ? nil : r.index } else { store.patchAudio = store.patchAudio == r.index ? nil : r.index }; return }
        if let k = buttons(r, b).first(where: { $0.2.insetBy(dx: -1, dy: -3).contains(p) }) { store.editLine("Track settings") { switch k.0 { case "eye", "mute": $0[r].muted.toggle(); case "solo": $0[r].solo.toggle(); case "lock": $0[r].locked.toggle(); default: $0[r].ripple.toggle() } }; return }
        if e.clickCount == 2 { rename(r) }
    }
    private func rename(_ r: TrackRef) { let a = NSAlert(), f = NSTextField(string: store.line[r].name); f.frame = CGRect(x: 0, y: 0, width: 220, height: 24); a.messageText = "Name this track"; a.accessoryView = f; a.addButton(withTitle: "Rename"); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = f; if a.runModal() == .alertFirstButtonReturn, !f.stringValue.isEmpty { store.editLine("Rename track") { $0[r].name = f.stringValue } } }
    override func mouseDragged(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil); if case .none = grab {} else if case .height = grab {} else { if p.x > bounds.width - 20 { left += 12 / pps } else if p.x < side + 6, left > 0 { left = max(0, left - 12 / pps) } }; let l = store.line
        switch grab {
        case .scrub: scrub(p)
        case let .move(from, ids, going):
            guard going || hypot(p.x - from.x, p.y - from.y) > 4 else { return }; grab = .move(from, ids, true); let held = ids.compactMap { l.find($0) }; guard let first = held.map(\.clip.start).min(), let end = held.map(\.clip.end).max() else { return }
            var d = (p.x - from.x) / pps; let a = snap(first + d, except: ids), sa = snapAt, b = snap(end + d, except: ids), sb = snapAt; if let sb, sa == nil || abs(sb - end - d) < abs(sa! - first - d) { d = b - end; snapAt = sb } else { d = a - first; snapAt = sa }
            var dn = 0; if let r0 = row(from.y), let r1 = row(p.y), r0.lane == r1.lane { dn = r0.lane == .video ? r1.index - r0.index : r0.index - r1.index }; var n = l; if e.modifierFlags.contains(.option), going { let cp = held.map { h -> (TrackRef, Clip) in var c = h.clip; c.start -= first; return (TrackRef(h.ref.lane, max(0, h.ref.index + (h.ref.lane == .video ? dn : -dn))), c) }; for (r, _) in cp { n.ensure(r) }; n.paste(cp, at: max(0, first + d), ripple: false) } else { n.move(ids, by: d, tracks: dn) }; preview = n
        case let .trim(edge, ids, at, ripple): let t = snap(time(p.x), except: ids); var n = l; let project = store.project; n.trim(ids, edge, by: t - at, ripple: ripple || e.modifierFlags.contains(.control)) { project.available($0) }; preview = n
        case let .fade(edge, id): guard let c = l.find(id)?.clip else { return }; let v = min(max(0, edge == .leading ? time(p.x) - c.start : c.end - time(p.x)), c.duration); var n = l; n.update([id]) { k, _ in if edge == .leading { k.fadeIn = v < 0.05 ? 0 : v } else { k.fadeOut = v < 0.05 ? 0 : v } }; preview = n
        case let .box(from, was): let q = CGRect(x: min(from.x, p.x), y: min(from.y, p.y), width: abs(p.x - from.x), height: abs(p.y - from.y)); if q.width + q.height > 6 { box = q; pickedGap = nil; var s = was; for (r, b) in rows { for c in l[r].clips where rect(c, b).intersects(q) { s.insert(c.id) } }; store.selection = s }
        case let .height(r, y, h): let v = min(220, max(26, h + (r.lane == .video ? y - p.y : p.y - y))); store.adjust { $0[r].height = v }
        default: break }
        needsDisplay = true
    }
    override func mouseUp(with e: NSEvent) {
        let name: String; switch grab { case .move: name = "Move"; case .trim: name = "Trim"; case .fade: name = "Fade"; default: name = "" }
        if case let .box(p, _) = grab, box == nil { store.player.pause(); store.player.seek(min(store.line.duration, store.line.snap(time(p.x)))) }
        if let n = preview { preview = nil; store.editLine(name) { $0 = n } }; grab = .none; box = nil; snapAt = nil; needsDisplay = true
    }
    override func updateTrackingAreas() { super.updateTrackingAreas(); trackingAreas.forEach(removeTrackingArea); addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeInKeyWindow, .inVisibleRect], owner: self)) }
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil); var c = NSCursor.arrow, tip: String?; defer { if toolTip != tip { toolTip = tip } }
        if p.x < side, p.y > ruler { if rows.contains(where: { abs(p.y - ($0.0.lane == .video ? $0.1.minY : $0.1.maxY)) < 4 }) { c = .resizeUpDown } else if let (r, b) = rows.first(where: { $0.1.contains(p) }) { if chip(b).contains(p) { tip = "New clips land on \(r.name) when this is lit" } else if let k = buttons(r, b).first(where: { $0.2.contains(p) }) { tip = ["eye": "Show or hide this track", "mute": "Mute", "solo": "Solo", "lock": "Lock", "ripple": "Moves with ripple edits. Turn off for a music bed that should stay put."][k.0] } } }
        else if let (r, _, q) = hit(p), !store.line[r].locked { let n = min(7, q.width / 4); c = ui.blade ? .crosshair : p.x < q.minX + n || p.x > q.maxX - n ? .resizeLeftRight : .arrow }; c.set()
    }
    override func scrollWheel(with e: NSEvent) {
        if e.modifierFlags.contains(.option) || e.modifierFlags.contains(.command) { zoom(exp(e.scrollingDeltaY * (e.hasPreciseScrollingDeltas ? 0.01 : 0.12)), at: convert(e.locationInWindow, from: nil).x); return }
        let k = e.hasPreciseScrollingDeltas ? 1.0 : 12.0; let total = line.video.reduce(0) { $0 + $1.height } + line.audio.reduce(0) { $0 + $1.height } + 4, room = bounds.height - ruler; var dx = e.scrollingDeltaX * k, dy = e.scrollingDeltaY * k; if abs(dx) > abs(dy) { dy = 0 } else if total <= room || e.modifierFlags.contains(.shift) { dx = dx == 0 ? dy : dx; dy = 0 }
        left = min(max(0, left - dx / pps), max(0, line.duration)); top = min(max(0, top - dy), max(0, total - room)); needsDisplay = true; placeHead()
    }
    override func magnify(with e: NSEvent) { zoom(1 + e.magnification, at: convert(e.locationInWindow, from: nil).x) }
    override func menu(for e: NSEvent) -> NSMenu? {
        let p = convert(e.locationInWindow, from: nil), m = NSMenu(); func add(_ t: String, _ f: @escaping () -> Void) { m.addItem(Item(t, f)) }
        if p.x < side { guard let r = row(p.y) else { return nil }; add("Rename Track…") { self.rename(r) }; add(r.lane == .video ? "Add Video Track" : "Add Audio Track") { self.store.editLine("Add track") { $0.ensure(TrackRef(r.lane, r.lane == .video ? $0.video.count : $0.audio.count)) } }; let l = store.line; if (r.lane == .video ? l.video.count : l.audio.count) > 1 { add("Delete Track") { self.store.editLine("Delete track") { if r.lane == .video { $0.video.remove(at: r.index) } else { $0.audio.remove(at: r.index) } }; if r.lane == .video, let v = self.store.patchVideo, v >= self.store.line.video.count { self.store.patchVideo = 0 }; if r.lane == .audio, let v = self.store.patchAudio, v >= self.store.line.audio.count { self.store.patchAudio = 0 } } }; return m }
        guard let (_, c, _) = hit(p) else { let t = time(p.x); if let g = store.line.gap(at: t) { add("Close This Gap") { self.store.editLine("Close gap") { $0.extract(g.0, g.1) } } }; add("Paste") { self.ui.run(.paste) }; return m }
        if !store.selection.contains(c.id) { store.selection = store.line.linked([c.id]) }; for a in [Action.split, .dissolve, .link, nil, .enhance, .isolate, .mask, .autoColor, nil, .copy, .cut, .delete, .rippleDelete] as [Action?] { if let a { add(a.label) { self.ui.run(a) } } else { m.addItem(.separator()) } }; let on = c.enabled; m.addItem(.separator()); add(on ? "Turn Clip Off" : "Turn Clip On") { self.store.set(self.store.line.linked(self.store.selection), "Clip on or off") { $0.enabled = !on } }; return m
    }

    // MARK: Drops

    private func dropped(_ i: NSDraggingInfo) -> ([UUID], [URL]) { if let s = i.draggingPasteboard.string(forType: .string), s.hasPrefix("housecut:") { return (s.dropFirst(9).split(separator: ",").compactMap { UUID(uuidString: String($0)) }, []) }; return ([], i.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []) }
    private func target(_ i: NSDraggingInfo) -> (Double, Int, Int) { let p = convert(i.draggingLocation, from: nil), r = row(p.y); return (snap(time(max(side, p.x))), r?.lane == .video ? r!.index : store.patchVideo ?? 0, r?.lane == .audio ? r!.index : store.patchAudio ?? 0) }
    override func draggingEntered(_ i: NSDraggingInfo) -> NSDragOperation { draggingUpdated(i) }
    override func draggingUpdated(_ i: NSDraggingInfo) -> NSDragOperation { let (dragged, files) = dropped(i), id = dragged.first; guard id != nil || !files.isEmpty else { return [] }; let t = target(i), m = store.project.item(id), c = store.project.multicam(id); ghost = (t.0, c?.duration ?? m?.duration ?? 5, m?.kind == .audio ? nil : t.1, c != nil || m?.hasAudio ?? true ? t.2 : nil); needsDisplay = true; return .copy }
    override func draggingExited(_ i: NSDraggingInfo?) { ghost = nil; snapAt = nil; needsDisplay = true }
    override func performDragOperation(_ i: NSDraggingInfo) -> Bool {
        let (dragged, files) = dropped(i), t = target(i), ins = NSEvent.modifierFlags.contains(.command), first = store.line.duration == 0; draggingExited(i)
        Task { var at = t.0; var ids = dragged; if ids.isEmpty { ids = await store.add(files).items.map(\.id) }; for m in ids { do { let made = try store.place(m, at: at, video: t.1, audio: t.2, insert: ins, stack: NSEvent.modifierFlags.contains(.option) == false); at = made.compactMap { store.line.find($0)?.clip.end }.max() ?? at } catch { store.notice = error.localizedDescription } }; if first { fit() } }; window?.makeFirstResponder(self); return true
    }

    // VoiceOver reads each clip.
    override func accessibilityChildren() -> [Any]? { let l = store.line; return rows.flatMap { r, b in l[r].clips.map { c in let e = NSAccessibilityElement(); e.setAccessibilityRole(.button); e.setAccessibilityParent(self); e.setAccessibilityLabel("\(c.name), \(r.name), \(Time.short(c.start)) to \(Time.short(c.end))"); let q = rect(c, b); e.setAccessibilityFrameInParentSpace(CGRect(x: q.minX, y: bounds.height - q.maxY, width: q.width, height: q.height)); return e } } }
}
final class Item: NSMenuItem { private let act: () -> Void; init(_ t: String, _ f: @escaping () -> Void) { act = f; super.init(title: t, action: #selector(go), keyEquivalent: ""); target = self }; required init(coder: NSCoder) { fatalError() }; @objc private func go() { act() } }
