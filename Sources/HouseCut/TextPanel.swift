import SwiftUI
import Combine
import HouseCutKit

/// The timeline as a document: select words and delete, cut, paste or drag them, and the picture follows.
struct TextPanel: View { @EnvironmentObject var store: Store; @State private var pauses = 1.0
    var body: some View { let words = store.project.spoken(); VStack(spacing: 0) {
        if words.isEmpty { let any = store.project.media.contains { $0.words?.isEmpty == false }; Hint(icon: "text.quote", title: store.busy ? "Listening…" : "No words yet", text: any ? "Put a transcribed clip on the timeline to edit it as text." : "Import something with speech and House Cut writes it out here. Then edit the words to edit the video.") }
        else { VStack(spacing: 8) {
            HStack(spacing: 6) { Button("Remove ums") { let n = store.removeFillers(); store.notice = n == 0 ? "No filler words found." : "Removed \(n) filler word\(n == 1 ? "" : "s")." }.buttonStyle(Soft()); Spacer(); Toggle("Captions", isOn: Binding { store.line.captions.on } set: { v in store.editLine("Captions") { $0.captions.on = v } }).toggleStyle(.switch).controlSize(.mini).font(.system(size: 12)).fixedSize() }
            HStack(spacing: 6) { Button("Tighten pauses") { let n = store.shortenPauses(over: pauses, to: 0.4); store.notice = n == 0 ? "No pauses that long." : "Shortened \(n) pause\(n == 1 ? "" : "s")." }.buttonStyle(Soft()); Picker("", selection: $pauses) { ForEach([0.7, 1, 1.5, 2, 3], id: \.self) { Text(String(format: "over %g s", $0)).tag($0) } }.labelsHidden().fixedSize().controlSize(.small); Spacer() }
        }.padding(8); if store.line.captions.on { CaptionBar() }; Script(words: words) }
    } }
}
private struct CaptionBar: View { @EnvironmentObject var store: Store
    private func b<T>(_ k: WritableKeyPath<CaptionSettings, T>) -> Binding<T> { Binding { store.line.captions[keyPath: k] } set: { v in store.editLine("Captions", merge: "cap") { $0.captions[keyPath: k] = v } } }
    var body: some View { VStack(spacing: 6) { Dial(name: "Size", value: b(\.size), range: 0.02...0.12, reset: 0.05, scale: 1000, done: store.endMerge); Dial(name: "Height", value: Binding { 1 - b(\.y).wrappedValue } set: { b(\.y).wrappedValue = 1 - $0 }, range: 0.05...0.95, reset: 0.14, unit: "%", done: store.endMerge); HStack { Stepper("Up to \(store.line.captions.maxWords) words", value: b(\.maxWords), in: 1...14); Toggle("Capitals", isOn: b(\.upper)); Toggle("Highlight", isOn: b(\.highlight)) }.toggleStyle(.checkbox).font(.system(size: 12)).controlSize(.small) }.padding(.horizontal, 12).padding(.bottom, 10) }
}
private struct Script: NSViewRepresentable { let words: [Spoken]
    func makeNSView(context: Context) -> NSScrollView { let s = NSScrollView(), v = ScriptView(frame: .zero); s.documentView = v; s.hasVerticalScroller = true; s.drawsBackground = false; v.setUp(); return s }
    func updateNSView(_ s: NSScrollView, context: Context) { (s.documentView as? ScriptView)?.show(words) }
}
final class ScriptView: NSTextView {
    private var words: [Spoken] = [], spans: [NSRange] = [], bag: Set<AnyCancellable> = [], lit = -1, held: Range<Int>?, moved = false
    private var store: Store { UI.shared.store }
    func setUp() {
        isEditable = false; isSelectable = true; isRichText = true; drawsBackground = false; textContainerInset = NSSize(width: 14, height: 12); autoresizingMask = [.width]; isVerticallyResizable = true; textContainer?.widthTracksTextView = true; usesFindBar = true; isIncrementalSearchingEnabled = true; selectedTextAttributes = [.backgroundColor: NSColor(hex: 0x77376D)]; setAccessibilityLabel("Transcript")
        store.player.$time.receive(on: RunLoop.main).sink { [weak self] in self?.light($0) }.store(in: &bag)
    }
    func show(_ w: [Spoken]) {
        guard w != words else { return }; let keep = enclosingScrollView?.contentView.bounds.origin; words = w; spans = []; lit = -1; let out = NSMutableAttributedString(), p = NSMutableParagraphStyle(); p.lineSpacing = 5; p.paragraphSpacing = 12
        let body: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14.5), .foregroundColor: NSColor(hex: 0xEFE8EE), .paragraphStyle: p], small: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium), .foregroundColor: NSColor(hex: 0x9C8F9B), .paragraphStyle: p]
        for (k, para) in Exporter.paragraphs(w).enumerated() { if k > 0 { out.append(NSAttributedString(string: "\n", attributes: body)) }; out.append(NSAttributedString(string: Time.short(para[0].start) + "  ", attributes: small))
            for x in para { let s = x.isPause ? String(format: "[%.1f s]", x.end - x.start) : x.text; spans.append(NSRange(location: out.length, length: (s as NSString).length)); var a = x.isPause ? small : body; if Project.isFiller(x.text) { a[.underlineStyle] = NSUnderlineStyle.single.rawValue; a[.underlineColor] = NSColor(hex: 0xF0B35A) }; out.append(NSAttributedString(string: s + " ", attributes: a)) } }
        let caret = selectedRange().location; textStorage?.setAttributedString(out); setSelectedRange(NSRange(location: min(caret, out.length), length: 0)); if let keep { enclosingScrollView?.contentView.scroll(to: keep) }; light(store.time)
    }
    private func light(_ t: Double) {
        guard !words.isEmpty, let ts = textStorage else { return }; var a = 0, b = words.count; while a < b { let m = (a + b) / 2; if words[m].start <= t + 0.001 { a = m + 1 } else { b = m } }; let n = a - 1; guard n != lit else { return }
        if spans.indices.contains(lit), NSMaxRange(spans[lit]) <= ts.length { layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: spans[lit]) }; lit = n; guard spans.indices.contains(n) else { return }; layoutManager?.addTemporaryAttribute(.backgroundColor, value: NSColor(hex: 0xB361A6, 0.55), forCharacterRange: spans[n]); if store.player.playing { scrollRangeToVisible(spans[n]) }
    }
    private func word(_ i: Int) -> Int? { var a = 0, b = spans.count; while a < b { let m = (a + b) / 2; if NSMaxRange(spans[m]) < i { a = m + 1 } else { b = m } }; return a < spans.count ? a : nil }
    /// The words touched by the selection.
    private var picked: Range<Int>? { let r = selectedRange(); guard r.length > 0 else { return nil }; let a = spans.firstIndex { NSMaxRange($0) > r.location } ?? spans.count, b = spans.lastIndex { $0.location < NSMaxRange(r) } ?? -1; return b >= a ? a..<(b + 1) : nil }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self); let p = convert(e.locationInWindow, from: nil), i = characterIndexForInsertion(at: p); UI.shared.showSource = false
        if e.clickCount == 2, let w = word(i), !words[w].isPause { correct(w); return }
        // Dragging a selection moves those words.
        if let s = picked, let w = word(i), s.contains(w) { held = s; moved = false; return }; super.mouseDown(with: e); if selectedRange().length == 0, let w = word(i) { store.player.seek(store.line.snap(words[w].start + 0.001)) }
    }
    override func mouseDragged(with e: NSEvent) { if held != nil { moved = true; NSCursor.dragCopy.set(); setSelectedRange(selectedRange()); if let w = word(characterIndexForInsertion(at: convert(e.locationInWindow, from: nil))) { drop = w; needsDisplay = true } } else { super.mouseDragged(with: e) } }
    private var drop: Int?
    override func mouseUp(with e: NSEvent) { defer { held = nil; drop = nil; needsDisplay = true; NSCursor.iBeam.set() }; guard let h = held else { super.mouseUp(with: e); return }; if moved, let d = drop, !(h.lowerBound...h.upperBound).contains(d) { store.moveWords(words, h, before: d) } else if !moved, let w = word(characterIndexForInsertion(at: convert(e.locationInWindow, from: nil))) { setSelectedRange(NSRange(location: spans[w].location, length: 0)); store.player.seek(store.line.snap(words[w].start + 0.001)) } }
    override func draw(_ r: NSRect) { super.draw(r); if let d = drop, let lm = layoutManager, let tc = textContainer { let g = lm.glyphRange(forCharacterRange: NSRange(location: spans[d].location, length: 1), actualCharacterRange: nil), b = lm.boundingRect(forGlyphRange: g, in: tc); NSColor(hex: 0xF0B35A).setFill(); CGRect(x: b.minX + textContainerInset.width - 2, y: b.minY + textContainerInset.height, width: 2, height: b.height - 4).fill() } }
    private func remove() {
        guard let r = picked else { return }; let at = spans[r.lowerBound].location
        setSelectedRange(NSRange(location: at, length: 0)); store.cutWords(words, r)   // clear first, or the old selection lands on the words that move up
        DispatchQueue.main.async { self.setSelectedRange(NSRange(location: min(at, self.string.utf16.count), length: 0)) }
    }
    override func deleteBackward(_ s: Any?) { remove() }; override func deleteForward(_ s: Any?) { remove() }
    override func keyDown(with e: NSEvent) { if e.keyCode == 51 || e.keyCode == 117 { remove() } else { nextResponder?.keyDown(with: e) } }
    private static var clip: [(TrackRef, Clip)] = [], length = 0.0
    var hasPick: Bool { picked != nil }; var canPaste: Bool { Self.length > 0 }
    override func copy(_ s: Any?) { guard let r = picked else { return }; let x = Project.span(words, r), a = store.line.snap(x.0), b = store.line.snap(x.1); Self.clip = store.line.copy(a, b); Self.length = b - a; NSPasteboard.general.clearContents(); NSPasteboard.general.setString(words[r].filter { !$0.isPause }.map(\.text).joined(separator: " "), forType: .string) }
    override func cut(_ s: Any?) { copy(s); remove() }
    override func paste(_ s: Any?) { guard Self.length > 0 else { return }; let at = word(selectedRange().location).map { Project.span(words, $0..<($0 + 1)).0 } ?? store.line.duration; store.editLine("Paste text") { $0.paste(Self.clip, at: at, ripple: true, length: Self.length) } }
    private func correct(_ w: Int) { let a = NSAlert(), f = NSTextField(string: words[w].text); f.frame = CGRect(x: 0, y: 0, width: 240, height: 24); a.messageText = "Correct this word"; a.informativeText = "This fixes the transcript and captions. It doesn't change the video."; a.accessoryView = f; a.addButton(withTitle: "Correct"); a.addButton(withTitle: "Cancel"); a.window.initialFirstResponder = f; if a.runModal() == .alertFirstButtonReturn { store.fixWord(words[w], f.stringValue.trimmingCharacters(in: .whitespaces)) } }
    override func menu(for e: NSEvent) -> NSMenu? { let m = NSMenu(); if hasPick { m.addItem(Item("Delete Words and Video") { self.remove() }); m.addItem(Item("Cut") { self.cut(nil) }); m.addItem(Item("Copy") { self.copy(nil) }) }; if Self.length > 0 { m.addItem(Item("Paste Here") { self.paste(nil) }) }; if let w = word(characterIndexForInsertion(at: convert(e.locationInWindow, from: nil))), !words[w].isPause { m.addItem(Item("Correct “\(words[w].text)”…") { self.correct(w) }) }; return m }
}
