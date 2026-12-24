import Foundation

public enum Lane: String, Sendable { case video, audio }
public struct TrackRef: Hashable, Sendable { public var lane: Lane, index: Int; public init(_ l: Lane, _ i: Int) { lane = l; index = i }
    public var name: String { (lane == .video ? "V" : "A") + "\(index + 1)" }
}
public enum Edge: Sendable { case leading, trailing }

// Editing. All times are timeline seconds on frame boundaries.
extension Timeline {
    private static let tiny = 1e-5
    public subscript(r: TrackRef) -> Track {
        get { r.lane == .video ? video[r.index] : audio[r.index] }
        set { if r.lane == .video { video[r.index] = newValue } else { audio[r.index] = newValue } }
    }
    public var refs: [TrackRef] { video.indices.map { TrackRef(.video, $0) } + audio.indices.map { TrackRef(.audio, $0) } }
    public func has(_ r: TrackRef) -> Bool { r.index >= 0 && r.index < (r.lane == .video ? video.count : audio.count) }
    public func find(_ id: UUID) -> (ref: TrackRef, clip: Clip)? { for r in refs { if let c = self[r].clips.first(where: { $0.id == id }) { return (r, c) } }; return nil }
    public func linked(_ ids: Set<UUID>) -> Set<UUID> {
        let all = refs.flatMap { self[$0].clips }, links = Set(all.filter { ids.contains($0.id) }.compactMap(\.linkID))
        return ids.union(all.filter { $0.linkID.map(links.contains) ?? false }.map(\.id))
    }
    public mutating func update(_ ids: Set<UUID>, _ f: (inout Clip, Lane) -> Void) {
        for r in refs { for i in self[r].clips.indices where ids.contains(self[r].clips[i].id) { f(&self[r].clips[i], r.lane) } }
    }
    public mutating func ensure(_ r: TrackRef) {
        while !has(r) { if r.lane == .video { video.append(Track(name: "V\(video.count + 1)")) } else { audio.append(Track(name: "A\(audio.count + 1)")) } }
    }

    /// The part of a clip between two timeline times.
    static func slice(_ c: Clip, _ a: Double, _ b: Double) -> Clip {
        var n = c; let s = max(a, c.start), e = min(b, c.end)
        n.inPoint = c.source(at: s - c.start); n.start = s; n.duration = e - s; if c.duration > 0 { n.motion?.keep((s - c.start) / c.duration, (e - c.start) / c.duration) }
        if s > c.start + tiny { n.fadeIn = 0; n.dissolve = 0; n.title?.enter = .none }; if e < c.end - tiny { n.fadeOut = 0; n.title?.exit = .none }
        return n
    }

    /// Empties a stretch of one track, trimming or splitting what crosses it.
    mutating func clear(_ r: TrackRef, _ a: Double, _ b: Double, links: inout [UUID: UUID]) {
        guard b - a > Self.tiny else { return }
        var out: [Clip] = []
        for c in self[r].clips {
            if c.end <= a + Self.tiny || c.start >= b - Self.tiny { out.append(c); continue }
            let left = c.start < a - Self.tiny, right = c.end > b + Self.tiny
            if left { out.append(Self.slice(c, c.start, a)) }
            if right { var n = Self.slice(c, b, c.end); if left { n.id = UUID(); n.linkID = Self.relink(c.linkID, &links) }; out.append(n) }
        }
        self[r].clips = out
    }
    private static func relink(_ l: UUID?, _ m: inout [UUID: UUID]) -> UUID? { guard let l else { return nil }; if let n = m[l] { return n }; let n = UUID(); m[l] = n; return n }

    public mutating func place(_ c: Clip, on r: TrackRef) {
        ensure(r); var links: [UUID: UUID] = [:]; clear(r, c.start, c.end, links: &links)
        self[r].clips.append(c); self[r].clips.sort { $0.start < $1.start }
    }

    /// Splits clips at a time. With no ids, every unlocked track.
    @discardableResult public mutating func split(at t: Double, only ids: Set<UUID>? = nil) -> Set<UUID> {
        let t = snap(t); var links: [UUID: UUID] = [:], made: Set<UUID> = []
        for r in refs where !self[r].locked {
            guard let i = self[r].clips.firstIndex(where: { $0.start < t - Self.tiny && $0.end > t + Self.tiny && (ids?.contains($0.id) ?? true) }) else { continue }
            let c = self[r].clips[i]; var n = Self.slice(c, t, c.end); n.id = UUID(); n.linkID = Self.relink(c.linkID, &links)
            self[r].clips[i] = Self.slice(c, c.start, t); self[r].clips.insert(n, at: i + 1); made.insert(n.id)
        }
        return made
    }

