import Foundation
import AVFoundation
import AudioToolbox
import Speech
import Accelerate

public typealias Progress = @Sendable (Double) -> Void

/// ITU-R BS.1770 loudness at 48 kHz, fed in pieces.
public struct Loudness {
    private struct Biquad { let b0, b1, b2, a1, a2: Double; var x1 = 0.0, x2 = 0.0, y1 = 0.0, y2 = 0.0
        init(_ b: (Double, Double, Double), _ a: (Double, Double)) { (b0, b1, b2) = b; (a1, a2) = a }
        mutating func run(_ x: Double) -> Double { let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2; x2 = x1; x1 = x; y2 = y1; y1 = y; return y } }
    private var f: [(Biquad, Biquad)], sum = 0.0, n = 0, steps: [Double] = []
    public init(channels: Int) { f = (0..<channels).map { _ in (Biquad((1.53512485958697, -2.69169618940638, 1.19839281085285), (-1.69065929318241, 0.73248077421585)), Biquad((1, -2, 1), (-1.99004745483398, 0.99007225036621))) } }
    public mutating func add(_ p: [UnsafePointer<Float>], _ count: Int) {
        for i in 0..<count { for c in f.indices { let y = f[c].1.run(f[c].0.run(Double(p[c][i]))); sum += y * y }; n += 1; if n == 4800 { steps.append(sum / 4800); sum = 0; n = 0 } }
    }
    /// Gated programme loudness in LUFS, or nil for silence.
    public var value: Double? {
        guard steps.count >= 4 else { return nil }; let blocks = (0...(steps.count - 4)).map { steps[$0..<($0 + 4)].reduce(0, +) / 4 }, db = { (x: Double) in -0.691 + 10 * log10(max(x, 1e-12)) }
        let a = blocks.filter { db($0) > -70 }; guard !a.isEmpty else { return nil }; let gate = db(a.reduce(0, +) / Double(a.count)) - 10, b = a.filter { db($0) > gate }; return db(b.reduce(0, +) / Double(max(1, b.count)))
    }
}

/// Cleans up speech with Apple's on-device voice isolation model. The result is a separate file; the original is never touched.
public enum Voice {
    public static func file(_ m: MediaItem, _ v: VoiceSettings) -> URL { Folder.renders.appendingPathComponent("voice-\(Media.key(m.url, "\(v.mode.rawValue)|\(Int(v.amount))|2")).caf") }
    static let target = -16.0

