import Foundation
import CoreImage

// Change over time inside a clip: camera moves, speed ramps and animated titles.

// MARK: Camera moves

public enum Ease: String, Codable, CaseIterable, Sendable { case steady, smooth, start, stop
    public var title: String { switch self { case .steady: "Steady"; case .smooth: "Ease both ends"; case .start: "Ease the start"; case .stop: "Ease the stop" } }
    /// Eased progress. Steady keeps going outside 0-1, so a move doesn't freeze while the next shot dissolves in.
    func at(_ p: Double) -> Double { let q = min(max(p, 0), 1); switch self { case .steady: return p; case .smooth: return q * q * (3 - 2 * q); case .start: return q * q; case .stop: return 1 - (1 - q) * (1 - q) } }
}

/// How the camera sees the finished clip: size around the middle of the frame, then a shift as a fraction of the frame, y down.
public struct Framing: Codable, Equatable, Hashable, Sendable {
    public var scale = 1.0, x = 0.0, y = 0.0
    public init(_ scale: Double = 1, x: Double = 0, y: Double = 0) { self.scale = scale; self.x = x; self.y = y }
    /// Zoomed so that a point of the frame (0-1, from the top left) stays where it is. Never shows past the edge of a full picture.
    public init(_ scale: Double, on p: CGPoint) { self.init(scale, x: (p.x - 0.5) * (1 - scale), y: (p.y - 0.5) * (1 - scale)) }
}

public struct Motion: Codable, Equatable, Hashable, Sendable {
    public var from = Framing(), to = Framing(1.15), ease = Ease.steady
    /// The stretch of the move this clip shows. Splitting a clip gives each half its own part, so the move carries on across the cut.
    public var begin = 0.0, end = 1.0
    public init(_ from: Framing = .init(), _ to: Framing = .init(1.15), ease: Ease = .steady) { self.from = from; self.to = to; self.ease = ease }

    /// The view at a fraction of the clip.
    public func at(_ u: Double) -> Framing {
        let p = ease.at(begin + (end - begin) * u), a = max(0.01, from.scale), b = max(0.01, to.scale)
        // Equal ratios look like an even speed, and tying the shift to the size keeps the point being zoomed on still.
        let s = a * pow(b / a, p), w = abs(b - a) > 1e-4 ? (s - a) / (b - a) : p; return Framing(s, x: from.x + (to.x - from.x) * w, y: from.y + (to.y - from.y) * w)
    }
    mutating func keep(_ a: Double, _ b: Double) { let l = end - begin; (begin, end) = (begin + l * a, begin + l * b) }

    public enum Preset: String, CaseIterable, Sendable { case zoomIn, zoomOut, left, right, up, down
        public var title: String { switch self { case .zoomIn: "Slow zoom in"; case .zoomOut: "Slow zoom out"; case .left: "Drift left"; case .right: "Drift right"; case .up: "Drift up"; case .down: "Drift down" } }
        public var motion: Motion { let z = 1.15, d = 0.07; switch self {
            case .zoomIn: return Motion(Framing(), Framing(z)); case .zoomOut: return Motion(Framing(z), Framing())
            case .left: return Motion(Framing(z, x: -d), Framing(z, x: d)); case .right: return Motion(Framing(z, x: d), Framing(z, x: -d))
            case .up: return Motion(Framing(z, y: -d), Framing(z, y: d)); case .down: return Motion(Framing(z, y: d), Framing(z, y: -d)) } }
    }
}

// MARK: Speed

/// The speed at a moment of the source. Between two points the speed changes evenly over time; outside them it holds.
/// Kept in source time, so cutting, trimming and sliding a clip never move the ramp off the action.
public struct RampPoint: Codable, Equatable, Hashable, Sendable {
    public var t: Double, speed: Double
    public init(t: Double, speed: Double) { self.t = t; self.speed = min(max(speed, Self.range.lowerBound), Self.range.upperBound) }
    public static let range = 0.1...10.0
}

public enum RampPreset: String, CaseIterable, Sendable { case slow, fast, speedUp, settle
    public var title: String { switch self { case .slow: "Slow moment at the playhead"; case .fast: "Fast moment at the playhead"; case .speedUp: "Speed up to the end"; case .settle: "Start fast, then settle" } }
    /// Timeline times and speeds for a clip.
    public func points(_ c: Clip, at t: Double, speed: Double? = nil) -> [(Double, Double)] {
        let k = min(1, c.duration / 2.4), t = t > c.start && t < c.end ? t : c.start + c.duration / 2; let p: [(Double, Double)]
        switch self {
        case .slow: let v = speed ?? 0.4; p = [(t - 0.6 * k, 1), (t - 0.2 * k, v), (t + 0.3 * k, v), (t + 0.7 * k, 1)]
        case .fast: let v = speed ?? 4; p = [(t - 1.1 * k, 1), (t - 0.5 * k, v), (t + 0.5 * k, v), (t + 1.1 * k, 1)]
        case .speedUp: p = [(c.start, 1), (c.end, speed ?? 3)]
        case .settle: p = [(c.start, speed ?? 3), (c.start + c.duration * 0.6, 1)]
        }
        return p.map { (min(max($0.0, c.start), c.end), $0.1) }
    }
}