    public mutating func insertGap(at t: Double, _ d: Double) {
        let ripple = refs.filter { !self[$0].locked && self[$0].ripple }
        let ids = Set(ripple.flatMap { self[$0].clips.map(\.id) }); split(at: t, only: ids)
        for r in ripple { for i in self[r].clips.indices where self[r].clips[i].start >= t - Self.tiny { self[r].clips[i].start = snap(self[r].clips[i].start + d) } }
        for i in markers.indices where markers[i].time >= t { markers[i].time += d }
    }

    /// Cuts a stretch of time out and closes the gap.
    public mutating func extract(_ a: Double, _ b: Double) {
        let a = snap(a), b = snap(b); guard b > a else { return }; var links: [UUID: UUID] = [:]
        for r in refs where !self[r].locked && self[r].ripple {
            clear(r, a, b, links: &links)
            for i in self[r].clips.indices where self[r].clips[i].start >= b - Self.tiny { self[r].clips[i].start = snap(self[r].clips[i].start - (b - a)) }
        }
        markers.removeAll { $0.time > a && $0.time < b }; for i in markers.indices where markers[i].time >= b { markers[i].time -= b - a }
    }
    /// Several stretches in one go, given in the timeline as it is now.
    public mutating func extract(_ ranges: [(Double, Double)]) {
        var merged: [(Double, Double)] = []
        for r in ranges.sorted(by: { $0.0 < $1.0 }) { if let l = merged.last, r.0 <= l.1 + frame / 2 { merged[merged.count - 1].1 = max(l.1, r.1) } else { merged.append(r) } }
        for r in merged.reversed() { extract(r.0, r.1) }
    }

    /// Lifts a stretch of time out and drops it somewhere else. `to` is a time in the timeline as it is now.
    @discardableResult public mutating func moveRange(_ a: Double, _ b: Double, to: Double) -> Double {
        let a = snap(a), b = snap(b), to = snap(to); guard b > a, to <= a || to >= b else { return a }
        let held = copy(a, b); extract(a, b); let at = to >= b ? to - (b - a) : to; paste(held, at: at, ripple: true, length: b - a); return snap(at)
    }
    /// Clips inside a stretch, with times measured from its start.
    public func copy(_ a: Double, _ b: Double) -> [(TrackRef, Clip)] {
        refs.filter { !self[$0].locked && self[$0].ripple }.flatMap { r in self[r].clips.filter { $0.end > a + Self.tiny && $0.start < b - Self.tiny }.map { c in var n = Self.slice(c, a, b); n.start -= a; return (r, n) } }
    }
    @discardableResult public mutating func paste(_ held: [(TrackRef, Clip)], at t: Double, ripple: Bool, length: Double? = nil) -> Set<UUID> {
        let t = snap(t), len = length ?? held.map { $0.1.end }.max() ?? 0; if ripple { insertGap(at: t, len) }
        var links: [UUID: UUID] = [:], ids: Set<UUID> = []
        for (r, c) in held { var n = c; n.id = UUID(); n.linkID = Self.relink(c.linkID, &links); n.start = snap(t + c.start); place(n, on: r); ids.insert(n.id) }
        return ids
    }

    public mutating func remove(_ ids: Set<UUID>) { for r in refs where !self[r].locked { self[r].clips.removeAll { ids.contains($0.id) } } }
    /// Removes clips and closes the time they took, where nothing else is left in that time.
    public mutating func rippleRemove(_ ids: Set<UUID>) {
        let gone = refs.filter { !self[$0].locked }.flatMap { self[$0].clips.filter { ids.contains($0.id) } }; remove(ids)
        for c in gone.sorted(by: { $0.start > $1.start }) {
            let busy = refs.contains { r in self[r].ripple && !self[r].locked && self[r].clips.contains { $0.start < c.end - Self.tiny && $0.end > c.start + Self.tiny } }
            if !busy { extract(c.start, c.end); continue }
        }
    }
    /// The empty stretch under a time, if every rippling track is empty there.
    public func gap(at t: Double) -> (Double, Double)? {
        var a = 0.0, b = duration; guard t < b else { return nil }
        for r in refs where self[r].ripple && !self[r].locked { for c in self[r].clips { if c.start <= t && c.end > t { return nil }; if c.end <= t { a = max(a, c.end) } else { b = min(b, c.start) } } }
        return b > a ? (a, b) : nil
    }

