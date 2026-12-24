import Foundation
import AppKit
import AVFoundation

public struct Job: Identifiable, Equatable { public let id: UUID; public var title: String, progress: Double?, error: String? }

/// The open project and everything that can be done to it. The interface and Claude both work through this.
@MainActor public final class Store: ObservableObject {
    @Published public var project = Project()
    @Published public var selection: Set<UUID> = []
    @Published public var picked: Set<UUID> = []        // in the media bin
    @Published public var markIn: Double?
    @Published public var markOut: Double?
    @Published public var patchVideo: Int? = 0
    @Published public var patchAudio: Int? = 0
    @Published public var snapping = true
    @Published public var multicamMode = false { didSet { Look.liveAngle = nil; if multicamMode != oldValue { refresh() } } }
    @Published public private(set) var url: URL?
    @Published public private(set) var dirty = false
    @Published public private(set) var jobs: [Job] = []
    @Published public var notice: String?
    @Published public private(set) var peaks: [UUID: [UInt8]] = [:]
    @Published public var liveAngle: Int?
    public let player = Player(); public var autoTranscribe = true, language = "en-US"
    private var undos: [(String, Project)] = [], redos: [(String, Project)] = [], tasks: [UUID: Task<Void, Never>] = [:], cuts: [(Double, Int)] = [], save_: Task<Void, Never>?, group = "", speechGate: Task<Void, Never>?
    public init() { player.onStop = { [weak self] in self?.commitCuts() } }
    public var line: Timeline { project.timeline }
    public var time: Double { player.time }

    // MARK: Changing things

    /// Every edit goes through here. Edits with the same `merge` key in a row are one undo step, for sliders and drags.
    public func edit(_ name: String, merge: String = "", _ f: (inout Project) throws -> Void) rethrows {
        var p = project; try f(&p); guard p != project else { return }
        if merge.isEmpty || merge != group { undos.append((name, project)); if undos.count > 300 { undos.removeFirst() } }; group = merge; redos = []; apply(p)
    }
    public func editLine(_ name: String, merge: String = "", _ f: (inout Timeline) -> Void) { edit(name, merge: merge) { f(&$0.timeline) } }
    public func endMerge() { group = "" }
    private func apply(_ p: Project) { project = p; dirty = true; let all = Set(line.refs.flatMap { line[$0].clips.map(\.id) }); if !selection.isSubset(of: all) { selection.formIntersection(all) }; refresh(); autosave() }
    public func refresh() { player.show(project, cams: multicamMode) }
    public var undoName: String? { undos.last?.0 }; public var redoName: String? { redos.last?.0 }
    public func undo() { guard let (n, p) = undos.popLast() else { return }; redos.append((n, project)); group = ""; apply(merging(p)) }
    public func redo() { guard let (n, p) = redos.popLast() else { return }; undos.append((n, project)); group = ""; apply(merging(p)) }
    /// Undo shouldn't throw away a transcript that finished in the meantime.
    private func merging(_ p: Project) -> Project { var p = p; for i in p.media.indices where p.media[i].words == nil { p.media[i].words = project.item(p.media[i].id)?.words }; return p }
    /// Results that arrive on their own, such as a transcript, aren't undo steps.
    private func quietly(_ f: (inout Project) -> Void) { f(&project); dirty = true; refresh(); autosave() }

    /// Changes how the timeline looks without making an undo step, for track heights.
    public func adjust(_ f: (inout Timeline) -> Void) { var p = project; f(&p.timeline); if p != project { project = p; dirty = true; autosave() } }

    // MARK: Files

