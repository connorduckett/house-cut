import Foundation
import CoreMedia

// The project file. Everything here is a plain value, so undo is a stack of copies and saving is JSON.

public enum MediaKind: String, Codable, Sendable { case video, audio, image }

public struct Word: Codable, Equatable, Sendable {
    public var text: String, start: Double, end: Double
    public init(text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

public struct MediaItem: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), name = "", path = "", kind = MediaKind.video, folder = ""
    public var duration = 0.0, width = 0, height = 0, fps = 0.0, channels = 0
    /// Set when macOS can't read the original and House Cut made a copy it can.
    public var playPath: String?
    public var words: [Word]?
    public init() {}
    public var url: URL { URL(fileURLWithPath: playPath ?? path) }
    public var hasVideo: Bool { kind != .audio }
    public var hasAudio: Bool { channels > 0 }
    public var online: Bool { FileManager.default.fileExists(atPath: playPath ?? path) }
}

public struct Angle: Codable, Equatable, Sendable {
    public var mediaID: UUID, name: String
    /// Source time = multicam time + offset.
    public var offset: Double
    public init(mediaID: UUID, name: String, offset: Double) { self.mediaID = mediaID; self.name = name; self.offset = offset }
}

public struct Multicam: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), name = "", angles: [Angle] = [], duration = 0.0, audioAngle = 0
    public init() {}
}

public struct RGB: Codable, Equatable, Hashable, Sendable {
    public var r = 0.0, g = 0.0, b = 0.0
    public init(_ r: Double = 0, _ g: Double = 0, _ b: Double = 0) { self.r = r; self.g = g; self.b = b }
}

public enum ColorTarget: String, Codable, CaseIterable, Sendable { case everything, subject, background }

public struct ColorSettings: Codable, Equatable, Hashable, Sendable {
    public var exposure = 0.0, contrast = 0.0, highlights = 0.0, shadows = 0.0
    public var temperature = 0.0, tint = 0.0, saturation = 0.0, vibrance = 0.0
    /// Wheels: colour offset per channel plus a master level, all centred on 0.
    public var lift = RGB(), gamma = RGB(), gain = RGB(), liftLevel = 0.0, gammaLevel = 0.0, gainLevel = 0.0
    public var lut = "", lutAmount = 1.0, target = ColorTarget.everything, enabled = true
    public init() {}
    public var isNeutral: Bool { var a = self; a.target = .everything; a.enabled = true; a.lutAmount = 1; return !enabled || a == ColorSettings() }
}

public enum MaskEffect: String, Codable, CaseIterable, Sendable { case cutout, blurBackground, dimBackground, monoBackground, none
    public var title: String { switch self { case .cutout: "Cut out background"; case .blurBackground: "Blur background"; case .dimBackground: "Dim background"; case .monoBackground: "Black and white background"; case .none: "Color only" } }
}

public struct MaskSettings: Codable, Equatable, Sendable {
    /// Mask movie in the renders folder. Its time 0 is `from` in the source file.
    public var file = "", from = 0.0, to = 0.0
    public var effect = MaskEffect.blurBackground, amount = 0.5, feather = 0.1, grow = 0.0, invert = false
    public init() {}
}

public struct FramePoint: Codable, Equatable, Sendable {
    /// Source time, centre of interest (0-1, top-left origin) and whether the view jumps here instead of gliding.
    public var t: Double, x: Double, y: Double, jump: Bool
    public init(t: Double, x: Double, y: Double, jump: Bool = false) { self.t = t; self.x = x; self.y = y; self.jump = jump }
}

public enum TitleStyle: String, Codable, CaseIterable, Sendable { case plain, bar, lowerThird
    public var title: String { switch self { case .plain: "Plain"; case .bar: "Text on a bar"; case .lowerThird: "Lower third" } }
}

public struct TitleSettings: Codable, Equatable, Hashable, Sendable {
    public var text = "Title", subtitle = "", size = 0.08, style = TitleStyle.plain, font = "Avenir Next", bold = true
    public var color = RGB(1, 1, 1), barColor = RGB(0.467, 0.216, 0.427), align = 0
    /// How the title arrives and leaves. A time of 0 picks one to suit the text.
    public var enter = TextMove.none, exit = TextMove.none, enterTime = 0.0, exitTime = 0.0
    public init() {}
}

public enum ChannelMode: String, Codable, CaseIterable, Sendable { case stereo, left, right, mono
    public var title: String { switch self { case .stereo: "Stereo"; case .left: "Left on both"; case .right: "Right on both"; case .mono: "Mono mix" } }
}

public enum VoiceMode: String, Codable, CaseIterable, Sendable { case enhance, isolate
    public var title: String { self == .enhance ? "Enhance speech" : "Isolate voice" }
}

public struct VoiceSettings: Codable, Equatable, Hashable, Sendable {
    public var mode = VoiceMode.enhance, amount = 100.0
    public init(mode: VoiceMode = .enhance, amount: Double = 100) { self.mode = mode; self.amount = amount }
}

