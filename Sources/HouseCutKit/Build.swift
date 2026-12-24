import Foundation
import AVFoundation
import MediaToolbox

// Turns a timeline into something AVFoundation can play or export.

/// Gain, fades, channel choice, pan and metering for one audio lane, applied sample by sample.
public final class AudioLane {
    struct Piece { var start, end, fadeIn, fadeOut: Double, gain: Float, mode: ChannelMode, pan: Float }
    private var held: [Piece] = [], lock = os_unfair_lock_s()
    /// Safe to replace while playing.
    var pieces: [Piece] { get { os_unfair_lock_lock(&lock); defer { os_unfair_lock_unlock(&lock) }; return held } set { os_unfair_lock_lock(&lock); held = newValue; os_unfair_lock_unlock(&lock) } }
    /// Changed live by the mixer, without rebuilding.
    public var level: Float = 1, peakL: Float = 0, peakR: Float = 0
    public let track: Int; private var rate = 48000.0
    init(track: Int) { self.track = track }

    func tap() -> MTAudioProcessingTap? {
        var cb = MTAudioProcessingTapCallbacks(version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(self).toOpaque(),
            init: { _, info, out in out.pointee = info }, finalize: { Unmanaged<AudioLane>.fromOpaque(MTAudioProcessingTapGetStorage($0)).release() },
            prepare: { t, _, f in Unmanaged<AudioLane>.fromOpaque(MTAudioProcessingTapGetStorage(t)).takeUnretainedValue().rate = f.pointee.mSampleRate }, unprepare: nil,
            process: { t, n, _, buf, got, flags in
                var r = CMTimeRange(); guard MTAudioProcessingTapGetSourceAudio(t, n, buf, flags, &r, got) == noErr else { return }
                Unmanaged<AudioLane>.fromOpaque(MTAudioProcessingTapGetStorage(t)).takeUnretainedValue().run(UnsafeMutableAudioBufferListPointer(buf), got.pointee, r.start.seconds) })
        var t: MTAudioProcessingTap?; return MTAudioProcessingTapCreate(kCFAllocatorDefault, &cb, kMTAudioProcessingTapCreationFlag_PostEffects, &t) == noErr ? t : nil
    }
    private func run(_ b: UnsafeMutableAudioBufferListPointer, _ n: CMItemCount, _ t0: Double) {
        guard n > 0, let l = b.first?.mData?.assumingMemoryBound(to: Float.self) else { return }
        // Non-interleaved is what taps deliver; one interleaved stereo buffer is handled too.
        let pieces = pieces, inter = b.count == 1 && b[0].mNumberChannels > 1, step = inter ? Int(b[0].mNumberChannels) : 1, r: UnsafeMutablePointer<Float>? = inter ? l + 1 : b.count > 1 ? b[1].mData?.assumingMemoryBound(to: Float.self) : nil
        var k = pieces.firstIndex { $0.end > t0 } ?? pieces.count, pl: Float = 0, pr: Float = 0; let dt = 1 / rate, lev = level
        for i in 0..<n {
            let t = t0.isFinite ? t0 + Double(i) * dt : 0, j = i * step; while k < pieces.count, t >= pieces[k].end { k += 1 }
            guard k < pieces.count, t >= pieces[k].start - dt else { l[j] = 0; r?[j] = 0; continue }
            let p = pieces[k]; var g = p.gain * lev; let a = t - p.start, z = p.end - t
            if a < p.fadeIn { g *= Float(sin(max(0, a) / p.fadeIn * .pi / 2)) }; if z < p.fadeOut { g *= Float(sin(max(0, z) / p.fadeOut * .pi / 2)) }
            var x = l[j], y = r?[j] ?? x
            switch p.mode { case .stereo: break; case .left: y = x; case .right: x = y; case .mono: x = (x + y) / 2; y = x }
            x *= g * min(1, 1 - p.pan); y *= g * min(1, 1 + p.pan); l[j] = x; r?[j] = y; pl = max(pl, abs(x)); pr = max(pr, abs(y))
        }
        peakL = max(peakL, pl); peakR = max(peakR, r == nil ? pl : pr)
    }
}