    public var title: String { url?.deletingPathExtension().lastPathComponent ?? "Untitled" }
    private func load(_ p: Project, _ u: URL?, dirty d: Bool) { player.pause(); for t in tasks.values { t.cancel() }; undos = []; redos = []; group = ""; selection = []; picked = []; markIn = nil; markOut = nil; multicamMode = false; project = p; url = u; dirty = d; player.seek(0); refresh(); for m in p.media { wave(m) } }
    public func new() { load(Project(), nil, dirty: false); clearRecovery() }
    public func open(_ u: URL) throws {
        var p = try JSON.project(Data(contentsOf: u))
        // If the project moved with its media, find the files beside it.
        for i in p.media.indices where !FileManager.default.fileExists(atPath: p.media[i].path) { let n = (p.media[i].path as NSString).lastPathComponent, dir = u.deletingLastPathComponent(); if let f = [dir.appendingPathComponent(n), dir.appendingPathComponent("Media/" + n)].first(where: { FileManager.default.fileExists(atPath: $0.path) }) { p.media[i].path = f.path } }
        load(p, u, dirty: false); clearRecovery(); NSDocumentController.shared.noteNewRecentDocumentURL(u)
    }
    public func save(to u: URL? = nil) throws { guard let u = u ?? url else { throw Problem("Choose where to save this project first.") }; try data(project).write(to: u, options: .atomic); url = u; dirty = false; clearRecovery(); NSDocumentController.shared.noteNewRecentDocumentURL(u) }
    private func data(_ p: Project) throws -> Data { let e = JSONEncoder(); e.outputFormatting = [.sortedKeys]; return try e.encode(p) }
    private static var recovery: URL { Folder.sub("Autosave").appendingPathComponent("recovery.housecut") }
    private static var recoveryPath: URL { Folder.sub("Autosave").appendingPathComponent("recovery.path") }
    private func autosave() { save_?.cancel(); save_ = Task { try? await Task.sleep(for: .seconds(2)); guard !Task.isCancelled, dirty, let d = try? data(project) else { return }; try? d.write(to: Self.recovery, options: .atomic); try? Data((url?.path ?? "").utf8).write(to: Self.recoveryPath) } }
    /// Writes unsaved work out now, before quitting for an update.
    public func flush() { save_?.cancel(); if dirty, let d = try? data(project) { try? d.write(to: Self.recovery, options: .atomic); try? Data((url?.path ?? "").utf8).write(to: Self.recoveryPath) } }
    public func clearRecovery() { save_?.cancel(); try? FileManager.default.removeItem(at: Self.recovery); try? FileManager.default.removeItem(at: Self.recoveryPath) }
    public func recover() -> Bool { guard let d = try? Data(contentsOf: Self.recovery), let p = try? JSON.project(d) else { return false }; let path = (try? String(contentsOf: Self.recoveryPath, encoding: .utf8)) ?? ""; load(p, path.isEmpty ? nil : URL(fileURLWithPath: path), dirty: true); return true }

    // MARK: Background work