public struct Clip: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), name = "", mediaID: UUID?, multicamID: UUID?, angle = 0
    /// Timeline seconds, except `inPoint`, which is source (or multicam) seconds.
    public var start = 0.0, duration = 0.0, inPoint = 0.0, speed = 1.0, enabled = true, linkID: UUID?
    // Picture. x and y are fractions of the frame; crop values are fractions of the source.
    public var scale = 1.0, x = 0.0, y = 0.0, rotation = 0.0, opacity = 1.0, fill = false, flip = false
    public var cropLeft = 0.0, cropTop = 0.0, cropRight = 0.0, cropBottom = 0.0
    public var color = ColorSettings(), mask: MaskSettings?, reframe: [FramePoint]?, title: TitleSettings?, motion: Motion?
    /// Changing speed. While this is set, `speed` isn't used.
    public var ramp: [RampPoint]?
    // Sound
    public var gain = 0.0, pan = 0.0, channelMode = ChannelMode.stereo, voice: VoiceSettings?
    // Both. `dissolve` blends in from the clip before.
    public var fadeIn = 0.0, fadeOut = 0.0, dissolve = 0.0
    public init() {}
    public var end: Double { start + duration }
    public var outPoint: Double { source(at: duration) }
}

public struct Track: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), name = "", clips: [Clip] = []
    /// `muted` hides a video track. `ripple` off keeps the track still when others ripple, for a music bed.
    public var muted = false, solo = false, locked = false, ripple = true, height = 56.0, gain = 0.0
    public init(name: String = "", height: Double = 56) { self.name = name; self.height = height }
}

public struct Marker: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), time = 0.0, name = ""
    public init(time: Double, name: String) { self.time = time; self.name = name }
}

public struct CaptionSettings: Codable, Equatable, Hashable, Sendable {
    public var on = false, size = 0.05, y = 0.86, maxWords = 7, upper = false, highlight = true
    public init() {}
}

public struct Timeline: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID(), name = "Timeline 1", width = 1920, height = 1080, fps = 29.97
    public var video: [Track] = [], audio: [Track] = [], markers: [Marker] = [], captions = CaptionSettings()
    /// True until the first clip lands, which then sets the frame size and rate.
    public var adoptsFirstClip = true
    public init(name: String = "Timeline 1") {
        self.name = name
        video = [Track(name: "V1"), Track(name: "V2")]; audio = [Track(name: "A1"), Track(name: "A2")]
    }
    public var duration: Double { (video + audio).flatMap(\.clips).map(\.end).max() ?? 0 }
    public var frameDuration: CMTime { Time.frame(fps) }
    public var frame: Double { frameDuration.seconds }
    public func snap(_ t: Double) -> Double { max(0, (t / frame).rounded()) * frame }
}

public struct Project: Codable, Equatable, Sendable {
    public var version = 1, media: [MediaItem] = [], multicams: [Multicam] = [], timelines = [Timeline()], active = 0
    public init() {}
    public var timeline: Timeline {
        get { timelines[min(max(active, 0), timelines.count - 1)] }
        set { timelines[min(max(active, 0), timelines.count - 1)] = newValue }
    }
    public func item(_ id: UUID?) -> MediaItem? { id.flatMap { i in media.first { $0.id == i } } }
    public func multicam(_ id: UUID?) -> Multicam? { id.flatMap { i in multicams.first { $0.id == i } } }

    /// The file a clip plays, and how far the clip's own time is from that file's time.
    public func source(_ c: Clip) -> (media: MediaItem, offset: Double)? {
        if let m = multicam(c.multicamID) { guard m.angles.indices.contains(c.angle), let i = item(m.angles[c.angle].mediaID) else { return nil }; return (i, m.angles[c.angle].offset) }
        return item(c.mediaID).map { ($0, 0) }
    }
    /// How much source there is to trim into. Titles and stills have no limit.
    public func available(_ c: Clip) -> Double {
        if let m = multicam(c.multicamID) { return m.duration }
        guard let m = item(c.mediaID), m.kind != .image else { return .infinity }; return m.duration
    }
}

public enum Time {
    public static let scale: CMTimeScale = 240_000
    /// Exact frame length, including the 1000/1001 rates.
    public static func frame(_ fps: Double) -> CMTime {
        let n = fps.rounded(.up); let f = max(1, n)
        if abs(fps - f * 1000 / 1001) < 0.005 { return CMTime(value: CMTimeValue(Double(scale) / f * 1.001 + 0.5), timescale: scale) }
        return CMTime(value: CMTimeValue(Double(scale) / max(1, fps) + 0.5), timescale: scale)
    }
    public static func cm(_ s: Double) -> CMTime { CMTime(value: CMTimeValue((s * Double(scale)).rounded()), timescale: scale) }
    public static func range(_ a: Double, _ b: Double) -> CMTimeRange { CMTimeRange(start: cm(a), end: cm(b)) }
    public static func code(_ t: Double, fps: Double) -> String {
        let f = max(1, Int(fps.rounded())), n = Int((max(0, t) / frame(fps).seconds + 0.001).rounded(.down))
        return String(format: "%02d:%02d:%02d:%02d", n / f / 3600, n / f / 60 % 60, n / f % 60, n % f)
    }
    public static func short(_ t: Double) -> String { let s = Int(max(0, t)); return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60) }
    /// "1:02:03.5", "62.5" or a number.
    public static func parse(_ v: Any?) -> Double? {
        if let n = v as? NSNumber { return n.doubleValue }
        guard let s = v as? String else { return nil }; var t = 0.0
        for p in s.split(separator: ":") { guard let x = Double(p) else { return nil }; t = t * 60 + x }; return s.isEmpty ? nil : t
    }
}