public struct Built {
    public let composition: AVMutableComposition, video: AVMutableVideoComposition?, mix: AVMutableAudioMix, lanes: [AudioLane], duration: Double
    /// Clips whose file is missing or unreadable, by name.
    public let missing: [String]
}

public struct BuildOptions {
    public var size: CGSize?, deep = false, clear = false, cams = false, picture = true, only: (Double, Double)?
    public init(size: CGSize? = nil, deep: Bool = false, clear: Bool = false, cams: Bool = false, picture: Bool = true) { self.size = size; self.deep = deep; self.clear = clear; self.cams = cams; self.picture = picture }
}

public actor Builder {
    public static let shared = Builder()
    private struct Loaded { let asset: AVURLAsset, video: AVAssetTrack?, audio: AVAssetTrack?, videoRange, audioRange: CMTimeRange, turn: CGImagePropertyOrientation, format: String }
    private var cache: [String: Loaded] = [:]
    private func load(_ u: URL) async throws -> Loaded {
        let k = u.path + Media.key(u); if let l = cache[k] { return l }
        let a = Media.asset(u), t = try await a.load(.tracks), v = t.first { $0.mediaType == .video }, s = t.first { $0.mediaType == .audio }; var turn = CGImagePropertyOrientation.up
        if let m = try await v?.load(.preferredTransform) { let d = Int((atan2(m.b, m.a) * 180 / .pi).rounded()); turn = d == 90 ? .right : abs(d) == 180 ? .down : d == -90 ? .left : .up }
        let d = try await s?.load(.formatDescriptions).first?.audioStreamBasicDescription, format = d.map { "\($0.mSampleRate) \($0.mChannelsPerFrame) \($0.mFormatID) \($0.mFormatFlags) \($0.mBitsPerChannel)" } ?? ""
        let l = Loaded(asset: a, video: v, audio: s, videoRange: try await v?.load(.timeRange) ?? .zero, audioRange: try await s?.load(.timeRange) ?? .zero, turn: turn, format: format); cache[k] = l; return l
    }

    /// One layer of the timeline spread over two composition tracks, so neighbours can overlap in a dissolve.
    private struct Pair { var tracks: [AVMutableCompositionTrack] = [], ends = [-1.0, -1.0] }

    /// Puts a clip's source on a track, `shift` being file time minus clip time. A ramp goes in as short stretches, each at its own steady speed.
    private func insert(_ t: AVMutableCompositionTrack, _ src: AVAssetTrack, _ have: CMTimeRange, _ c: Clip, shift: Double, extra: Double = 0, step: Double) throws -> Bool {
        var any = false; for (a, b) in c.pieces(c.duration + extra, step: step) { let x = c.source(at: a) + shift, y = c.source(at: b) + shift; if try insert(t, src, have, x, y, at: c.start + a, speed: (y - x) / (b - a)) { any = true } }; return any
    }
    /// Puts source seconds [a, b) at timeline time `at`. Parts outside the file are left empty.
    private func insert(_ t: AVMutableCompositionTrack, _ src: AVAssetTrack, _ have: CMTimeRange, _ a: Double, _ b: Double, at: Double, speed: Double) throws -> Bool {
        let lo = max(a, have.start.seconds), hi = min(b, have.end.seconds); guard hi - lo > 0.001 else { return false }
        let r = Time.range(lo, hi), s = Time.cm(at + (lo - a) / speed); if t.timeRange.end.isValid, s > t.timeRange.end { t.insertEmptyTimeRange(CMTimeRange(start: t.timeRange.end, end: s)) }
        try t.insertTimeRange(r, of: src, at: s); if speed != 1 { t.scaleTimeRange(CMTimeRange(start: s, duration: r.duration), toDuration: Time.cm(at + (hi - a) / speed) - s) }; return true
    }

    /// A stretch of sound for the timeline: seconds `a` to `b` of a clip, from a file at `src`.
    private struct Run { let file: Loaded, src: AVAssetTrack, a, b, from, to: Double }
    /// Sound at any other speed than normal is stretched here first. The parts at normal speed come straight from the file.
    private func runs(_ u: URL, _ l: Loaded, _ src: AVAssetTrack, _ c: Clip, shift: Double, extra: Double) async -> [Run] {
        let len = c.duration + extra; func own(_ a: Double, _ b: Double) -> Run { Run(file: l, src: src, a: a, b: b, from: c.source(at: a) + shift, to: c.source(at: b) + shift) }
        guard c.ramped || c.speed != 1 else { return [own(0, len)] }; let (a, b) = Stretch.zone(c, len)
        guard b - a <= Stretch.longest, let f = try? await Stretch.render(u, c, a, b, shift: shift, have: l.audioRange, joins: b < len - 1e-4), let r = try? await load(f), let s = r.audio else { return c.pieces(len, step: 0.1).map { own($0.0, $0.1) } }
        return (a > 1e-4 ? [own(0, a)] : []) + [Run(file: r, src: s, a: a, b: b, from: 0, to: b - a)] + (b < len - 1e-4 ? [own(b, len)] : [])
    }

    public func build(_ p: Project, _ opt: BuildOptions = .init()) async throws -> Built {
        let line = p.timeline, dur = line.duration, comp = AVMutableComposition(); var missing: [String] = [], layers: [(Double, Double, Layer)] = [], lanes: [AudioLane] = [], params: [AVMutableAudioMixInputParameters] = [], nextID: CMPersistentTrackID = 1
        func track(_ m: AVMediaType) -> AVMutableCompositionTrack { defer { nextID += 1 }; return comp.addMutableTrack(withMediaType: m, preferredTrackID: nextID)! }
        guard dur > 0 else { return Built(composition: comp, video: nil, mix: AVMutableAudioMix(), lanes: [], duration: 0, missing: []) }
        /// Extra tail each clip needs so the next one can dissolve over it.
        func tail(_ c: Clip, _ next: Clip?) -> Double { guard let n = next, n.dissolve > 0, abs(n.start - c.end) < line.frame / 2 else { return 0 }; return min(n.dissolve, n.duration, max(0, p.available(c).isInfinite ? .infinity : c.local(of: p.available(c)) - c.duration)) }

        // A tiny black clip under everything keeps time running when there's only a title or a still.
        if opt.picture { let blank = try await load(Self.blank()), t = track(.video); if let v = blank.video { try t.insertTimeRange(blank.videoRange, of: v, at: .zero); t.scaleTimeRange(blank.videoRange, toDuration: Time.cm(dur)) } }

        if opt.picture { for (n, tr) in line.video.enumerated() where !tr.muted {
            var pair = Pair(), masks = Pair(), flip = 0; let cs = tr.clips.filter(\.enabled)
            for (i, c) in cs.enumerated() {
                let extra = tail(c, i + 1 < cs.count ? cs[i + 1] : nil), end = c.end + extra
                if c.title != nil { layers.append((c.start, end, Layer(clip: c, track: nil, mask: nil, angle: n))); continue }
                // While choosing cameras, every angle plays.
                if opt.cams, let m = p.multicam(c.multicamID) {
                    for (k, a) in m.angles.enumerated() { guard let it = p.item(a.mediaID), it.hasVideo, let l = try? await load(it.url), let v = l.video else { continue }; let t = track(.video)
                        if try insert(t, v, l.videoRange, c, shift: a.offset, step: 0.05) { layers.append((c.start, c.end, Layer(clip: c, track: t.trackID, mask: nil, turn: l.turn, offset: a.offset, angle: k))) } }
                    continue
                }
                guard let (m, off) = p.source(c) else { missing.append(c.name); continue }
                if m.kind == .image { if m.online { layers.append((c.start, end, Layer(clip: c, track: nil, mask: nil, still: m.path))) } else { missing.append(m.name) }; continue }
                guard m.online, let l = try? await load(m.url), let v = l.video else { missing.append(m.name); continue }
                while pair.tracks.count <= flip { pair.tracks.append(track(.video)) }
                if pair.ends[flip] > c.start + 1e-4 { flip = 1 - flip; while pair.tracks.count <= flip { pair.tracks.append(track(.video)) } }
                guard try insert(pair.tracks[flip], v, l.videoRange, c, shift: off, extra: extra, step: 0.05) else { continue }; pair.ends[flip] = end
                var layer = Layer(clip: c, track: pair.tracks[flip].trackID, mask: nil, turn: l.turn, offset: off)
                if let k = c.mask, !k.file.isEmpty { let u = Folder.renders.appendingPathComponent(k.file)
                    if FileManager.default.fileExists(atPath: u.path), let ml = try? await load(u), let mv = ml.video { while masks.tracks.count <= flip { masks.tracks.append(track(.video)) }
                        if try insert(masks.tracks[flip], mv, ml.videoRange, c, shift: off - k.from, extra: extra, step: 0.05) { layer.mask = masks.tracks[flip].trackID } } else { missing.append("\(c.name) mask") } }
                layers.append((c.start, end, layer))
            }
        } }

        let solo = line.audio.contains(where: \.solo)
        for (n, tr) in line.audio.enumerated() {
            // One hidden lane per sound format: a track that changes format partway goes silent on export. More when clips overlap in a dissolve.
            var tracks: [AVMutableCompositionTrack] = [], ends: [Double] = [], formats: [String] = [], mine: [AudioLane] = []; let cs = tr.clips.filter(\.enabled)
            func lane(_ f: String, _ start: Double) -> Int {
                if let k = ends.indices.first(where: { formats[$0] == f && ends[$0] <= start + 1e-4 }) { return k }; let t = track(.audio), l = AudioLane(track: n), q = AVMutableAudioMixInputParameters(track: t); l.level = tr.muted || (solo && !tr.solo) ? 0 : Float(pow(10, tr.gain / 20)); q.audioTapProcessor = l.tap(); q.audioTimePitchAlgorithm = .spectral; params.append(q); tracks.append(t); ends.append(-1); formats.append(f); mine.append(l); return mine.count - 1
            }
            for (i, c) in cs.enumerated() {
                guard let (m, off) = p.source(c) else { missing.append(c.name); continue }; guard m.hasAudio else { continue }
                var u = m.url; if let v = c.voice { let e = Voice.file(m, v); if FileManager.default.fileExists(atPath: e.path) { u = e } }
                guard m.online, let l = try? await load(u), let a = l.audio else { missing.append(m.name); continue }
                let prev = i > 0 ? cs[i - 1] : nil, next = i + 1 < cs.count ? cs[i + 1] : nil, extra = tail(c, next)
                var used: [String: Int] = [:]
                for r in await runs(u, l, a, c, shift: off, extra: extra) {
                    let k = used[r.file.format] ?? lane(r.file.format, c.start); if try insert(tracks[k], r.src, r.file.audioRange, r.from, r.to, at: c.start + r.a, speed: (r.to - r.from) / (r.b - r.a)) { used[r.file.format] = k }
                }; guard !used.isEmpty else { continue }; for k in used.values { ends[k] = c.end + extra }
                // Cuts between unrelated sound get a few milliseconds of fade so they never click.
                func joined(_ x: Clip?, _ y: Clip?) -> Bool { guard let x, let y else { return false }; return x.mediaID == y.mediaID && x.multicamID == y.multicamID && x.angle == y.angle && x.voice == y.voice && abs(x.end - y.start) < 1e-4 && abs(x.outPoint - y.inPoint) < 1e-3 && x.gain == y.gain && x.ramped == y.ramped }
                let soft = 0.004
                for k in used.values { mine[k].pieces.append(.init(start: c.start, end: c.end + extra, fadeIn: max(c.fadeIn, c.dissolve, joined(prev, c) ? 0 : soft), fadeOut: max(c.fadeOut, extra, joined(c, next) ? 0 : soft), gain: Float(pow(10, c.gain / 20)), mode: c.channelMode, pan: Float(c.pan))) }
            }
            lanes += mine
        }

        let mix = AVMutableAudioMix(); mix.inputParameters = params; var video: AVMutableVideoComposition?
        if opt.picture {
            let vc = AVMutableVideoComposition(); vc.renderSize = opt.size ?? CGSize(width: line.width, height: line.height); vc.frameDuration = line.frameDuration; vc.customVideoCompositorClass = opt.deep ? DeepCompositor.self : Compositor.self
            vc.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2; vc.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2; vc.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
            let caps = line.captions.on ? p.captionLines().map { Caption(start: $0.start, end: $0.end, words: $0.words.map { ($0.text, $0.start, $0.end) }) } : []
            let cuts = Set(([0, dur] + layers.flatMap { [$0.0, $0.1] }).filter { $0 >= 0 && $0 <= dur }.map { Time.cm($0).value }).sorted(); var ins: [Instruction] = [], from = 0, cap = 0; let sorted = layers.enumerated().sorted { $0.element.0 < $1.element.0 }; var open: [(Int, (Double, Double, Layer))] = []
            for (a, b) in zip(cuts, cuts.dropFirst()) {
                let s = Double(a) / Double(Time.scale), e = Double(b) / Double(Time.scale), m = (s + e) / 2
                while from < sorted.count, sorted[from].element.0 < m { open.append((sorted[from].offset, sorted[from].element)); from += 1 }; open.removeAll { $0.1.1 <= m }
                while cap < caps.count, caps[cap].end <= s { cap += 1 }
                ins.append(Instruction(CMTimeRange(start: CMTime(value: a, timescale: Time.scale), end: CMTime(value: b, timescale: Time.scale)), open.sorted { $0.0 < $1.0 }.map(\.1.2), captions: Array(caps[cap...].prefix { $0.start < e }), look: line.captions, clear: opt.clear, cams: opt.cams ? (open.compactMap { p.multicam($0.1.2.clip.multicamID)?.angles.count }.max() ?? 0) : 0))
            }
            vc.instructions = ins; video = vc
        }
        return Built(composition: comp, video: video, mix: mix, lanes: lanes, duration: dur, missing: Array(Set(missing)).sorted())
    }

    private static func blank() async throws -> URL {
        let u = Folder.renders.appendingPathComponent("blank.mov"); if FileManager.default.fileExists(atPath: u.path) { return u }
        let t = Folder.renders.appendingPathComponent("blank-\(UUID().uuidString).mov"), w = try AVAssetWriter(outputURL: t, fileType: .mov), i = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
        let a = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: i, sourcePixelBufferAttributes: nil); w.add(i); w.startWriting(); w.startSession(atSourceTime: .zero); var b: CVPixelBuffer?
        CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &b); if let b { CVPixelBufferLockBaseAddress(b, []); memset(CVPixelBufferGetBaseAddress(b), 0, CVPixelBufferGetDataSize(b)); CVPixelBufferUnlockBaseAddress(b, []); for k in 0..<2 { while !i.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }; a.append(b, withPresentationTime: CMTime(value: CMTimeValue(k), timescale: 1)) } }
        i.markAsFinished(); w.endSession(atSourceTime: CMTime(value: 2, timescale: 1)); await w.finishWriting(); try? FileManager.default.moveItem(at: t, to: u); return u
    }

    /// One finished frame.
    public func frame(_ p: Project, at t: Double, size: CGSize? = nil) async throws -> CGImage {
        let b = try await build(p, BuildOptions(size: size)); guard let v = b.video else { throw Problem("The timeline is empty.") }
        let g = AVAssetImageGenerator(asset: b.composition); g.videoComposition = v; g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: Time.cm(min(max(0, t), max(0, b.duration - p.timeline.frame)))).image
    }
}