extension Clip {
    public var ramped: Bool { ramp?.isEmpty == false }

    /// Playing time from the first ramp point to a source time.
    private static func clock(_ r: [RampPoint], _ s: Double) -> Double {
        guard s > r[0].t else { return (s - r[0].t) / r[0].speed }; var t = 0.0
        for (a, b) in zip(r, r.dropFirst()) where b.t > a.t {
            if s < b.t { let v = (a.speed * a.speed + (b.speed * b.speed - a.speed * a.speed) * (s - a.t) / (b.t - a.t)).squareRoot(); return t + 2 * (s - a.t) / (a.speed + v) }
            t += 2 * (b.t - a.t) / (a.speed + b.speed)
        }
        return t + (s - r[r.count - 1].t) / r[r.count - 1].speed
    }
    /// The other way round: source time and speed after some playing time.
    private static func read(_ r: [RampPoint], _ time: Double) -> (Double, Double) {
        guard time > 0 else { return (r[0].t + time * r[0].speed, r[0].speed) }; var t = time
        for (a, b) in zip(r, r.dropFirst()) where b.t > a.t {
            let d = 2 * (b.t - a.t) / (a.speed + b.speed); if t < d { return (a.t + a.speed * t + (b.speed - a.speed) * t * t / (2 * d), a.speed + (b.speed - a.speed) * t / d) }; t -= d
        }
        return (r[r.count - 1].t + t * r[r.count - 1].speed, r[r.count - 1].speed)
    }
    /// Source time after `l` seconds of this clip.
    public func source(at l: Double) -> Double { guard let r = ramp, !r.isEmpty else { return inPoint + l * speed }; return Self.read(r, Self.clock(r, inPoint) + l).0 }
    /// Seconds into this clip when a source time plays.
    public func local(of s: Double) -> Double { guard let r = ramp, !r.isEmpty else { return (s - inPoint) / speed }; return Self.clock(r, s) - Self.clock(r, inPoint) }
    public func speed(at l: Double) -> Double { guard let r = ramp, !r.isEmpty else { return speed }; return Self.read(r, Self.clock(r, inPoint) + l).1 }
    public var slowest: Double { ramped ? ([speed(at: 0), speed(at: duration)] + ramp!.filter { $0.t > inPoint && $0.t < outPoint }.map(\.speed)).min()! : speed }

    /// Stretches short enough to play at one speed each, covering `length` seconds of the clip.
    public func pieces(_ length: Double, step: Double) -> [(Double, Double)] {
        guard let r = ramp, !r.isEmpty else { return [(0, length)] }
        let marks = [0] + r.map { local(of: $0.t) }.filter { $0 > 1e-4 && $0 < length - 1e-4 } + [length]; var out: [(Double, Double)] = []
        for (a, b) in zip(marks, marks.dropFirst()) where b - a > 1e-6 {
            let n = abs(speed(at: a + 1e-7) - speed(at: b - 1e-7)) < 1e-4 ? 1 : max(1, Int(((b - a) / step).rounded(.up))); for k in 0..<n { out.append((a + (b - a) * Double(k) / Double(n), a + (b - a) * Double(k + 1) / Double(n))) }
        }
        return out
    }
}

// MARK: Titles

public enum TextMove: String, Codable, CaseIterable, Sendable { case none, fade, rise, slide, pop, wipe, words, type
    public var title: String { switch self { case .none: "None"; case .fade: "Fade"; case .rise: "Rise"; case .slide: "Slide"; case .pop: "Pop"; case .wipe: "Wipe"; case .words: "Word by word"; case .type: "Typewriter" } }
}
extension TitleSettings {
    /// How long the title takes to arrive or leave, in a clip of this length.
    public func time(_ m: TextMove, set: Double, in length: Double, leaving: Bool) -> Double {
        guard m != .none else { return 0 }; let all = text + " " + subtitle, n = Double(all.split(whereSeparator: \.isWhitespace).count)
        let auto = m == .words ? 0.3 + 0.11 * n : m == .type ? 0.045 * Double(all.count) : m == .fade ? 0.4 : 0.5
        return max(0.01, min(set > 0 ? set : leaving ? min(auto, 0.6) * 0.8 : auto, length * (leaving ? 0.4 : 0.6)))
    }
}