    /// Moves clips in time and between tracks, writing over whatever is there.
    public mutating func move(_ ids: Set<UUID>, by dt: Double, tracks dn: Int) {
        var held: [(TrackRef, Clip)] = []
        for r in refs where !self[r].locked { for c in self[r].clips where ids.contains(c.id) { held.append((r, c)) } }
        guard let first = held.map({ $0.1.start }).min() else { return }; let dt = max(dt, -first)
        let dv = max(dn, -(held.filter { $0.0.lane == .video }.map { $0.0.index }.min() ?? 0)), da = max(-dn, -(held.filter { $0.0.lane == .audio }.map { $0.0.index }.min() ?? 0))
        for r in refs { self[r].clips.removeAll { c in held.contains { $0.1.id == c.id } } }
        for (r, c) in held {
            // Moving up a video track doesn't drag its linked sound to another track, and the other way round.
            let to = TrackRef(r.lane, r.index + (r.lane == .video ? dv : da)); var n = c; n.start = snap(c.start + dt)
            ensure(to); place(n, on: self[to].locked ? r : to)
        }
    }
    /// Pulls one edge. `room` says how much source a clip has. Returns how far it really moved.
    @discardableResult public mutating func trim(_ ids: Set<UUID>, _ e: Edge, by dt: Double, ripple: Bool, room: (Clip) -> Double) -> Double {
        var d = snap(abs(dt)) * (dt < 0 ? -1 : 1); let hits = ids.compactMap(find).filter { !self[$0.ref].locked }
        for (r, c) in hits {
            let others = self[r].clips.filter { $0.id != c.id && !ids.contains($0.id) }
            if e == .leading {
                d = min(d, c.duration - frame); let handle = room(c).isInfinite ? .infinity : -c.local(of: 0); d = max(d, -handle)
                if !ripple { d = max(d, (others.filter { $0.end <= c.start + Self.tiny }.map(\.end).max() ?? 0) - c.start) }
            } else {
                d = max(d, frame - c.duration); d = min(d, max(0, room(c).isInfinite ? .infinity : c.local(of: room(c)) - c.duration))
                if !ripple, let n = others.filter({ $0.start >= c.end - Self.tiny }).map(\.start).min() { d = min(d, n - c.end) }
            }
        }
        d = (d / frame).rounded(.towardZero) * frame; guard abs(d) > Self.tiny, let first = hits.first?.clip else { return 0 }
        let hit = Set(hits.map(\.clip.id))
        // A trimmed clip still does its whole move and title animation, over its new length.
        defer { for (_, c) in hits { update([c.id]) { n, _ in n.motion = c.motion; if let t = c.title { n.title?.enter = t.enter; n.title?.exit = t.exit } } } }
        if ripple && hits.allSatisfy({ self[$0.ref].ripple }) {   // every rippling track moves together, so sync holds
            switch (e, d > 0) {
            case (.leading, true): extract(first.start, first.start + d); return d
            case (.trailing, false): extract(first.end + d, first.end); return d
            case (.leading, false): insertGap(at: first.start, -d)
            case (.trailing, true): insertGap(at: first.end, d)
            }
        }
        update(hit) { c, _ in
            if e == .leading { if c.multicamID != nil || c.mediaID != nil { c.inPoint = max(0, c.source(at: d)) }; c.duration -= d; c.start = max(0, c.start + d) } else { c.duration += d }
        }
        return d
    }
    /// Shows a different part of the source without moving the clip.
    public mutating func slip(_ ids: Set<UUID>, by dt: Double, room: (Clip) -> Double) {
        update(ids) { c, _ in let top = room(c); guard top.isFinite else { return }; let was = c.inPoint; c.inPoint = min(max(0, was + dt), max(0, top - (c.outPoint - was))); for i in (c.ramp ?? []).indices { c.ramp![i].t += c.inPoint - was } }
    }
    public mutating func setSpeed(_ ids: Set<UUID>, _ s: Double) {
        let s = min(max(s, 0.1), 10); retime(ids) { $0.ramp = nil; $0.speed = s }
    }
    /// Speeds at timeline times, as the timeline is now. No points goes back to normal speed.
    public mutating func setRamp(_ ids: Set<UUID>, _ p: [(Double, Double)]) {
        let p = p.sorted { $0.0 < $1.0 }; retime(ids) { c in let old = c; c.speed = 1; c.ramp = p.isEmpty ? nil : p.map { RampPoint(t: old.source(at: $0.0 - old.start), speed: $0.1) } }
    }
    /// Changes how fast clips play the same stretch of source, and moves what follows to fit.
    public mutating func retime(_ ids: Set<UUID>, _ change: (inout Clip) -> Void) {
        let f = frame; var shift: (Double, Double)?
        update(ids) { c, _ in guard c.title == nil else { return }; let old = c.end, out = c.outPoint; change(&c); c.duration = max(1, (c.local(of: out) / f).rounded()) * f; if shift == nil { shift = (old, c.end - old) } }
        guard let (at, d) = shift, abs(d) > Self.tiny else { return }
        for r in refs where !self[r].locked && self[r].ripple { for i in self[r].clips.indices where !ids.contains(self[r].clips[i].id) && self[r].clips[i].start >= at - Self.tiny { self[r].clips[i].start = snap(self[r].clips[i].start + d) } }
    }
    public var edges: [Double] { refs.flatMap { self[$0].clips.flatMap { [$0.start, $0.end] } } }
}

