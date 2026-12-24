import Foundation
import AVFoundation
import Accelerate

/// Changes the speed of sound without changing its pitch, following a clip's ramp sample by sample.
/// macOS can only stretch at one speed at a time and drops out for a moment at every change, so ramps are rendered here and played as they are.
enum Stretch {
    static let rate = 48000.0, longest = 900.0
    private static var folder: URL { Folder.sub("Ramps") }

    /// The part of a clip that isn't at normal speed, in seconds from its start.
    static func zone(_ c: Clip, _ length: Double) -> (Double, Double) {
        guard let r = c.ramp, let f = r.first, let l = r.last else { return (0, length) }
        let a = f.speed == 1 ? min(max(0, c.local(of: f.t)), length) : 0, b = l.speed == 1 ? min(max(a, c.local(of: l.t)), length) : length; return (a, b)
    }
    /// A sound file holding seconds `a` to `b` of the clip. `shift` is file time minus clip time.
    static func render(_ u: URL, _ c: Clip, _ a: Double, _ b: Double, shift: Double, have: CMTimeRange, joins: Bool) async throws -> URL {
        let map = "\(c.source(at: a) + shift)|\(b - a)|\(joins)|\(c.speed)|" + (c.ramp ?? []).map { "\($0.t + shift),\($0.speed)" }.joined(separator: ";"), out = folder.appendingPathComponent(Media.key(u, map) + ".caf"), fm = FileManager.default
        if fm.fileExists(atPath: out.path) { try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: out.path); return out }
        let s0 = c.source(at: a) + shift, s1 = c.source(at: b) + shift, pad = 0.1, from = max(0, s0 - pad), lead = Int(((from - (s0 - pad)) * rate).rounded()), late = Int((max(0, have.start.seconds - from) * rate).rounded())
        var x = [[Float]](repeating: [Float](repeating: 0, count: lead + late), count: 2)
        try await Media.readAudio(u, rate: rate, channels: 2, from: max(from, have.start.seconds), to: min(s1 + pad, have.end.seconds)) { p, n in for k in 0..<2 { x[k].append(contentsOf: UnsafeBufferPointer(start: p[k], count: n)) } }
        // x[0] is source second s0 - pad.
        let n = Int(((b - a) * rate).rounded()), need = Int(((s1 - s0 + pad * 2) * rate).rounded()) + 4096; for k in 0..<2 where x[k].count < need { x[k] += [Float](repeating: 0, count: need - x[k].count) }
        let y = stretch(x, n, joins: joins) { (c.source(at: a + Double($0) / rate) + shift - s0 + pad) * rate }
        let f = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!, tmp = folder.appendingPathComponent("part-\(UUID().uuidString).caf"), buf = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(max(1, n)))!; buf.frameLength = AVAudioFrameCount(n)
        for k in 0..<2 { y[k].withUnsafeBufferPointer { buf.floatChannelData![k].update(from: $0.baseAddress!, count: n) } }
        do { let w = try AVAudioFile(forWriting: tmp, settings: f.settings); try w.write(from: buf); w.close() }; try? fm.moveItem(at: tmp, to: out); tidy(); return out
    }
    /// Dragging a speed makes many of these. Old ones nobody has used for an hour go once there are plenty.
    private static func tidy() {
        let fm = FileManager.default; guard let all = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]), all.count > 60 else { return }
        for u in all where ((try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate).map({ $0.timeIntervalSinceNow < -3600 }) ?? false { try? fm.removeItem(at: u) }
    }

    /// Overlaps short windows of the source. Each is nudged by a few milliseconds to where it best continues the one before, so waves line up.
    /// `at` gives the source sample wanted at an output sample. With `joins`, the end lands exactly on it, ready for the untouched sound that follows.
    static func stretch(_ x: [[Float]], _ n: Int, joins: Bool, at: (Int) -> Double) -> [[Float]] {
        let hop = 720, reach = 480, total = x[0].count; var y = x.map { _ in [Float](repeating: 0, count: n) }; guard n > 0, total > hop * 4 + reach * 2 else { return y }
        var mono = [Float](repeating: 0, count: total); vDSP_vadd(x[0], 1, x[1], 1, &mono, 1, vDSP_Length(total))
        let win = (0..<hop * 2).map { Float(0.5 - 0.5 * cos(Double($0) * .pi / Double(hop))) }; var corr = [Float](repeating: 0, count: reach * 2 + 1); let limit = total - hop * 2 - 1
        func lay(_ p: Int, _ o: Int) { let i = max(0, -o), e = min(hop * 2, n - o); guard e > i else { return }; for k in x.indices { x[k].withUnsafeBufferPointer { s in y[k].withUnsafeMutableBufferPointer { d in vDSP_vma(s.baseAddress! + p + i, 1, Array(win[i..<e]), 1, d.baseAddress! + o + i, 1, d.baseAddress! + o + i, 1, vDSP_Length(e - i)) } } } }
        var last = min(max(0, Int(at(0).rounded())), limit); lay(max(0, last - hop), -hop); lay(last, 0); var o = hop
        while o < n {
            let want = Int(at(min(n, o + hop)).rounded()) - hop, next = min(last + hop, limit); var p = min(max(0, want), limit)
            if next != p { let lo = max(0, p - reach), hi = min(limit, p + reach), m = hi - lo + 1
                if m > 1 { mono.withUnsafeBufferPointer { s in
                    vDSP_conv(s.baseAddress! + lo, 1, s.baseAddress! + next, 1, &corr, 1, vDSP_Length(m), vDSP_Length(hop)); var e: Float = 0; vDSP_svesq(s.baseAddress! + lo, 1, &e, vDSP_Length(hop)); var best = -Float.infinity, bi = p - lo
                    for i in 0..<m { let v = corr[i] / (max(e, 0) + 1e-6).squareRoot() * (1 - 0.05 * Float(abs(lo + i - p)) / Float(reach)); if v > best { best = v; bi = i }; let u = s[lo + i], w = s[lo + i + hop]; e += w * w - u * u }
                    p = lo + bi } } }
            lay(p, o); last = p; o += hop
        }
        if joins, n > hop { let end = Int(at(n).rounded()); for k in x.indices { for i in 0..<hop { let j = n - hop + i, s = end - hop + i; guard s >= 0, s < total else { continue }; let g = win[i]; y[k][j] = y[k][j] * (1 - g) + x[k][s] * g } } }
        return y
    }
}
