import Foundation
import AVFoundation

/// Plays the timeline. Rebuilds behind the scenes when the edit changes, and only swaps the look when the cut hasn't.
@MainActor public final class Player: ObservableObject {
    public let av = AVPlayer()
    @Published public private(set) var time = 0.0
    @Published public private(set) var playing = false
    @Published public private(set) var missing: [String] = []
    public private(set) var lanes: [AudioLane] = []; public private(set) var rate: Float = 1
    /// Longest short side drawn in the viewer. Exports always use full size.
    public var quality = 1080 { didSet { key = "" } }
    public var onStop: (() -> Void)?
    private var built: Built?, key = "", job: Task<Void, Never>?, watch: Any?, seeking = false, want: Double?, frame = 1.0 / 30, ready: NSKeyValueObservation?

    public init() {
        av.actionAtItemEnd = .pause; av.automaticallyWaitsToMinimizeStalling = false
        watch = av.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 60), queue: .main) { [weak self] t in MainActor.assumeIsolated { guard let s = self, s.playing, t.isValid else { return }; s.time = min(max(0, t.seconds), s.duration); if (s.av.rate == 0 && !s.seeking && s.time > 0) || (s.rate > 0 && s.time >= s.duration - 0.001) { s.pause() } } }
    }
    public var duration: Double { built?.duration ?? 0 }

    /// What has to match for the current playback to be kept.
    private static func shape(_ p: Project, _ cams: Bool, _ q: Int) -> String {
        let l = p.timeline; var s = "\(l.id)|\(l.width)x\(l.height)@\(l.fps)|\(cams)|\(q)|"
        for (k, tracks) in [("v", l.video), ("a", l.audio)] { for t in tracks { s += k + (k == "v" && t.muted ? "-" : "+"); for c in t.clips { s += "\(c.start),\(c.duration),\(c.inPoint),\(c.speed),\(c.ramp.map { "\($0)" } ?? ""),\(c.mediaID?.uuidString.prefix(8) ?? "")\(c.multicamID?.uuidString.prefix(8) ?? ""),\(cams && k == "v" ? 0 : c.angle),\(c.enabled),\(c.dissolve),\(c.title != nil),\(c.mask?.file ?? "");"; if k == "a", let v = c.voice, let m = p.source(c)?.media { s += FileManager.default.fileExists(atPath: Voice.file(m, v).path) ? "\(v.mode)\(v.amount)" : "dry" } } } }
        return s + p.media.map { ($0.playPath ?? $0.path) + ($0.online ? "" : "?") }.joined()
    }
    public func show(_ p: Project, cams: Bool) {
        job?.cancel(); frame = p.timeline.frame
        job = Task { [weak self, quality] in
            try? await Task.sleep(for: .milliseconds(15)); guard !Task.isCancelled else { return }
            let l = p.timeline, size = Exporter.size(l, min(quality, min(l.width, l.height))), k = Self.shape(p, cams, quality)
            guard let b = try? await Builder.shared.build(p, BuildOptions(size: size, cams: cams)), !Task.isCancelled, let self else { return }
            self.missing = b.missing
            if k == self.key, let item = self.av.currentItem, self.lanes.count == b.lanes.count {
                for (old, new) in zip(self.lanes, b.lanes) { old.pieces = new.pieces; old.level = new.level }; item.videoComposition = b.video; self.built = Built(composition: b.composition, video: b.video, mix: b.mix, lanes: self.lanes, duration: b.duration, missing: b.missing); return
            }
            self.key = k; self.built = b; self.lanes = b.lanes; guard b.duration > 0 else { self.av.replaceCurrentItem(with: nil); self.time = 0; if self.playing { self.pause() }; return }
            let i = AVPlayerItem(asset: b.composition); i.videoComposition = b.video; i.audioMix = b.mix; i.seekingWaitsForVideoCompositionRendering = true
            let was = self.playing
            // A seek made before the item is ready can finish without drawing anything, so draw again once it is.
            self.ready = i.observe(\.status) { [weak self] x, _ in guard x.status == .readyToPlay else { return }; Task { @MainActor in guard let s = self, !s.playing, s.av.currentItem === x else { return }; s.jump(s.time) } }
            self.av.replaceCurrentItem(with: i); self.want = nil; self.seeking = false; self.jump(min(self.time, b.duration)); if was { self.av.rate = self.rate }
        }
    }
    /// Waits for a pending rebuild, for commands that need the result.
    public func settle() async { await job?.value }

    public func seek(_ t: Double) { let t = max(0, t); time = t; jump(t) }
    private func jump(_ t: Double) {
        want = min(t, max(0, duration - frame)); guard !seeking, av.currentItem != nil, let w = want else { return }; seeking = true; want = nil
        // Always finish one seek before starting the next, so scrubbing shows frames all the way along.
        av.seek(to: Time.cm(w), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in Task { @MainActor in guard let s = self else { return }; s.seeking = false; if let n = s.want { s.jump(n) } } }
    }
    public func play(rate r: Float = 1) { guard duration > 0, av.currentItem != nil else { return }; if time >= duration - frame, r > 0 { seek(0) }; rate = r; playing = true; av.rate = r }
    public func pause() { let was = playing; av.pause(); playing = false; rate = 1; for l in lanes { l.peakL = 0; l.peakR = 0 }; if was { onStop?() } }
    public func toggle() { playing ? pause() : play() }
    /// J and L: each press goes faster in that direction.
    public func shuttle(_ dir: Float) { let r = playing && rate * dir > 0 ? min(8, abs(rate) * 2) * dir : dir; play(rate: r) }
    /// Peaks since last asked, per audio track.
    /// One track's peaks since it was last asked.
    public func meter(_ track: Int) -> (Float, Float) { var m: (Float, Float) = (0, 0); for l in lanes where l.track == track { m = (max(m.0, l.peakL), max(m.1, l.peakR)); l.peakL = 0; l.peakR = 0 }; return m }
    public func meters(_ tracks: Int) -> [(Float, Float)] { var m = [(Float, Float)](repeating: (0, 0), count: tracks); for l in lanes where l.track < tracks { m[l.track] = (max(m[l.track].0, l.peakL), max(m[l.track].1, l.peakR)); l.peakL = 0; l.peakR = 0 }; return m }
}
