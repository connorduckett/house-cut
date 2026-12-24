import Foundation
import AVFoundation
import AppKit

/// What Claude can do in the open project. One JSON object per command; each edit is one undo step.
@MainActor public final class Commands {
    public typealias J = [String: Any]
    public static let guide = """
    One JSON object per command. Times are timeline seconds or "m:ss.s". Everything happens live in the open House Cut window, and each edit is one undo step.
    Clips, media and multicams go by the short id shown in "project", or by name when only one matches. "on" picks clips: an id, a list, a name, "V1"/"A2" (a whole track), "selected" or "all". Linked picture and sound move together unless "linked":false. Tracks are V1, V2 (higher is on top), A1, A2.

    {"do":"project"}                         everything on the timeline, the media bin and running jobs
    {"do":"new"}   {"do":"open","path":"..."}   {"do":"save","path":"..."}   path only needed the first time
    {"do":"import","paths":[files or folders],"folder":"bin folder","transcribe":true}
    {"do":"place","media":id,"at":0,"from":0,"to":30,"video":"V1","audio":"A1","insert":false}   insert true pushes later clips on every track along; false (the default) lays it over what is there on that track only. null leaves out picture or sound; with no "audio", sound for a clip above V1 goes to the first audio track with room. No "at" = end of timeline
    {"do":"title","text":"...","subtitle":"...","at":5,"length":5,"track":"V2","set":{"style":"plain|bar|lowerThird","size":0.08,"font":"Avenir Next","color":{"r":1,"g":1,"b":1},"align":-1|0|1,"enter":"none|fade|rise|slide|pop|wipe|words|type","exit":(same),"enterTime":0,"exitTime":0}}   enter and exit animate the text; a time of 0 suits it to the length
    {"do":"set","on":...,"set":{...}}        any clip setting: scale x y rotation opacity fill flip cropLeft/Top/Right/Bottom gain(dB) pan channelMode(stereo|left|right|mono) fadeIn fadeOut dissolve name enabled, "color":{exposure contrast highlights shadows temperature tint saturation vibrance (-1..1) lift gamma gain:{r,g,b} liftLevel gammaLevel gainLevel lut:path lutAmount target:everything|subject|background}, "mask":{effect:cutout|blurBackground|dimBackground|monoBackground|none amount feather grow invert}, "title":{...}. null clears mask, voice, title or motion. x and y are fractions of the frame from centre, y down
    {"do":"split","at":12.5,"on":...}   {"do":"delete","on":...,"ripple":true}   {"do":"cut","ranges":[[10,12.5],[40,41]]}   cut removes time from every track and closes up
    {"do":"trim","on":...,"edge":"start|end","by":-0.5,"ripple":true}   {"do":"move","on":...,"by":2 or "to":30,"tracks":1}   {"do":"moveRange","from":10,"to":20,"before":0}
    {"do":"speed","on":...,"speed":1.5}   {"do":"slip","on":...,"by":0.5}
    {"do":"zoom","on":...,"from":1,"to":1.15,"point":[0.5,0.4],"ease":"steady|smooth|start|stop"}   slow zoom over the whole clip, video, photo or title; point is the spot on the frame that stays still. Or "style":"zoomIn|zoomOut|left|right|up|down|none". For any other move, set "motion":{"from":{"scale":1,"x":0,"y":0},"to":{...},"ease":"smooth"}
    {"do":"ramp","on":id,"points":[[10,1],[10.4,0.4],[11,0.4],[11.4,1]]}   changing speed: timeline times as they are now, and the speed at each (0.1-10). Later clips move to fit. Or "style":"slow|fast|speedUp|settle","at":10.7,"speed":0.4. "points":[] goes back to normal
    {"do":"track","track":"A2","gain":-12,"mute":true,"solo":false,"lock":false,"ripple":false,"name":"Music"}   ripple false holds a music bed still while the rest is cut
    {"do":"text","from":0,"to":60}           what is said, as numbered words; [1.4s] marks a pause. Numbers change after every edit, so read again before the next one
    {"do":"cutText","words":[[12,18],[40,40]]} or "phrases":["you know"]   deletes those words and their picture   {"do":"moveText","words":[12,18],"before":3}
    {"do":"fixText","word":12,"text":"Ephesians"} ("" drops a stray word from the text and captions, not the sound)   {"do":"fillers"}   {"do":"pauses","over":1,"to":0.4}   {"do":"transcribe","media":id}
    {"do":"voice","on":...,"mode":"enhance|isolate|off","amount":100}
    {"do":"mask","on":id,"at":3,"point":[0.5,0.4],"effect":"blurBackground"}   point is on the finished frame, from the top left; leave it out to keep every person
    {"do":"autoColor","on":...}   {"do":"reframe","shape":"9:16|1:1|4:5|16:9"}   makes a new timeline that follows the speaker
    {"do":"multicam","media":[ids],"name":"Sunday","sync":"sound|start","audio":id}   {"do":"cameras","cuts":[[0,1],[12.5,2]],"until":60}   cameras count from 1
    {"do":"captions","on":true,"size":0.05,"y":0.86,"maxWords":7,"upper":false,"highlight":true}   {"do":"marker","at":10,"name":"Point 1"}
    {"do":"timeline","select":"name"} or "add":"name" or "rename":"..." or "width":1920,"height":1080,"fps":29.97
    {"do":"frame","at":12,"path":"/tmp/f.png"}   saves the finished frame so you can look at it   {"do":"loudness"}
    {"do":"export","path":"....mp4","format":"h264|hevc|prores422|prores422hq|prores4444|mkv|webm|gif|wav|aiff|m4a|alac|flac|mp3|opus|png|srt|vtt|txt","size":1080,"quality":0.7,"loudness":-16,"from":0,"to":60,"replace":false}
    {"do":"wait","seconds":60}               until transcripts, masks and other jobs finish   {"do":"play","at":0}  {"do":"stop"}  {"do":"seek","at":5}  {"do":"undo"}  {"do":"redo"}
    """
    let s: Store; public init(_ s: Store) { self.s = s }