    public static func process(_ m: MediaItem, _ v: VoiceSettings, _ progress: @escaping Progress = { _ in }) async throws -> URL {
        let out = file(m, v), fm = FileManager.default; if fm.fileExists(atPath: out.path) { return out }
        guard m.hasAudio else { throw Problem("\(m.name) has no sound to clean up.") }
        let id = UUID().uuidString, dry = Folder.renders.appendingPathComponent("part-\(id)-a.caf"), wet = Folder.renders.appendingPathComponent("part-\(id)-b.caf"), part = Folder.renders.appendingPathComponent("part-\(id)-c.caf")
        defer { for u in [dry, wet, part] { try? fm.removeItem(at: u) } }
        let ch = min(2, m.channels), fmt = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: AVAudioChannelCount(ch))!, total = max(1, m.duration * 48000)
        do { let w = try writer(dry, fmt, 32), b = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536)!; var done = 0.0
            try await Media.readAudio(m.url, rate: 48000, channels: ch) { p, n in var i = 0; while i < n { let k = min(65536, n - i); for c in 0..<ch { b.floatChannelData![c].update(from: p[c] + i, count: k) }; b.frameLength = AVAudioFrameCount(k); try w.write(from: b); i += k }; done += Double(n); progress(done / total * 0.15) } }
        let amount = Float(v.amount / 100); try isolate(dry, wet, fmt, amount, eq: v.mode == .enhance) { progress(0.15 + $0 * 0.65) }

        // The model delays the sound. Measure by how much on the loudest stretch, then take it back out.
        let peaks = try await Media.peaks(m), win = Int(Media.peakRate) * 8; var at = 0, best = -1; var i = 0
        while i < peaks.count { let s = peaks[i..<min(i + win, peaks.count)].reduce(0) { $0 + Int($1) }; if s > best { best = s; at = i }; i += win }
        let from = Double(at) / Media.peakRate, a = try await Media.mono(dry, rate: 48000, from: from, to: from + 8), b = try await Media.mono(wet, rate: 48000, from: from, to: from + 8.5)
        let (lag, sure) = Sync.correlate(a, b, within: 0...14400), late = sure > 0.05 ? lag : 0

        // Loudness, then a gentle compressor and a limiter, written in sync with the original.
        let src = try AVAudioFile(forReading: wet), buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: 65536)!; var loud = Loudness(channels: ch); src.framePosition = AVAudioFramePosition(late)
        while src.framePosition < src.length { try src.read(into: buf); if buf.frameLength == 0 { break }; loud.add((0..<ch).map { UnsafePointer(buf.floatChannelData![$0]) }, Int(buf.frameLength)) }
        let lufs = loud.value, polish = v.mode == .enhance && lufs != nil, gain = polish ? Float(pow(10, min(24, target - lufs!) / 20)) : 1, w = try writer(part, fmt, 24); src.framePosition = AVAudioFramePosition(late)
        let thresh = Float(pow(10, (target + 2) / 20.0)), top: Float = 0.84, up = exp(-1 / Float(48000 * 0.008)), down = exp(-1 / Float(48000 * 0.12)), rel = exp(-1 / Float(48000 * 0.08)); var env: Float = 0, lim: Float = 1, left = Int(total)
        while left > 0 {
            if src.framePosition < src.length { try src.read(into: buf) } else { buf.frameLength = 4096; for c in 0..<ch { memset(buf.floatChannelData![c], 0, 4096 * 4) } }
            let n = min(left, Int(buf.frameLength)); if n == 0 { break }; buf.frameLength = AVAudioFrameCount(n); left -= n; let d = buf.floatChannelData!
            if polish { for i in 0..<n { var x: Float = 0; for c in 0..<ch { d[c][i] *= gain; x = max(x, abs(d[c][i])) }; env = x > env ? x + (env - x) * up : x + (env - x) * down
                var g: Float = env > thresh ? powf(env / thresh, -0.5 * amount) : 1; g *= 1.12; let need = x * g > top ? top / (x * g) : 1; lim = need < lim ? need : 1 + (lim - 1) * rel; g *= min(lim, need); for c in 0..<ch { d[c][i] *= g } } }
            try w.write(from: buf); progress(0.8 + 0.2 * (1 - Double(left) / total)); try Task.checkCancellation()
        }
        w.close(); try? fm.removeItem(at: out); try fm.moveItem(at: part, to: out); return out
    }
    private static func writer(_ u: URL, _ f: AVAudioFormat, _ bits: Int) throws -> AVAudioFile {
        try AVAudioFile(forWriting: u, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: f.sampleRate, AVNumberOfChannelsKey: f.channelCount, AVLinearPCMBitDepthKey: bits, AVLinearPCMIsFloatKey: bits == 32, AVLinearPCMIsBigEndianKey: false], commonFormat: .pcmFormatFloat32, interleaved: false)
    }
    private static func isolate(_ from: URL, _ to: URL, _ fmt: AVAudioFormat, _ amount: Float, eq polish: Bool, _ progress: (Double) -> Void) throws {
        let e = AVAudioEngine(), p = AVAudioPlayerNode(), eq = AVAudioUnitEQ(numberOfBands: 4), f = try AVAudioFile(forReading: from)
        let u = AVAudioUnitEffect(audioComponentDescription: AudioComponentDescription(componentType: kAudioUnitType_Effect, componentSubType: kAudioUnitSubType_AUSoundIsolation, componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0))
        for n in [p, u, eq] as [AVAudioNode] { e.attach(n) }; try e.enableManualRenderingMode(.offline, format: fmt, maximumFrameCount: 4096)
        e.connect(p, to: u, format: fmt); e.connect(u, to: eq, format: fmt); e.connect(eq, to: e.mainMixerNode, format: fmt)
        for (b, (type, hz, db, bw)) in zip(eq.bands, [(AVAudioUnitEQFilterType.highPass, 75, 0, 0.7), (.parametric, 260, -2.5, 1.2), (.parametric, 3800, 2.5, 1.4), (.highShelf, 9000, 1.5, 1)] as [(AVAudioUnitEQFilterType, Float, Float, Float)]) { b.filterType = type; b.frequency = hz; b.gain = db * amount; b.bandwidth = bw; b.bypass = !polish }
        // High-quality voice where it's offered, plain voice otherwise.
        if AudioUnitSetParameter(u.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, 0, 0) != noErr { AudioUnitSetParameter(u.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_SoundToIsolate), kAudioUnitScope_Global, 0, 1, 0) }
        AudioUnitSetParameter(u.audioUnit, AudioUnitParameterID(kAUSoundIsolationParam_WetDryMixPercent), kAudioUnitScope_Global, 0, amount * 100, 0)
        try e.start(); defer { e.stop() }; p.scheduleFile(f, at: nil, completionHandler: nil); p.play()
        let w = try writer(to, fmt, 32), b = AVAudioPCMBuffer(pcmFormat: e.manualRenderingFormat, frameCapacity: 4096)!, end = f.length + 24000; var stuck = 0
        while e.manualRenderingSampleTime < end {
            switch try e.renderOffline(AVAudioFrameCount(min(4096, end - e.manualRenderingSampleTime)), to: b) {
            case .success: try w.write(from: b); stuck = 0
            case .error: throw Problem("The voice cleanup stopped partway.")
            default: stuck += 1; if stuck > 1000 { throw Problem("The voice cleanup stalled.") } }
            if e.manualRenderingSampleTime % 409600 < 4096 { progress(Double(e.manualRenderingSampleTime) / Double(end)); try Task.checkCancellation() }
        }
        w.close()
    }
}