    @discardableResult public func job(_ title: String, _ f: @escaping (UUID) async throws -> Void) -> Task<Void, Never> {
        let id = UUID(); jobs.append(Job(id: id, title: title, progress: nil, error: nil))
        let t = Task { do { try await f(id); jobs.removeAll { $0.id == id } } catch is CancellationError { jobs.removeAll { $0.id == id } } catch { if Task.isCancelled { jobs.removeAll { $0.id == id } } else if let i = jobs.firstIndex(where: { $0.id == id }) { jobs[i].error = error.localizedDescription } }; tasks[id] = nil }
        tasks[id] = t; return t
    }
    public nonisolated func report(_ id: UUID, _ p: Double, _ title: String? = nil) { Task { @MainActor in guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }; if let title, jobs[i].title != title { jobs[i].title = title }; if abs((jobs[i].progress ?? -1) - p) > 0.004 { jobs[i].progress = p } } }
    public func dismiss(_ id: UUID) { tasks[id]?.cancel(); jobs.removeAll { $0.id == id } }
    public var busy: Bool { jobs.contains { $0.error == nil } }

    // MARK: Media

    @discardableResult public func add(_ urls: [URL], folder: String = "", transcribe: Bool? = nil) async -> (items: [MediaItem], problems: [String]) {
        var out: [MediaItem] = [], bad: [String] = []
        for u in Media.expand(urls) {
            if let have = project.media.first(where: { $0.path == u.path }) { out.append(have); continue }
            guard Media.supported(u) else { bad.append("\(u.lastPathComponent): House Cut doesn't open this kind of file."); continue }
            do { var m = try await Media.probe(u); m.folder = folder; out.append(m); edit("Import", merge: "import") { $0.media.append(m) }; wave(m); if transcribe ?? autoTranscribe, m.hasAudio { self.transcribe(m.id) } } catch { bad.append("\(u.lastPathComponent): \(error.localizedDescription)") }
        }
        endMerge(); if !bad.isEmpty { notice = bad.joined(separator: "\n") }; return (out, bad)
    }
    private func wave(_ m: MediaItem) { guard m.hasAudio, m.online, peaks[m.id] == nil else { return }; Task { if let p = try? await Task.detached(operation: { try await Media.peaks(m) }).value { peaks[m.id] = p } } }
    /// Transcripts run one after another, so a big import doesn't swamp the Mac.
    @discardableResult public func transcribe(_ id: UUID) -> Task<Void, Never>? {
        guard let m = project.item(id), m.hasAudio else { return nil }; let before = speechGate, lang = language
        let t = job("Transcribing \(m.name)") { j in await before?.value; try Task.checkCancellation(); let w = try await Transcriber.run(m, language: lang) { s, p in self.report(j, p, "\(s) \(s == "Transcribing" ? m.name : "")") }; self.quietly { p in if let i = p.media.firstIndex(where: { $0.id == id }) { p.media[i].words = w } } }
        speechGate = t; return t
    }
    public func removeMedia(_ ids: Set<UUID>) { edit("Remove media") { p in p.media.removeAll { ids.contains($0.id) }; p.multicams.removeAll { ids.contains($0.id) || $0.angles.contains { ids.contains($0.mediaID) } }; let cams = Set(p.multicams.map(\.id)); for t in p.timelines.indices { let r = p.timelines[t].refs; for r in r { p.timelines[t][r].clips.removeAll { c in c.mediaID.map(ids.contains) ?? false || c.multicamID.map { !cams.contains($0) } ?? false } } } }; picked.subtract(ids) }
    public func relink(_ id: UUID, to u: URL) async throws { let n = try await Media.probe(u); edit("Relink") { p in guard let i = p.media.firstIndex(where: { $0.id == id }) else { return }; var m = n; m.id = id; m.name = p.media[i].name; m.folder = p.media[i].folder; m.words = p.media[i].words; p.media[i] = m }; peaks[id] = nil; if let m = project.item(id) { wave(m) } }

    /// Puts media on the timeline, picture and sound linked. Insert pushes later clips along; overwrite replaces what's there.
    @discardableResult public func place(_ id: UUID, at t: Double, from: Double? = nil, to: Double? = nil, video: Int?, audio: Int?, insert: Bool, stack: Bool = false) throws -> Set<UUID> {
        let cam = project.multicam(id), item = cam == nil ? project.item(id) : nil; guard cam != nil || item != nil else { throw Problem("That isn't in the media bin.") }
        let pic = cam.map { c in c.angles.contains { project.item($0.mediaID)?.hasVideo == true } } ?? item!.hasVideo, snd = cam.map { c in c.angles.contains { project.item($0.mediaID)?.hasAudio == true } } ?? item!.hasAudio, full = cam?.duration ?? item!.duration
        let a = max(0, from ?? 0), b = item?.kind == .image ? a + max(0.1, (to ?? full) - a) : min(full, to ?? full); guard b > a else { throw Problem("That range is empty.") }; guard (pic && video != nil) || (snd && audio != nil) else { throw Problem("Turn on a target track first (the V and A buttons beside the tracks).") }
        // Stacking a picture above V1 shouldn't wipe out the dialogue under it, so its sound goes to the first audio track with room.
        let asked = audio; var audio = asked; if stack, !insert, pic, snd, let v = video, v > 0, let want = audio { let end = t + b - a; audio = (want...max(want, line.audio.count)).first { i in !line.audio.indices.contains(i) || !(line.audio[i].locked || line.audio[i].clips.contains { $0.start < end - 0.001 && $0.end > t + 0.001 }) } }
        var ids: Set<UUID> = []
        edit(insert ? "Insert" : "Place") { p in
            let first = cam.flatMap { p.item($0.angles.first { p.item($0.mediaID)?.hasVideo == true }?.mediaID) } ?? item
            if p.timeline.adoptsFirstClip, let f = first, f.kind == .video { p.timeline.width = max(16, f.width / 2 * 2); p.timeline.height = max(16, f.height / 2 * 2); if f.fps >= 10 { p.timeline.fps = min(60, f.fps) }; p.timeline.adoptsFirstClip = false }
            var l = p.timeline; var c = Clip(); c.name = cam?.name ?? item!.name; if cam != nil { c.multicamID = id } else { c.mediaID = id }; c.start = l.snap(t); c.inPoint = a; // End on the frame nearest the time asked for, so clips laid back to back meet; never run past the source.
            c.duration = max(l.frame, min(l.snap(t + b - a) - c.start, floor((max(b, full) - a) / l.frame + 0.001) * l.frame))
            let link = pic && snd && video != nil && audio != nil ? UUID() : nil; c.linkID = link; if insert { l.insertGap(at: c.start, c.duration) }
            if pic, let v = video { var x = c; x.id = UUID(); l.place(x, on: .init(.video, v)); ids.insert(x.id) }; if snd, let s = audio { var x = c; x.id = UUID(); if let cam { x.angle = cam.audioAngle }; l.place(x, on: .init(.audio, s)); ids.insert(x.id) }
            p.timeline = l
        }
        selection = ids; return ids
    }
    @discardableResult public func addTitle(_ s: TitleSettings, at t: Double, _ d: Double = 5, track: Int? = nil) -> UUID {
        var c = Clip(); c.name = s.text.components(separatedBy: .newlines).first ?? "Title"; c.title = s
        editLine("Add title") { l in c.start = l.snap(t); c.duration = max(l.frame, l.snap(d)); let free = l.video.indices.first { i in i > 0 && !l.video[i].locked && !l.video[i].clips.contains { $0.start < c.end && $0.end > c.start } }; l.place(c, on: .init(.video, track ?? free ?? l.video.count)) }; selection = [c.id]; return c.id
    }

    // MARK: Editing by hand

    public func room(_ c: Clip) -> Double { project.available(c) }
    public func split(_ t: Double? = nil) { let t = t ?? time; editLine("Split") { l in let s = l.linked(selection).filter { l.find($0).map { $0.clip.start < t && $0.clip.end > t } ?? false }; l.split(at: t, only: s.isEmpty ? nil : Set(s)) } }
    public func delete(ripple: Bool) { let s = line.linked(selection); guard !s.isEmpty else { if ripple, let a = markIn, let b = markOut, b > a { extractMarks() } ; return }; editLine(ripple ? "Ripple delete" : "Delete") { ripple ? $0.rippleRemove(s) : $0.remove(s) } }
    public func extractMarks() { guard let a = markIn, let b = markOut, b > a else { return }; editLine("Cut marked range") { $0.extract(a, b) }; markIn = nil; markOut = nil; player.seek(a) }
    public func trimToPlayhead(_ e: Edge) { let t = time; let hit = line.refs.filter { !line[$0].locked }.flatMap { line[$0].clips.filter { $0.start < t - 1e-6 && $0.end > t + 1e-6 } }; guard let c = hit.first(where: { selection.contains($0.id) }) ?? hit.first else { return }; editLine(e == .leading ? "Trim start" : "Trim end") { e == .leading ? $0.extract(c.start, t) : $0.extract(t, c.end) }; if e == .leading { player.seek(c.start) } }
    public func set(_ ids: Set<UUID>, _ name: String, merge: String = "", _ f: @escaping (inout Clip) -> Void) { editLine(name, merge: merge) { $0.update(ids) { c, _ in f(&c) } } }
    public func marker(_ t: Double? = nil, _ n: String = "") { editLine("Add marker") { l in l.markers.append(Marker(time: l.snap(t ?? time), name: n.isEmpty ? "Marker \(l.markers.count + 1)" : n)); l.markers.sort { $0.time < $1.time } } }

    // MARK: Editing as text

    public func cutWords(_ all: [Spoken], _ r: Range<Int>) { guard !r.isEmpty, all.indices.contains(r.lowerBound), r.upperBound <= all.count else { return }; let s = Project.span(all, r); editLine("Delete text") { $0.extract(s.0, s.1) }; player.seek(line.snap(s.0)) }
    public func moveWords(_ all: [Spoken], _ r: Range<Int>, before i: Int) { guard !r.isEmpty, !(r.lowerBound...r.upperBound).contains(i) else { return }; let s = Project.span(all, r), to = i >= all.count ? line.duration : Project.span(all, i..<(i + 1)).0; var at = 0.0; editLine("Move text") { at = $0.moveRange(s.0, s.1, to: to) }; player.seek(at) }
    @discardableResult public func removeFillers() -> Int { let all = project.spoken(pausesOver: 0), hits = all.indices.filter { Project.isFiller(all[$0].text) }; editLine("Remove filler words") { $0.extract(hits.map { Project.span(all, $0..<($0 + 1)) }) }; return hits.count }
    @discardableResult public func shortenPauses(over: Double, to: Double) -> Int { let hits = project.spoken(pausesOver: max(over, to + 0.05)).filter(\.isPause); editLine("Shorten pauses") { $0.extract(hits.map { ($0.start + to / 2, $0.end - to / 2) }) }; return hits.count }
    public func fixWord(_ w: Spoken, _ s: String) { edit("Correct word") { p in guard let m = p.media.firstIndex(where: { $0.id == w.media }), p.media[m].words?.indices.contains(w.index) == true else { return }; if s.isEmpty { p.media[m].words!.remove(at: w.index) } else { p.media[m].words![w.index].text = s } } }

    // MARK: AI tools

    private func sounds(_ ids: Set<UUID>) -> Set<UUID> { let l = line.linked(ids); return Set(line.audio.flatMap(\.clips).filter { l.contains($0.id) }.map(\.id)) }
    @discardableResult public func voice(_ ids: Set<UUID>, _ v: VoiceSettings?) -> Task<Void, Never>? {
        let ids = sounds(ids); guard !ids.isEmpty else { notice = "Select a clip with sound first."; return nil }; set(ids, v?.mode.title ?? "Turn off voice cleanup") { $0.voice = v }; guard let v else { return nil }
        var seen: Set<UUID> = [], work: [MediaItem] = []; for id in ids { if let c = line.find(id)?.clip, let m = project.source(c)?.media, seen.insert(m.id).inserted, !FileManager.default.fileExists(atPath: Voice.file(m, v).path) { work.append(m) } }; guard !work.isEmpty else { return nil }
        return job("Cleaning up voice") { j in for (i, m) in work.enumerated() { _ = try await Task.detached { try await Voice.process(m, v) { self.report(j, (Double(i) + $0) / Double(work.count)) } }.value }; self.refresh() }
    }
    @discardableResult public func mask(_ id: UUID, point: CGPoint?, at t: Double, effect: MaskEffect = .blurBackground) -> Task<Void, Never>? {
        guard let c = line.find(id)?.clip, let (m, off) = project.source(c), m.kind == .video else { notice = "Select a video clip first."; return nil }; let a = c.inPoint + off, b = c.outPoint + off, when = a + c.source(at: min(max(t, c.start), c.end) - c.start) - c.inPoint
        return job("Masking \(c.name)") { j in var s = try await Subject.mask(m, from: a, to: b, point: point, at: when) { self.report(j, $0) }; s.effect = effect; self.set([id], "Mask subject") { x in if let o = x.mask { s.effect = o.effect; s.amount = o.amount; s.feather = o.feather; s.grow = o.grow; s.invert = o.invert }; x.mask = s } }
    }
    /// Where a point in the viewer (0-1, top left) falls on a clip's own picture.
    public func locate(_ p: CGPoint, on c: Clip) -> CGPoint? {
        guard let m = project.source(c)?.media, m.width > 0 else { return nil }; let W = Double(line.width), H = Double(line.height), w = Double(m.width), h = Double(m.height); let s = (c.fill || c.reframe != nil ? max(W / w, H / h) : min(W / w, H / h)) * c.scale
        var x = (p.x - 0.5 - c.x) * W, y = (p.y - 0.5 - c.y) * H; let r = -c.rotation * .pi / 180; (x, y) = (x * cos(r) - y * sin(r), x * sin(r) + y * cos(r)); if c.flip { x = -x }; let q = CGPoint(x: x / s / w + 0.5, y: y / s / h + 0.5); return (0...1).contains(q.x) && (0...1).contains(q.y) ? q : nil
    }
    /// Copies the timeline at a new shape and follows the speaker in every clip.
    @discardableResult public func reframe(width: Int, height: Int, name: String) -> Task<Void, Never> {
        var l = line; l.id = UUID(); l.name = name; l.width = width; l.height = height; l.adoptsFirstClip = false
        for i in l.video.indices { for k in l.video[i].clips.indices { l.video[i].clips[k].id = UUID(); if l.video[i].clips[k].title != nil { l.video[i].clips[k].title!.size *= 0.6 } } }; for i in l.audio.indices { for k in l.audio[i].clips.indices { l.audio[i].clips[k].id = UUID() } }
        let clips = l.video.flatMap(\.clips).filter { $0.title == nil }, tid = l.id; edit("Auto reframe") { $0.timelines.append(l); $0.active = $0.timelines.count - 1 }; let p = project
        return job("Reframing \(name)") { j in for (i, c) in clips.enumerated() { guard let (m, off) = p.source(c) else { continue }; let path = try await Task.detached { try await Subject.follow(m, from: c.inPoint + off, to: c.outPoint + off) { self.report(j, (Double(i) + $0) / Double(clips.count)) } }.value; self.quietly { p in guard let t = p.timelines.firstIndex(where: { $0.id == tid }) else { return }; p.timelines[t].update([c.id]) { x, _ in x.reframe = path } } } }
    }
    public func autoColor(_ ids: Set<UUID>) async { for id in ids { guard let c = line.find(id)?.clip, c.title == nil, let m = project.source(c)?.media, let g = await Media.thumbnail(m, at: c.source(at: c.duration / 2) + (project.source(c)?.offset ?? 0), height: 360) else { continue }; let a = Grade.auto(CIImage(cgImage: g)); set([id], "Auto color") { let t = $0.color.target; $0.color = a; $0.color.target = t } } }

    // MARK: Multicam

    public enum SyncBy: String { case sound, start }
    public func makeMulticam(_ ids: [UUID], name: String, by: SyncBy, audio: UUID? = nil) async throws -> UUID {
        let items = ids.compactMap(project.item).filter { $0.kind != .image }; guard items.count > 1 else { throw Problem("Select two or more recordings of the same thing.") }
        let off = by == .sound ? try await Sync.bySound(items) : items.map { _ in (offset: 0.0, confidence: 1.0) }, weak = zip(items, off).filter { $0.1.confidence < 0.08 }.map(\.0.name)
        // Time zero is when the first recording started; offsets are measured from there.
        let first = off.map { -$0.offset }.min() ?? 0; var m = Multicam(); m.name = name; let cams = zip(items, off).filter { $0.0.hasVideo } + zip(items, off).filter { !$0.0.hasVideo }
        m.angles = cams.map { Angle(mediaID: $0.0.id, name: $0.0.name, offset: $0.1.offset + first) }; m.duration = cams.map { $0.0.duration - $0.1.offset - first }.max() ?? 0
        // A separate audio recording is nearly always the board mix, so it wins.
        m.audioAngle = m.angles.firstIndex { a in audio.map { $0 == a.mediaID } ?? (project.item(a.mediaID)?.kind == .audio) } ?? m.angles.firstIndex { project.item($0.mediaID)?.hasAudio == true } ?? 0
        edit("Create multicam") { $0.multicams.append(m) }; if !weak.isEmpty { notice = "The sound didn't match well for \(weak.joined(separator: ", ")). Check that angle's sync." }; return m.id
    }
    /// While playing, cuts to a camera. While stopped, changes the camera for the clip under the playhead.
    public func camera(_ n: Int) {
        guard let c = line.video.flatMap(\.clips).last(where: { $0.multicamID != nil && $0.start <= time && $0.end > time }), let m = project.multicam(c.multicamID), m.angles.indices.contains(n), project.item(m.angles[n].mediaID)?.hasVideo == true else { return }
        if player.playing { cuts.append((time, n)); Look.liveAngle = n; liveAngle = n } else { set([c.id], "Switch camera") { $0.angle = n; $0.mask = nil; $0.reframe = nil } }
    }
    private func commitCuts() { let list = cuts, end = time; cuts = []; Look.liveAngle = nil; liveAngle = nil; if !list.isEmpty { switchCameras(list, until: end) } }
    public func switchCameras(_ list: [(Double, Int)], until end: Double) {
        editLine("Multicam cuts") { l in let list = list.sorted { $0.0 < $1.0 }
            for (i, (t, n)) in list.enumerated() { let a = l.snap(t), b = l.snap(i + 1 < list.count ? list[i + 1].0 : end); guard b > a else { continue }
                for r in l.video.indices where !l.video[r].locked { let cam = { (c: Clip) in c.multicamID != nil && c.start < b - 1e-6 && c.end > a + 1e-6 }; for t in [a, b] { let ids = Set(l.video[r].clips.filter(cam).map(\.id)); l.split(at: t, only: ids) }; for k in l.video[r].clips.indices where cam(l.video[r].clips[k]) { l.video[r].clips[k].angle = n; l.video[r].clips[k].mask = nil; l.video[r].clips[k].reframe = nil } } }
            // Neighbouring pieces on the same camera become one clip again.
            for r in l.video.indices { var out: [Clip] = []; for c in l.video[r].clips { if let p = out.last, p.multicamID != nil, p.multicamID == c.multicamID, p.angle == c.angle, abs(p.end - c.start) < 1e-5, abs(p.outPoint - c.inPoint) < 1e-4, p.color == c.color, p.scale == c.scale, p.speed == c.speed, p.ramp == c.ramp, p.motion == nil, c.motion == nil { out[out.count - 1].duration = c.end - p.start; out[out.count - 1].fadeOut = c.fadeOut } else { out.append(c) } }; l.video[r].clips = out } }
    }
}