    private func short(_ u: UUID) -> String { String(u.uuidString.prefix(8)).lowercased() }
    private func r(_ d: Double) -> Double { (d * 1000).rounded() / 1000 }
    private func need(_ c: J, _ k: String) throws -> Double { guard let t = Time.parse(c[k]) else { throw Problem("\"\(k)\" is missing or isn't a time.") }; return t }
    private func text(_ c: J, _ k: String) throws -> String { guard let t = c[k] as? String, !t.isEmpty else { throw Problem("\"\(k)\" is missing.") }; return t }
    private func path(_ p: String) -> URL { URL(fileURLWithPath: (p as NSString).expandingTildeInPath) }
    private func track(_ v: Any?, _ lane: Lane? = nil) throws -> TrackRef {
        guard let t = (v as? String)?.uppercased(), let n = Int(t.dropFirst()), n > 0, n < 100, let l: Lane = t.hasPrefix("V") ? .video : t.hasPrefix("A") ? .audio : nil, lane == nil || lane == l else { throw Problem("\(v ?? "That") isn't a track. Use V1, V2, A1, A2.") }; return TrackRef(l, n - 1)
    }
    private func media(_ v: Any?) throws -> UUID {
        guard let t = (v as? String)?.lowercased(), !t.isEmpty else { throw Problem("Say which media.") }; let all = s.project.media.map { ($0.id, $0.name) } + s.project.multicams.map { ($0.id, $0.name) }
        let hits = all.filter { short($0.0) == t || $0.0.uuidString.lowercased() == t }, named = hits.isEmpty ? all.filter { $0.1.lowercased() == t } : hits; guard named.count == 1 else { throw Problem(named.isEmpty ? "Nothing in the media bin matches \"\(t)\"." : "More than one item is called \"\(t)\". Use its id.") }; return named[0].0
    }
    private func clips(_ c: J) throws -> Set<UUID> {
        let l = s.line, all = l.refs.flatMap { l[$0].clips }; var out: Set<UUID> = []
        for v in (c["on"] as? [Any]) ?? [c["on"] as Any] {
            guard let t = (v as? String)?.lowercased(), !t.isEmpty else { throw Problem("Say which clips with \"on\".") }
            if t == "all" { out.formUnion(all.map(\.id)) } else if t == "selected" { out.formUnion(s.selection) } else if t.count <= 3, let r = try? track(t), l.has(r) { out.formUnion(l[r].clips.map(\.id)) }
            else { let h = all.filter { short($0.id) == t }, n = h.isEmpty ? all.filter { $0.name.lowercased() == t } : h; if n.isEmpty { throw Problem("No clip matches \"\(t)\".") }; out.formUnion(n.map(\.id)) }
        }
        guard !out.isEmpty else { throw Problem("No clips are selected.") }; return c["linked"] as? Bool == false ? out : l.linked(out)
    }