public struct Problem: LocalizedError, Equatable { public let errorDescription: String?; public init(_ s: String) { errorDescription = s } }

// MARK: Loading and partial changes

/// Values travel as JSON dictionaries here, so a project saved by an older version picks up defaults for anything added since,
/// and Claude can change one setting without restating the rest.
public enum JSON {
    public typealias Object = [String: Any]
    public static func object<T: Encodable>(_ v: T) -> Object { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(v))) as? Object ?? [:] }
    public static func value<T: Decodable>(_ t: T.Type, _ o: Any) throws -> T { try JSONDecoder().decode(t, from: JSONSerialization.data(withJSONObject: o)) }
    static func over(_ base: Object, _ top: Object) -> Object { base.merging(top) { a, b in if let a = a as? Object, let b = b as? Object { return over(a, b) }; return b } }

    static let clip = object(Clip()), mask = object(MaskSettings()), title = object(TitleSettings()), voice = object(VoiceSettings()), motion = object(Motion())
    static func fill(clip c: Object) -> Object {
        var c = over(clip, c)
        for (k, d) in [("mask", mask), ("title", title), ("voice", voice), ("motion", motion)] { if let v = c[k] as? Object { c[k] = over(d, v) } }
        return c
    }
    public static func project(_ data: Data) throws -> Project {
        guard var p = try JSONSerialization.jsonObject(with: data) as? Object, p["timelines"] != nil else { throw Problem("This isn't a House Cut project.") }
        if let v = p["version"] as? Int, v > Project().version { throw Problem("This project was made by a newer House Cut. Check for updates in Settings.") }
        p = over(object(Project()), p)
        let item = object(MediaItem()), cam = object(Multicam()), line = object(Timeline()), track = object(Track())
        p["media"] = (p["media"] as? [Object])?.map { over(item, $0) }; p["multicams"] = (p["multicams"] as? [Object])?.map { over(cam, $0) }
        p["timelines"] = (p["timelines"] as? [Object])?.map { t in
            var t = over(line, t)
            for k in ["video", "audio"] { t[k] = (t[k] as? [Object])?.map { r in var r = over(track, r); r["clips"] = (r["clips"] as? [Object])?.map(fill(clip:)); return r } }
            return t
        }
        var out = try value(Project.self, p); if out.timelines.isEmpty { out.timelines = [Timeline()] }; out.active = min(max(0, out.active), out.timelines.count - 1); return out
    }
    /// Applies some settings to a clip. Unknown names and wrong types are errors, not silently dropped.
    public static func change(_ c: Clip, _ set: Object) throws -> Clip {
        let optional = ["mask": mask, "title": title, "voice": voice, "motion": motion], fixed: Set = ["id", "linkID", "mediaID", "multicamID", "reframe", "ramp"]
        func known(_ k: String, _ d: Object, _ v: Any) throws { for (s, x) in v as? Object ?? [:] { guard let y = d[s] else { throw Problem("\"\(k)\" has no setting called \"\(s)\".") }; if let y = y as? Object { try known(s, y, x) } } }
        for (k, v) in set {
            if fixed.contains(k) { throw Problem("\"\(k)\" can't be set directly.") }
            guard let d = (clip[k] as? Object) ?? optional[k] else { if clip[k] == nil { throw Problem("A clip has no setting called \"\(k)\".") }; continue }
            try known(k, d, v)
        }
        var o = object(c); for (k, v) in set { if v is NSNull { o[k] = nil } else if let a = o[k] as? Object, let b = v as? Object { o[k] = over(a, b) } else { o[k] = v } }
        do { return try value(Clip.self, fill(clip: o)) } catch { throw Problem("Those settings couldn't be applied. Check the values: \(set)") }
    }
}

/// Where House Cut keeps rendered masks, cleaned-up audio, waveforms and saved workspaces.
public enum Folder {
    public static let home: URL = {
        if let p = ProcessInfo.processInfo.environment["HOUSECUT_HOME"], !p.isEmpty { return URL(fileURLWithPath: p) }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("House Cut")
    }()
    public static func sub(_ n: String) -> URL { let u = home.appendingPathComponent(n); try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]); return u }
    public static var renders: URL { sub("Renders") }
}