// MARK: Text

/// One piece of the timeline's text: a spoken word, or a pause between words.
public struct Spoken: Equatable, Sendable {
    public var text: String, start: Double, end: Double, clip: UUID, media: UUID, index: Int
    public var isPause: Bool { index < 0 }
}

extension Project {
    /// What is said in the active timeline, in order. Where several tracks have speech at once, the first audio track wins.
    public func spoken(pausesOver gap: Double = 0.7) -> [Spoken] {
        let t = timeline; var taken: [(Double, Double)] = [], out: [Spoken] = []; let solo = t.audio.contains(where: \.solo)
        for tr in t.audio where !tr.muted && (!solo || tr.solo) {
            var mine: [(Double, Double)] = []
            for c in tr.clips where c.enabled {
                guard let (m, off) = source(c), let w = m.words, !w.isEmpty else { continue }; mine.append((c.start, c.end))
                let a = c.inPoint + off, b = c.outPoint + off
                for i in Self.first(w, endingAfter: a)..<w.count {
                    if w[i].start >= b { break }; let mid = (w[i].start + w[i].end) / 2; if mid < a || mid >= b { continue }
                    let s = c.start + c.local(of: max(a, w[i].start) - off), e = c.start + c.local(of: min(b, w[i].end) - off)
                    if taken.contains(where: { $0.0 < e && $0.1 > s }) { continue }
                    out.append(Spoken(text: w[i].text, start: s, end: e, clip: c.id, media: m.id, index: i))
                }
            }
            taken += mine
        }
        out.sort { $0.start < $1.start }; guard gap > 0 else { return out }
        var full: [Spoken] = []; var last = 0.0
        for w in out { if w.start - last > gap { full.append(Spoken(text: "", start: last, end: w.start, clip: w.clip, media: w.media, index: -1)) }; full.append(w); last = max(last, w.end) }
        return full
    }
    private static func first(_ w: [Word], endingAfter t: Double) -> Int { var a = 0, b = w.count; while a < b { let m = (a + b) / 2; if w[m].end <= t { a = m + 1 } else { b = m } }; return a }

    /// The stretch to cut for some words: halfway into the silence on each side, so neither neighbour is clipped.
    public static func span(_ all: [Spoken], _ r: Range<Int>) -> (Double, Double) {
        var a = all[r.lowerBound].start, b = all[r.upperBound - 1].end
        if !all[r.lowerBound].isPause, r.lowerBound > 0, !all[r.lowerBound - 1].isPause { a = max((a + all[r.lowerBound - 1].end) / 2, a - 0.15) }
        if !all[r.upperBound - 1].isPause, r.upperBound < all.count { b = max(b, all[r.upperBound].isPause ? b : max((b + all[r.upperBound].start) / 2, all[r.upperBound].start - 0.15)) }
        return (a, b)
    }
    public static let fillers: Set = ["um", "uh", "umm", "uhh", "uhm", "er", "erm", "hmm", "mm", "ah"]
    public static func isFiller(_ s: String) -> Bool { fillers.contains(s.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))) }

    /// Caption lines from the timeline's words.
    public func captionLines() -> [(start: Double, end: Double, words: [Spoken])] {
        var out: [(Double, Double, [Spoken])] = [], line: [Spoken] = []; let top = max(1, timeline.captions.maxWords)
        func flush() { if let f = line.first, let l = line.last { out.append((f.start, l.end, line)) }; line = [] }
        for w in spoken(pausesOver: 0) { if let l = line.last, line.count >= top || w.start - l.end > 0.6 || (line.count > 2 && ".?!".contains(l.text.last ?? " ")) { flush() }; line.append(w) }
        flush()
        for i in out.indices { let next = i + 1 < out.count ? out[i + 1].0 : .infinity; out[i].1 = min(next, out[i].1 + 0.4) }   // hold a moment so lines don't flicker
        return out.map { (start: $0.0, end: $0.1, words: $0.2) }
    }
}