    public func run(_ c: J) async throws -> Any {
        let before = s.project; let out = try await act(c); await s.player.settle()
        if var o = out as? J { if s.project != before { o["length"] = r(s.line.duration) }; if let n = s.notice { o["notice"] = n; s.notice = nil }; return o }; return out
    }
    private func act(_ c: J) async throws -> Any {
        let ok: J = ["ok": true]
        switch try text(c, "do") {
        case "help": return Self.guide
        case "project": return describe()
        case "new": try guardSaved(c); s.new(); return ok
        case "open": try guardSaved(c); try s.open(path(text(c, "path"))); return describe()
        case "save": if let p = c["path"] as? String { var u = path(p); if u.pathExtension != "housecut" { u.appendPathExtension("housecut") }; if FileManager.default.fileExists(atPath: u.path), u != s.url, c["replace"] as? Bool != true { throw Problem("\(u.path) already exists. Pass \"replace\":true to write over it.") }; try s.save(to: u) } else { try s.save() }; return ["ok": true, "path": s.url?.path ?? ""]
        case "import":
            guard let p = c["paths"] as? [String], !p.isEmpty else { throw Problem("\"paths\" should list files or folders.") }; let (i, bad) = await s.add(p.map(path), folder: c["folder"] as? String ?? "", transcribe: c["transcribe"] as? Bool); s.notice = nil
            if i.isEmpty { throw Problem(bad.first ?? "Nothing there could be imported.") }; return ["media": i.map(item), "problems": bad]
        case "place":
            let id = try media(c["media"]), v: Int? = c["video"] is NSNull ? nil : try c["video"].map { try track($0, .video).index } ?? 0, a: Int? = c["audio"] is NSNull ? nil : try c["audio"].map { try track($0, .audio).index } ?? 0
            let ids = try s.place(id, at: Time.parse(c["at"]) ?? s.line.duration, from: Time.parse(c["from"]), to: Time.parse(c["to"]), video: v, audio: a, insert: c["insert"] as? Bool ?? false, stack: c["audio"] == nil); return ["clips": ids.compactMap(s.line.find).map { clip($0.clip, $0.ref) }]
        case "title":
            var o = c["set"] as? J ?? [:]; o["text"] = try text(c, "text"); o["subtitle"] = c["subtitle"] ?? ""; let t = try JSON.change({ var x = Clip(); x.title = TitleSettings(); return x }(), ["title": o]).title!
            let id = s.addTitle(t, at: try need(c, "at"), Time.parse(c["length"]) ?? 5, track: try c["track"].map { try track($0, .video).index }); return ["clip": short(id)]
        case "set":
            guard let v = c["set"] as? J, !v.isEmpty else { throw Problem("\"set\" should hold the settings to change.") }; let ids = try clips(c); if v.keys.contains(where: ["start", "duration", "inPoint", "speed", "ramp", "angle", "multicamID"].contains) { throw Problem("Use move, trim, slip, speed, ramp or cameras for timing.") }
            if v["voice"] is J { throw Problem("Use {\"do\":\"voice\"}.") }; if v["mask"] is J, ids.contains(where: { s.line.find($0).map { $0.ref.lane == .video && $0.clip.mask == nil } ?? false }) { throw Problem("Make the mask first with {\"do\":\"mask\"}.") }
            try s.edit("Change clips") { p in var bad: Error?; p.timeline.update(ids) { x, lane in var v = v; if lane == .audio { for k in ["mask", "title", "color"] { v[k] = nil } }; do { x = try JSON.change(x, v) } catch { bad = error } }; if let bad { throw bad } }; return ok
        case "split": let ids = c["on"] == nil ? nil : try clips(c); let t = try need(c, "at"); s.editLine("Split") { $0.split(at: t, only: ids) }; return ok
        case "delete": let ids = try clips(c), rip = c["ripple"] as? Bool ?? true; s.editLine("Delete") { rip ? $0.rippleRemove(ids) : $0.remove(ids) }; return ok
        case "cut": guard let v = c["ranges"] as? [[Any]] else { throw Problem("\"ranges\" should be a list of [from, to].") }; let x = try v.map { p -> (Double, Double) in guard p.count == 2, let a = Time.parse(p[0]), let b = Time.parse(p[1]), b > a else { throw Problem("Each range is [from, to].") }; return (a, b) }; s.editLine("Cut") { $0.extract(x) }; return ok
        case "trim": let ids = try clips(c), d = try need(c, "by"), e: Edge = try text(c, "edge") == "start" ? .leading : .trailing, room = { [p = s.project] in p.available($0) }; var moved = 0.0; s.editLine("Trim") { moved = $0.trim(ids, e, by: d, ripple: c["ripple"] as? Bool ?? true, room: room) }; return ["ok": true, "moved": r(moved)]
        case "move": let ids = try clips(c); guard let first = ids.compactMap({ s.line.find($0)?.clip.start }).min() else { return ok }; let d = Time.parse(c["to"]).map { $0 - first } ?? Time.parse(c["by"]) ?? 0; s.editLine("Move") { $0.move(ids, by: d, tracks: c["tracks"] as? Int ?? 0) }; return ok
        case "moveRange": let a = try need(c, "from"), b = try need(c, "to"), t = try need(c, "before"); s.editLine("Move range") { $0.moveRange(a, b, to: t) }; return ok
        case "speed": let ids = try clips(c), v = try need(c, "speed"); guard v >= 0.1, v <= 10 else { throw Problem("Speed goes from 0.1 to 10.") }; s.editLine("Speed") { $0.setSpeed(ids, v) }; return ok
        case "zoom":
            let ids = try clips(c), l = s.line; guard ids.contains(where: { l.find($0)?.ref.lane == .video }) else { throw Problem("Zooms need a picture or a title.") }; var m: Motion?
            let ease = try c["ease"].map { v -> Ease in guard let e = (v as? String).flatMap(Ease.init) else { throw Problem("Ease is steady, smooth, start or stop.") }; return e } ?? .steady
            if let t = c["style"] as? String { if t != "none" { guard let k = Motion.Preset(rawValue: t) else { throw Problem("Style is zoomIn, zoomOut, left, right, up, down or none.") }; m = k.motion; m!.ease = ease } }
            else { let a = Time.parse(c["from"]) ?? 1, b = try need(c, "to"), q = c["point"] as? [Double] ?? [0.5, 0.5]; guard a >= 0.1, b >= 0.1, a <= 10, b <= 10, q.count == 2 else { throw Problem("Sizes go from 0.1 to 10, and \"point\" is [across, down] from 0 to 1.") }; let p = CGPoint(x: q[0], y: q[1]); m = Motion(Framing(a, on: p), Framing(b, on: p), ease: ease) }
            s.editLine("Zoom") { $0.update(ids) { x, lane in if lane == .video { x.motion = m } } }; return ok
        case "ramp":
            let ids = try clips(c), l = s.line; guard let k = ids.compactMap(l.find).filter({ $0.clip.title == nil && s.project.source($0.clip)?.media.kind != .image }).sorted(by: { $0.ref.lane == .video && $1.ref.lane == .audio }).first?.clip else { throw Problem("Speed ramps need video or sound.") }
            guard ids.compactMap({ l.find($0)?.clip }).allSatisfy({ $0.id == k.id || ($0.linkID != nil && $0.linkID == k.linkID) }) else { throw Problem("Ramp one clip at a time.") }; let p: [(Double, Double)]
            if let t = c["style"] as? String { guard let q = RampPreset(rawValue: t) else { throw Problem("Style is slow, fast, speedUp or settle.") }; p = q.points(k, at: Time.parse(c["at"]) ?? k.start + k.duration / 2, speed: Time.parse(c["speed"])) }
            else { guard let v = c["points"] as? [[Any]] else { throw Problem("Give \"points\" as a list of [time, speed], or a \"style\".") }; p = try v.map { guard $0.count == 2, let t = Time.parse($0[0]), let x = Time.parse($0[1]) else { throw Problem("Each point is [time, speed].") }; return (t, x) }
                guard p.count != 1 else { throw Problem("A ramp needs two points or more. For one speed use {\"do\":\"speed\"}.") } }
            if let b = p.first(where: { !RampPoint.range.contains($0.1) }) { throw Problem("Speed goes from 0.1 to 10, not \(b.1).") }; if let b = p.first(where: { $0.0 < k.start - 0.05 || $0.0 > k.end + 0.05 }) { throw Problem("\(r(b.0)) is outside this clip, which runs from \(r(k.start)) to \(r(k.end)).") }
            s.editLine("Speed ramp") { $0.setRamp(ids, p) }; guard let n = s.line.find(k.id)?.clip else { return ok }; var o = clip(n, s.line.find(k.id)!.ref); o["ok"] = true
            if let m = s.project.source(n)?.media, m.kind == .video, m.fps * n.slowest < s.line.fps * 0.75 { o["note"] = "At \(r(n.slowest))x this \(r(m.fps)) fps footage repeats frames, so the slow part will look a little steppy. Footage shot at 60 fps or more slows down smoothly." }; return o
        case "slip": let ids = try clips(c), d = try need(c, "by"), room = { [p = s.project] in p.available($0) }; s.editLine("Slip") { $0.slip(ids, by: d, room: room) }; return ok
        case "track":
            let t = try track(c["track"]); s.editLine("Track settings") { l in l.ensure(t); if let v = c["gain"] as? Double { l[t].gain = v }; if let v = c["mute"] as? Bool { l[t].muted = v }; if let v = c["solo"] as? Bool { l[t].solo = v }; if let v = c["lock"] as? Bool { l[t].locked = v }; if let v = c["ripple"] as? Bool { l[t].ripple = v }; if let v = c["name"] as? String { l[t].name = v } }; return ok
        case "text":
            let all = s.project.spoken(), a = Time.parse(c["from"]) ?? 0, b = Time.parse(c["to"]) ?? .infinity; guard !all.isEmpty else { throw Problem(s.busy ? "Still transcribing. Use {\"do\":\"wait\"} first." : "Nothing on the timeline has been transcribed.") }
            var out: [String] = []; for p in Exporter.paragraphs(all) { let w = p.filter { $0.end > a && $0.start < b }; guard let f = w.first, let i = all.firstIndex(of: f) else { continue }; out.append("[\(Time.short(f.start))] " + w.enumerated().map { k, x in "\(i + k):" + (x.isPause ? String(format: "[%.1fs]", x.end - x.start) : x.text) }.joined(separator: " ")) }; return ["words": all.count, "text": out.joined(separator: "\n")]
        case "cutText":
            let all = s.project.spoken(); var x: [Range<Int>] = []
            if let w = c["words"] as? [[Int]] { x = try w.map { guard $0.count == 2, $0[0] <= $0[1], $0[0] >= 0, $0[1] < all.count else { throw Problem("Each entry is [first word, last word], from 0 to \(all.count - 1).") }; return $0[0]..<($0[1] + 1) } }
            for p in c["phrases"] as? [String] ?? [] { let f = find(p, all); if f.isEmpty { throw Problem("\"\(p)\" isn't said on the timeline.") }; x += f }; guard !x.isEmpty else { throw Problem("Give \"words\" or \"phrases\".") }
            s.editLine("Delete text") { $0.extract(x.map { Project.span(all, $0) }) }; return ["ok": true, "removed": x.map { all[$0].map(\.text).joined(separator: " ") }]
        case "moveText": let all = s.project.spoken(); guard let w = c["words"] as? [Int], w.count == 2, w[0] >= 0, w[0] <= w[1], w[1] < all.count, let b = c["before"] as? Int, b >= 0, b <= all.count, !(w[0]...(w[1] + 1)).contains(b) else { throw Problem("Give \"words\":[first,last] and \"before\", a word outside that range.") }; s.moveWords(all, w[0]..<(w[1] + 1), before: b); return ok
        case "fixText": let all = s.project.spoken(); guard let i = c["word"] as? Int, all.indices.contains(i), !all[i].isPause else { throw Problem("There's no word with that number.") }; guard let n = c["text"] as? String else { throw Problem("\"text\" is missing.") }; s.fixWord(all[i], n); return ok
        case "fillers": return ["ok": true, "removed": s.removeFillers()]
        case "pauses": return ["ok": true, "shortened": s.shortenPauses(over: Time.parse(c["over"]) ?? 1, to: Time.parse(c["to"]) ?? 0.4)]
        case "transcribe": let id = try media(c["media"]); await s.transcribe(id)?.value; try failure(); return ["words": s.project.item(id)?.words?.count ?? 0]
        case "voice":
            let ids = try clips(c), m = c["mode"] as? String ?? "enhance"; if m == "off" { s.voice(ids, nil); return ok }; guard let mode = VoiceMode(rawValue: m) else { throw Problem("Mode is enhance, isolate or off.") }
            await s.voice(ids, VoiceSettings(mode: mode, amount: min(100, max(0, c["amount"] as? Double ?? 100))))?.value; try failure(); return ok
        case "mask":
            let ids = try clips(c).filter { s.line.find($0)?.ref.lane == .video }; guard ids.count == 1, let id = ids.first, let x = s.line.find(id)?.clip else { throw Problem("Mask one video clip at a time.") }; let e = try c["effect"].map { v -> MaskEffect in guard let e = (v as? String).flatMap(MaskEffect.init) else { throw Problem("Unknown mask effect.") }; return e } ?? .blurBackground
            var p: CGPoint?; if let v = c["point"] as? [Double] { guard v.count == 2, let q = s.locate(CGPoint(x: v[0], y: v[1]), on: x) else { throw Problem("That point isn't on the clip.") }; p = q }
            await s.mask(id, point: p, at: Time.parse(c["at"]) ?? s.time, effect: e)?.value; try failure(); return ok
        case "autoColor": await s.autoColor(try clips(c).filter { s.line.find($0)?.ref.lane == .video }); return ok
        case "reframe":
            let k = try text(c, "shape"); guard let (w, h) = ["9:16": (1080, 1920), "1:1": (1080, 1080), "4:5": (1080, 1350), "16:9": (1920, 1080)][k] else { throw Problem("Shape is 9:16, 1:1, 4:5 or 16:9.") }; await s.reframe(width: w, height: h, name: c["name"] as? String ?? "\(s.line.name) \(k.replacingOccurrences(of: ":", with: "x"))").value; try failure(); return ["ok": true, "timeline": s.line.name]
        case "multicam":
            guard let m = c["media"] as? [Any] else { throw Problem("\"media\" should list the recordings.") }; let by = Store.SyncBy(rawValue: c["sync"] as? String ?? "sound") ?? .sound, id = try await s.makeMulticam(try m.map(media), name: c["name"] as? String ?? "Multicam", by: by, audio: try c["audio"].map(media)), v = s.project.multicam(id)!
            return ["multicam": short(id), "duration": r(v.duration), "audioCamera": v.audioAngle + 1, "cameras": v.angles.map { ["name": $0.name, "offset": r($0.offset)] }]
        case "cameras": guard let v = c["cuts"] as? [[Any]] else { throw Problem("\"cuts\" is a list of [time, camera].") }; let x = try v.map { p -> (Double, Int) in guard p.count == 2, let t = Time.parse(p[0]), let n = p[1] as? Int, n > 0 else { throw Problem("Each cut is [time, camera], and cameras count from 1.") }; return (t, n - 1) }
            guard let cam = s.line.video.flatMap(\.clips).compactMap({ s.project.multicam($0.multicamID) }).first else { throw Problem("There's no multicam clip on the timeline.") }; if let b = x.first(where: { $0.1 >= cam.angles.count }) { throw Problem("There's no camera \(b.1 + 1).") }; s.switchCameras(x, until: Time.parse(c["until"]) ?? s.line.duration); return ok
        case "captions": var o = c; o["do"] = nil; let k = JSON.object(CaptionSettings()); if let b = o.keys.first(where: { k[$0] == nil }) { throw Problem("Captions have no setting called \"\(b)\".") }; let n = try JSON.value(CaptionSettings.self, JSON.object(s.line.captions).merging(o) { $1 }); s.editLine("Captions") { $0.captions = n }; return ok
        case "marker": s.marker(try need(c, "at"), c["name"] as? String ?? ""); return ok
        case "timeline":
            if let n = c["select"] as? String { guard let i = s.project.timelines.firstIndex(where: { $0.name == n }) else { throw Problem("There's no timeline called \"\(n)\".") }; s.edit("Switch timeline") { $0.active = i } }
            if let n = c["add"] as? String { s.edit("New timeline") { $0.timelines.append(Timeline(name: n)); $0.active = $0.timelines.count - 1 } }; if let n = c["rename"] as? String { s.editLine("Rename") { $0.name = n } }
            if c["width"] != nil || c["height"] != nil || c["fps"] != nil { s.editLine("Timeline settings") { l in l.adoptsFirstClip = false; if let w = c["width"] as? Int { l.width = min(8192, max(16, w / 2 * 2)) }; if let h = c["height"] as? Int { l.height = min(8192, max(16, h / 2 * 2)) }; if let f = c["fps"] as? Double { l.fps = min(120, max(10, f)) } } }; return ok
        case "frame":
            let u = path(c["path"] as? String ?? NSTemporaryDirectory() + "housecut-frame.png"), i = try await Builder.shared.frame(s.project, at: Time.parse(c["at"]) ?? s.time, size: Exporter.size(s.line, min(720, min(s.line.width, s.line.height)))); guard let d = NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:]) else { throw Problem("The frame couldn't be saved.") }; try d.write(to: u); return ["path": u.path]
        case "loudness": if let v = try await Exporter.measure(s.project) { return ["lufs": r(v)] as J }; return ["lufs": "silent"]
        case "export":
            let u = path(try text(c, "path")); guard let f = Format(rawValue: c["format"] as? String ?? ["mov": "prores422"][u.pathExtension] ?? (u.pathExtension == "mp4" ? "h264" : u.pathExtension)) else { throw Problem("Say which \"format\".") }; if FileManager.default.fileExists(atPath: u.path), c["replace"] as? Bool != true { throw Problem("\(u.path) already exists. Pass \"replace\":true to write over it.") }
            var e = ExportSettings(f); e.size = c["size"] as? Int ?? 0; e.quality = c["quality"] as? Double ?? 0.7; e.loudness = c["loudness"] as? Double; e.from = Time.parse(c["from"]); e.to = Time.parse(c["to"]); let p = s.project, t = s.time; await s.job("Exporting \(u.lastPathComponent)") { [s] j in try await Exporter.run(p, e, to: u, at: t) { s.report(j, $0) } }.value; try failure(); return ["path": u.path]
        case "wait": let end = Date().addingTimeInterval(Time.parse(c["seconds"]) ?? 60); while s.busy, Date() < end { try await Task.sleep(for: .milliseconds(100)) }; return ["finished": !s.busy, "jobs": jobs()]
        case "play": if let t = Time.parse(c["at"]) { s.player.seek(t) }; s.player.play(); return ok
        case "stop": s.player.pause(); return ok
        case "seek": s.player.seek(try need(c, "at")); return ok
        case "select": s.selection = try clips(c); return ok
        case "undo": let n = s.undoName; s.undo(); return ["undid": n ?? "nothing"]
        case "redo": let n = s.redoName; s.redo(); return ["redid": n ?? "nothing"]
        case let x: throw Problem("There's no command called \"\(x)\". {\"do\":\"help\"} lists them.")
        }
    }
    private func guardSaved(_ c: J) throws { if s.dirty, c["discard"] as? Bool != true { throw Problem("The open project has unsaved changes. Save it first, or pass \"discard\":true.") } }
    private func failure() throws { if let j = s.jobs.last(where: { $0.error != nil }) { s.dismiss(j.id); throw Problem(j.error!) } }
    private func find(_ p: String, _ all: [Spoken]) -> [Range<Int>] {
        func bare(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }; let want = p.split(separator: " ").map { bare(String($0)) }.filter { !$0.isEmpty }, w = all.indices.filter { !all[$0].isPause }; guard !want.isEmpty, w.count >= want.count else { return [] }; var out: [Range<Int>] = [], i = 0
        while i + want.count <= w.count { if want.indices.allSatisfy({ bare(all[w[i + $0]].text) == want[$0] }) { out.append(w[i]..<(w[i + want.count - 1] + 1)); i += want.count } else { i += 1 } }; return out
    }
    private func jobs() -> [J] { s.jobs.map { ["title": $0.title, "progress": r($0.progress ?? 0), "error": $0.error ?? ""] } }
    private func item(_ m: MediaItem) -> J { var o: J = ["id": short(m.id), "name": m.name, "kind": m.kind.rawValue, "duration": r(m.duration), "path": m.path, "transcribed": m.words != nil]; if m.hasVideo { o["size"] = "\(m.width)x\(m.height)"; o["fps"] = m.fps }; if m.channels > 0 { o["channels"] = m.channels }; if !m.folder.isEmpty { o["folder"] = m.folder }; if !m.online { o["missing"] = true }; return o }
    private func clip(_ c: Clip, _ t: TrackRef) -> J {
        var o: J = ["id": short(c.id), "name": c.name, "track": t.name, "start": r(c.start), "end": r(c.end)]; if c.title == nil { o["from"] = r(c.inPoint) }; if let m = c.mediaID { o["media"] = short(m) }; if let m = c.multicamID { o["multicam"] = short(m); o["camera"] = c.angle + 1 }; if let l = c.linkID { o["link"] = short(l) }
        let base = JSON.object(Clip()), now = JSON.object(c), hide: Set = ["id", "name", "mediaID", "multicamID", "angle", "start", "duration", "inPoint", "linkID", "reframe", "ramp"]; for (k, v) in now where !hide.contains(k) { if let b = base[k], (b as AnyObject).isEqual(v) { continue }; o[k] = v }; if c.reframe != nil { o["reframed"] = true }; if c.ramped { o["ramp"] = c.ramp!.map { [r(c.start + c.local(of: $0.t)), r($0.speed)] } }; return o
    }
    private func describe() -> J {
        let l = s.line; return ["project": s.title, "saved": !s.dirty, "path": s.url?.path ?? "", "timeline": ["name": l.name, "size": "\(l.width)x\(l.height)", "fps": l.fps, "length": r(l.duration), "captions": l.captions.on, "markers": l.markers.map { ["at": r($0.time), "name": $0.name] }] as J, "timelines": s.project.timelines.map(\.name), "playhead": r(s.time),
            "tracks": l.refs.map { t -> J in let k = l[t]; return ["track": t.name, "name": k.name, "gain": k.gain, "muted": k.muted, "solo": k.solo, "locked": k.locked, "ripple": k.ripple, "clips": k.clips.map { clip($0, t) }] }, "media": s.project.media.map(item), "multicams": s.project.multicams.map { ["id": short($0.id), "name": $0.name, "duration": r($0.duration), "cameras": $0.angles.map(\.name)] as J }, "selected": s.selection.map(short), "jobs": jobs()]
    }
}