/// Speech to text on this Mac, with a time for every word.
public enum Transcriber {
    public static func languages() async -> [Locale] { await SpeechTranscriber.supportedLocales.sorted { $0.identifier < $1.identifier } }

    public static func run(_ m: MediaItem, language: String = "en-US", _ status: @escaping @Sendable (String, Double) -> Void = { _, _ in }) async throws -> [Word] {
        guard m.hasAudio else { return [] }; guard SpeechTranscriber.isAvailable else { throw Problem("This Mac doesn't support Apple's on-device transcription.") }
        guard let loc = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: language)) else { throw Problem("Transcription isn't available in that language.") }
        let t = SpeechTranscriber(locale: loc, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        _ = try? await AssetInventory.reserve(locale: loc)
        if await AssetInventory.status(forModules: [t]) != .installed, let r = try await AssetInventory.assetInstallationRequest(supporting: [t]) { status("Getting the speech model from Apple (first time only)", 0); try await r.downloadAndInstall() }
        let id = UUID().uuidString, tmp = Folder.renders.appendingPathComponent("part-\(id).caf"); defer { try? FileManager.default.removeItem(at: tmp) }; var env: [Float] = []
        do { let f = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16000, channels: 1, interleaved: true)!, w = try AVAudioFile(forWriting: tmp, settings: f.settings, commonFormat: .pcmFormatInt16, interleaved: true); var sum: Float = 0, k = 0
            try await Media.readAudio(m.url, rate: 16000, channels: 1) { p, n in
                let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: AVAudioFrameCount(n))!; b.frameLength = AVAudioFrameCount(n); let d = b.int16ChannelData![0]
                for i in 0..<n { let x = p[0][i]; d[i] = Int16(max(-1, min(1, x)) * 32767); sum += x * x; k += 1; if k == 160 { env.append((sum / 160).squareRoot()); sum = 0; k = 0 } }; try w.write(from: b) }; w.close() }
        let file = try AVAudioFile(forReading: tmp), an = SpeechAnalyzer(modules: [t]), dur = max(0.1, m.duration)
        let read = Task { var out: [Word] = []
            for try await r in t.results { for run in r.text.runs { guard let tr = run.audioTimeRange else { continue }; let s = String(r.text[run.range].characters).trimmingCharacters(in: .whitespacesAndNewlines); if s.isEmpty { continue }
                if s.allSatisfy({ $0.isPunctuation }), !out.isEmpty { out[out.count - 1].text += s } else { out.append(Word(text: s, start: tr.start.seconds, end: tr.end.seconds)) } }; if let e = out.last?.end { status("Transcribing", min(1, e / dur)) } }
            return out }
        do { try await withTaskCancellationHandler { if let end = try await an.analyzeSequence(from: file) { try await an.finalizeAndFinish(through: end) } else { await an.cancelAndFinishNow() } } onCancel: { read.cancel(); Task { await an.cancelAndFinishNow() } } } catch { read.cancel(); throw error }
        return tighten(try await read.value, env)
    }
    /// The recogniser counts a pause as part of the next word. Pull each word in to where its sound really starts and ends.
    static func tighten(_ w: [Word], _ env: [Float]) -> [Word] {
        guard env.count > 20 else { return w }; let s = env.sorted(), floor = s[s.count / 10], loud = s[s.count * 9 / 10], gate = floor + (loud - floor) * 0.12, faint = floor * 1.5 + (loud - floor) * 0.015
        // After a pause the recogniser can also give the end of one word to the next. No word holds a silence of a quarter second, so hand the first part back.
        var w = w; for k in w.indices {
            let a = max(0, Int(w[k].start * 100)), b = min(env.count, Int((w[k].end * 100).rounded(.up))); guard b - a > 30 else { continue }; var best = (0, 0), from: Int?
            for i in a..<b { if env[i] <= gate { if from == nil { from = i } } else { if let f = from, f > a, i - f > best.1 - best.0 { best = (f, i) }; from = nil } }
            guard best.1 - best.0 >= 25 else { continue }; let before = best.0 - a, after = b - best.1
            // Punctuation says which side the pause is on; without it, the longer part is the word.
            let ends = { (t: String) in ".?!,;:".contains(t.last ?? " ") }, mine = k > 0 && ends(w[k - 1].text) ? false : ends(w[k].text) ? true : before >= after * 2
            if k > 0, w[k].start - w[k - 1].end < 0.4, !mine { w[k - 1].end = Double(best.0) / 100; w[k].start = Double(max(best.0, best.1 - 4)) / 100 }
            else if mine { w[k].end = Double(best.0) / 100; if k + 1 < w.count, w[k + 1].start - Double(b) / 100 < 0.4 { w[k + 1].start = Double(best.1) / 100 } }
        }
        w = w.map { w in var a = Int(w.start * 100), b = min(env.count, Int((w.end * 100).rounded(.up))); let a0 = a; guard a >= 0, b - a > 12 else { return w }
            // Skip a leading silence of 80 ms or more; a shorter one is a consonant closing.
            var i = a, last = a; while i < b { if env[i] > gate { if i - last >= 8, last == a0 { a = max(a0, i - 4) }; break }; i += 1 }; if i >= b { return w }; last = i
            var j = b - 1; while j > a, env[j] <= gate { j -= 1 }; if b - j > 12 { b = min(b, j + 8) }; return b - a >= 5 ? Word(text: w.text, start: Double(a) / 100, end: Double(b) / 100) : w }
        // And a word isn't over while its sound carries on into the gap before the next one.
        for k in w.indices { let stop = min(env.count, k + 1 < w.count ? Int(w[k + 1].start * 100) : env.count, Int(w[k].end * 100) + 120); var j = Int(w[k].end * 100); var quiet = 0; while j < stop, quiet < 30, env[j] > faint { quiet = env[j] > gate ? 0 : quiet + 1; j += 1 }; w[k].end = max(w[k].end, Double(min(stop, j + 3)) / 100) }
        return w
    }
}