// MARK: The connection

/// A socket only this Mac user can open. `HouseCut ctl '<json>'` and `HouseCut mcp` are its clients.
public enum Link {
    public static var path: String { let p = Folder.sub("").appendingPathComponent("control.sock").path; return p.utf8.count < 100 ? p : "/tmp/housecut-\(getuid()).sock" }
    private static func dial(_ f: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0); guard fd >= 0 else { return nil }; var a = sockaddr_un(); a.sun_family = sa_family_t(AF_UNIX); let b = Array(path.utf8); withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: b) }
        var one: Int32 = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4); let r = withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }; if r != 0 { close(fd); return nil }; return fd
    }
    private static func read(_ fd: Int32) -> Data { var d = Data(), b = [UInt8](repeating: 0, count: 65536); while d.count < 16 << 20 { let n = Darwin.read(fd, &b, b.count); if n <= 0 { break }; d.append(contentsOf: b[0..<n]); if b[n - 1] == 10 { break } }; return d }
    private static func write(_ fd: Int32, _ d: Data) { d.withUnsafeBytes { p in var i = 0; while i < d.count { let n = Darwin.write(fd, p.baseAddress! + i, d.count - i); if n <= 0 { break }; i += n } } }
    private static var server: Int32 = -1

    @MainActor public static func serve(_ c: Commands) {
        guard server < 0 else { return }; if let fd = dial(connect) { close(fd); return }   // another copy already answers
        unlink(path); guard let fd = dial(bind) else { return }; chmod(path, 0o600); listen(fd, 8); server = fd
        Thread.detachNewThread { while true { let k = accept(fd, nil, nil); if k < 0 { if errno == EINTR { continue }; return }; var u: uid_t = 0, g: gid_t = 0; guard getpeereid(k, &u, &g) == 0, u == getuid() else { close(k); continue }; var one: Int32 = 1; setsockopt(k, SOL_SOCKET, SO_NOSIGPIPE, &one, 4)
            Thread.detachNewThread { let d = read(k); Task { @MainActor in let out = await answer(c, d); DispatchQueue.global().async { write(k, out + Data([10])); close(k) } } } } }
    }
    public static func stop() { if server >= 0 { close(server); server = -1; unlink(path) } }
    @MainActor public static func answer(_ c: Commands, _ d: Data) async -> Data {
        var o: Any; do { guard let j = try JSONSerialization.jsonObject(with: d) as? Commands.J else { throw Problem("Send one JSON object.") }; o = try await c.run(j) } catch { o = ["error": (error as? Problem)?.errorDescription ?? error.localizedDescription] }
        if let s = o as? String { o = ["help": s] }; return (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{\"error\":\"The answer couldn't be written.\"}".utf8)
    }
    /// Sends one command to the running app, opening it if needed.
    public static func send(_ d: Data) throws -> Data {
        var fd = dial(connect); if fd == nil { let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/open"); p.arguments = ["-g", "-b", "org.housecut.HouseCut"]; try? p.runToEnd(); for _ in 0..<60 where fd == nil { usleep(250_000); fd = dial(connect) } }
        guard let fd else { throw Problem("House Cut isn't answering. Open it, and check Settings > Claude.") }; write(fd, d.filter { $0 != 10 } + Data([10]))
        let slow = DispatchWorkItem { FileHandle.standardError.write(Data("Still waiting for House Cut. If macOS is asking whether it can use a folder, someone at the Mac needs to answer.\n".utf8)) }; DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: slow); let r = read(fd); slow.cancel(); close(fd); guard !r.isEmpty else { throw Problem("House Cut closed before answering.") }; return r
    }
    /// Runs as an MCP server on stdin and stdout, so Claude can add House Cut as a tool.
    public static func mcp(version: String) {
        func reply(_ id: Any, _ r: Any) { if let d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "result": r]) { FileHandle.standardOutput.write(d + Data([10])) } }
        while let l = readLine() { guard let m = try? JSONSerialization.jsonObject(with: Data(l.utf8)) as? Commands.J, let id = m["id"], let k = m["method"] as? String else { continue }; let p = m["params"] as? Commands.J ?? [:]
            switch k {
            case "initialize": reply(id, ["protocolVersion": p["protocolVersion"] ?? "2025-06-18", "capabilities": ["tools": [:] as Commands.J], "serverInfo": ["name": "House Cut", "version": version]])
            case "tools/list": reply(id, ["tools": [["name": "housecut", "description": "Edits video and audio in the House Cut app that is open on this Mac.\n\n" + MainActor.assumeIsolated { Commands.guide }, "inputSchema": ["type": "object", "properties": ["command": ["type": "object", "description": "One command, such as {\"do\":\"project\"}"]], "required": ["command"]] as Commands.J] as Commands.J]])
            case "tools/call":
                do { guard let c = (p["arguments"] as? Commands.J)?["command"] as? Commands.J else { throw Problem("\"command\" should be a JSON object.") }; let r = try send(JSONSerialization.data(withJSONObject: c)), o = try JSONSerialization.jsonObject(with: r) as? Commands.J; var out: [Commands.J] = [["type": "text", "text": String(decoding: r, as: UTF8.self)]]
                    if c["do"] as? String == "frame", let f = o?["path"] as? String, let d = FileManager.default.contents(atPath: f) { out.append(["type": "image", "data": d.base64EncodedString(), "mimeType": "image/png"]) }; reply(id, ["content": out, "isError": o?["error"] != nil])
                } catch { reply(id, ["content": [["type": "text", "text": error.localizedDescription]], "isError": true]) }
            default: if let d = try? JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "Not supported"]]) { FileHandle.standardOutput.write(d + Data([10])) }
            } }
    }
}
