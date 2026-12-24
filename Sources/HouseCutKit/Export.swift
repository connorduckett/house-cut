import Foundation
import AVFoundation
import CoreImage
import CLame
import UniformTypeIdentifiers

public enum Format: String, CaseIterable, Codable, Sendable {
    case h264, hevc, prores422, prores422hq, prores4444, mkv, webm, gif
    case wav, aiff, m4a, alac, flac, mp3, opus
    case png, srt, vtt, txt
    public enum Group: String, CaseIterable, Sendable { case video = "Video", audio = "Audio", other = "Stills and text" }
    public var group: Group { switch self { case .h264, .hevc, .prores422, .prores422hq, .prores4444, .mkv, .webm, .gif: .video; case .png, .srt, .vtt, .txt: .other; default: .audio } }
    public var title: String { switch self {
        case .h264: "MP4 (H.264)"; case .hevc: "MP4 (HEVC)"; case .prores422: "ProRes 422"; case .prores422hq: "ProRes 422 HQ"; case .prores4444: "ProRes 4444 with transparency"; case .mkv: "MKV (H.264)"; case .webm: "WebM (VP9)"; case .gif: "Animated GIF"
        case .wav: "WAV"; case .aiff: "AIFF"; case .m4a: "M4A (AAC)"; case .alac: "Apple Lossless"; case .flac: "FLAC"; case .mp3: "MP3"; case .opus: "Opus"
        case .png: "Current frame (PNG)"; case .srt: "Subtitles (SRT)"; case .vtt: "Subtitles (WebVTT)"; case .txt: "Transcript (text)" } }
    public var note: String { switch self {
        case .h264: "Plays everywhere. Best for YouTube, Facebook and email."; case .hevc: "Same quality as H.264 at about half the size."; case .prores422: "For more editing, or ProPresenter playback."; case .prores422hq: "Master quality. Very large files."; case .prores4444: "Keeps transparent areas, for lower thirds and cutouts over other video."; case .mkv: "For players that prefer Matroska."; case .webm: "For websites. Slow to export."; case .gif: "Short, silent loops. 480 pixels wide."
        case .wav: "Uncompressed. Best for Pro Tools and archiving."; case .aiff: "Uncompressed, for older Mac software."; case .m4a: "Small and clean. Good for podcasts and phones."; case .alac: "Lossless at about half the size of WAV."; case .flac: "Lossless, for non-Apple players."; case .mp3: "Plays everywhere. Best for podcasts and the church website."; case .opus: "Smallest good-sounding speech."
        case .png: "The frame under the playhead at full size."; case .srt: "Captions for YouTube, Facebook and Vimeo."; case .vtt: "Captions for web players."; case .txt: "What was said, in paragraphs." } }
    public var ext: String { switch self { case .h264, .hevc: "mp4"; case .prores422, .prores422hq, .prores4444: "mov"; case .alac: "m4a"; default: rawValue } }
    public var needsFFmpeg: Bool { [.mkv, .webm, .opus].contains(self) }
}

public struct ExportSettings: Codable, Equatable, Sendable {
    public var format = Format.h264
    /// Height of the shorter side; 0 keeps the timeline's size.
    public var size = 0, quality = 0.7, bits = 24, kbps = 192
    /// LUFS target, or nil to leave levels alone.
    public var loudness: Double?, from: Double?, to: Double?
    public init(_ f: Format = .h264) { format = f }
}

/// Brings a programme to a loudness target with a limiter holding peaks under -1 dB.
struct Leveler { let gain: Float; var lim: Float = 1; let top: Float = 0.89
    mutating func run(_ p: UnsafeMutablePointer<Float>, _ frames: Int, _ ch: Int) { for i in 0..<frames { var x: Float = 0; for c in 0..<ch { p[i * ch + c] *= gain; x = max(x, abs(p[i * ch + c])) }; let need = x > top ? top / x : 1; lim = need < lim ? need : 1 + (lim - 1) * 0.99974; for c in 0..<ch { p[i * ch + c] *= min(lim, need) } } }
}

public enum Exporter {
    public static func run(_ p: Project, _ s: ExportSettings, to url: URL, at playhead: Double = 0, _ progress: @escaping Progress = { _ in }) async throws {
        let line = p.timeline; guard line.duration > 0 else { throw Problem("The timeline is empty, so there's nothing to export.") }
        // Never write over a file the project is using.
        if p.media.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL == url.standardizedFileURL }) { throw Problem("\(url.lastPathComponent) is used in this project. Choose another name.") }
        let fm = FileManager.default, part = url.deletingLastPathComponent().appendingPathComponent(".housecut-\(UUID().uuidString.prefix(8)).\(s.format.ext)"); defer { try? fm.removeItem(at: part) }
        switch s.format {
        case .png: guard let d = CGImageDestinationCreateWithURL(part as CFURL, UTType.png.identifier as CFString, 1, nil) else { throw Problem("The picture couldn't be saved there.") }; CGImageDestinationAddImage(d, try await Builder.shared.frame(p, at: playhead), nil); guard CGImageDestinationFinalize(d) else { throw Problem("The picture couldn't be saved there.") }
        case .srt, .vtt, .txt: try subtitles(p, s.format).write(to: part, atomically: true, encoding: .utf8)
        case .gif: try await gif(p, s, part, progress)
        case .wav, .aiff, .m4a, .alac, .flac, .mp3: try await audio(p, s, part, progress)
        case .opus, .mkv, .webm:
            guard Media.ffmpeg != nil else { throw Problem("\(s.format.title) needs ffmpeg. Install it with: brew install ffmpeg") }
            let mid = Folder.renders.appendingPathComponent("part-\(UUID().uuidString)." + (s.format.group == .audio ? "wav" : "mov")); defer { try? fm.removeItem(at: mid) }; var m = s
            if s.format.group == .audio { m.format = .wav; try await audio(p, m, mid, { progress($0 * 0.8) }); try await Media.runFFmpeg(["-i", mid.path] + ["-c:a", "libopus", "-b:a", "\(min(s.kbps, 256))k"] + [part.path]) }
            else { m.format = s.format == .mkv ? .h264 : .prores422; try await video(p, m, mid, { progress($0 * (s.format == .mkv ? 0.95 : 0.4)) }); try await Media.runFFmpeg(["-i", mid.path] + (s.format == .mkv ? ["-c", "copy"] : ["-c:v", "libvpx-vp9", "-crf", "\(Int(44 - s.quality * 24))", "-b:v", "0", "-row-mt", "1", "-cpu-used", "4", "-pix_fmt", "yuv420p", "-c:a", "libopus", "-b:a", "160k"]) + [part.path]) }
        default: try await video(p, s, part, progress)
        }
        try Task.checkCancellation(); if fm.fileExists(atPath: url.path) { _ = try fm.replaceItemAt(url, withItemAt: part) } else { try fm.moveItem(at: part, to: url) }; progress(1)
    }
    public static func size(_ l: Timeline, _ short: Int) -> CGSize {
        guard short > 0 else { return CGSize(width: l.width / 2 * 2, height: l.height / 2 * 2) }; let k = Double(short) / Double(min(l.width, l.height)); return CGSize(width: (Double(l.width) * k / 2).rounded() * 2, height: (Double(l.height) * k / 2).rounded() * 2)
    }
    private static func span(_ s: ExportSettings, _ b: Built) throws -> (Double, Double) { let a = max(0, s.from ?? 0), z = min(b.duration, s.to ?? b.duration); guard z > a else { throw Problem("That range is empty.") }; return (a, z) }
    private static let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false]

    /// Runs the mixed sound through `body` as interleaved stereo at 48 kHz.
    private static func mixdown(_ b: Built, _ a: Double, _ z: Double, _ body: (UnsafeMutablePointer<Float>, Int, Double) throws -> Void) throws {
        let t = b.composition.tracks(withMediaType: .audio); guard !t.isEmpty else { throw Problem("The timeline has no sound to export.") }
        let r = try AVAssetReader(asset: b.composition), o = AVAssetReaderAudioMixOutput(audioTracks: t, audioSettings: pcm); o.audioMix = b.mix; r.add(o); r.timeRange = Time.range(a, z); guard r.startReading() else { throw r.error ?? Problem("The sound couldn't be read.") }
        while let s = o.copyNextSampleBuffer() { try Task.checkCancellation(); let n = CMSampleBufferGetNumSamples(s); guard n > 0, let d = CMSampleBufferGetDataBuffer(s) else { continue }; var raw = [Float](repeating: 0, count: n * 2); CMBlockBufferCopyDataBytes(d, atOffset: 0, dataLength: n * 8, destination: &raw); try raw.withUnsafeMutableBufferPointer { try body($0.baseAddress!, n, CMSampleBufferGetPresentationTimeStamp(s).seconds) } }
        if r.status == .failed { throw r.error ?? Problem("The sound couldn't be read.") }
    }
    /// Loudness of the finished mix, in LUFS.
    public static func measure(_ p: Project, from: Double? = nil, to: Double? = nil) async throws -> Double? {
        let b = try await Builder.shared.build(p, BuildOptions(picture: false)); var s = ExportSettings(); s.from = from; s.to = to; let (a, z) = try span(s, b); return try measure(b, a, z)
    }
    private static func measure(_ b: Built, _ a: Double, _ z: Double) throws -> Double? {
        var l = Loudness(channels: 2); try mixdown(b, a, z) { p, n, _ in var x = [Float](repeating: 0, count: n), y = x; for i in 0..<n { x[i] = p[i * 2]; y[i] = p[i * 2 + 1] }; x.withUnsafeBufferPointer { x in y.withUnsafeBufferPointer { y in l.add([x.baseAddress!, y.baseAddress!], n) } } }; return l.value
    }
    private static func leveler(_ s: ExportSettings, _ b: Built, _ a: Double, _ z: Double) throws -> Leveler? { guard let t = s.loudness, let v = try measure(b, a, z) else { return nil }; return Leveler(gain: Float(pow(10, min(30, t - v) / 20))) }

    private static func audio(_ p: Project, _ s: ExportSettings, _ url: URL, _ progress: @escaping Progress) async throws {
        let b = try await Builder.shared.build(p, BuildOptions(picture: false)), (a, z) = try span(s, b); var lev = try leveler(s, b, a, z); let total = z - a
        if s.format == .mp3 { try mp3(b, a, z, s, &lev, url, progress); return }
        var set: [String: Any] = [AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2]
        switch s.format {
        case .m4a: set[AVFormatIDKey] = kAudioFormatMPEG4AAC; set[AVEncoderBitRateKey] = min(320, max(64, s.kbps)) * 1000
        case .alac: set[AVFormatIDKey] = kAudioFormatAppleLossless; set[AVEncoderBitDepthHintKey] = min(24, s.bits)
        case .flac: set[AVFormatIDKey] = kAudioFormatFLAC; set[AVEncoderBitDepthHintKey] = min(24, s.bits)
        default: set[AVFormatIDKey] = kAudioFormatLinearPCM; set[AVLinearPCMBitDepthKey] = s.bits; set[AVLinearPCMIsFloatKey] = s.bits == 32; set[AVLinearPCMIsBigEndianKey] = s.format == .aiff }
        let f = try AVAudioFile(forWriting: url, settings: set, commonFormat: .pcmFormatFloat32, interleaved: true), fmt = f.processingFormat; var wrote = 0
        func put(_ q: UnsafePointer<Float>?, _ n: Int) throws { guard n > 0, let w = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(n)) else { return }; w.frameLength = AVAudioFrameCount(n); if let q { w.floatChannelData![0].update(from: q, count: n * 2) } else { memset(w.floatChannelData![0], 0, n * 8) }; try f.write(from: w); wrote += n }
        try mixdown(b, a, z) { q, n, t in lev?.run(q, n, 2); try put(q, n); progress((t - a) / total) }
        var rest = Int((total * 48000).rounded()) - wrote; while rest > 0 { let n = min(rest, 48000); try put(nil, n); rest -= n }; f.close()   // silence out to the end of the picture
    }
    private static func mp3(_ b: Built, _ a: Double, _ z: Double, _ s: ExportSettings, _ lev: inout Leveler?, _ url: URL, _ progress: Progress) throws {
        guard let g = lame_init() else { throw Problem("The MP3 encoder couldn't start.") }; defer { lame_close(g) }
        lame_set_in_samplerate(g, 48000); lame_set_num_channels(g, 2); lame_set_brate(g, Int32(min(320, max(64, s.kbps)))); lame_set_quality(g, 2); lame_set_bWriteVbrTag(g, 1); guard lame_init_params(g) >= 0 else { throw Problem("The MP3 encoder couldn't start.") }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw Problem("The file couldn't be saved there.") }; let h = try FileHandle(forUpdating: url); defer { try? h.close() }; var out = [UInt8](repeating: 0, count: 1 << 18)
        try mixdown(b, a, z) { q, n, t in lev?.run(q, n, 2); var i = 0; while i < n { let k = min(8192, n - i), c = lame_encode_buffer_interleaved_ieee_float(g, q + i * 2, Int32(k), &out, Int32(out.count)); guard c >= 0 else { throw Problem("The MP3 encoder stopped (\(c)).") }; try h.write(contentsOf: out[0..<Int(c)]); i += k }; progress((t - a) / (z - a)) }
        let c = lame_encode_flush(g, &out, Int32(out.count)); if c > 0 { try h.write(contentsOf: out[0..<Int(c)]) }
        let tag = lame_get_lametag_frame(g, &out, out.count); if tag > 0, tag <= out.count { try h.seek(toOffset: 0); try h.write(contentsOf: out[0..<tag]) }
    }

    private static func video(_ p: Project, _ s: ExportSettings, _ url: URL, _ progress: @escaping Progress) async throws {
        let pro = [.prores422, .prores422hq, .prores4444].contains(s.format), size = size(p.timeline, s.size), b = try await Builder.shared.build(p, BuildOptions(size: size, deep: pro, clear: s.format == .prores4444)), (a, z) = try span(s, b), lev = try leveler(s, b, a, z)
        if !b.missing.isEmpty { throw Problem("These files are missing: \(b.missing.joined(separator: ", ")). Relink or remove them, then export.") }
        let r = try AVAssetReader(asset: b.composition), vo = AVAssetReaderVideoCompositionOutput(videoTracks: b.composition.tracks(withMediaType: .video), videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: pro ? kCVPixelFormatType_64RGBAHalf : kCVPixelFormatType_32BGRA]); vo.videoComposition = b.video; vo.alwaysCopiesSampleData = false; r.add(vo); r.timeRange = Time.range(a, z)
        let at = b.composition.tracks(withMediaType: .audio); var ao: AVAssetReaderAudioMixOutput?; if !at.isEmpty { let o = AVAssetReaderAudioMixOutput(audioTracks: at, audioSettings: pcm); o.audioMix = b.mix; r.add(o); ao = o }
        let w = try AVAssetWriter(outputURL: url, fileType: pro || url.pathExtension == "mov" ? .mov : .mp4), codec: AVVideoCodecType = switch s.format { case .hevc: .hevc; case .prores422: .proRes422; case .prores422hq: .proRes422HQ; case .prores4444: .proRes4444; default: .h264 }
        var vs: [String: Any] = [AVVideoCodecKey: codec, AVVideoWidthKey: size.width, AVVideoHeightKey: size.height, AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]]
        if !pro { let rate = size.width * size.height * min(60, p.timeline.fps) * (0.04 + s.quality * 0.16) * (s.format == .hevc ? 0.55 : 1); var c: [String: Any] = [AVVideoAverageBitRateKey: Int(rate), AVVideoExpectedSourceFrameRateKey: p.timeline.fps, AVVideoMaxKeyFrameIntervalDurationKey: 2]; if codec == .h264 { c[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }; vs[AVVideoCompressionPropertiesKey] = c }
        let vi = AVAssetWriterInput(mediaType: .video, outputSettings: vs); vi.expectsMediaDataInRealTime = false; w.add(vi); w.shouldOptimizeForNetworkUse = !pro
        var ai: AVAssetWriterInput?; if ao != nil { let i = AVAssetWriterInput(mediaType: .audio, outputSettings: pro ? [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 24, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false] : [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 256_000]); w.add(i); ai = i }
        guard r.startReading() else { throw r.error ?? Problem("The timeline couldn't be read.") }; guard w.startWriting() else { throw w.error ?? Problem("The file couldn't be saved there.") }; w.startSession(atSourceTime: Time.cm(a))
        try await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { g in
                g.addTask { await pump(vi, "video") { guard let s = vo.copyNextSampleBuffer() else { return nil }; progress((CMSampleBufferGetPresentationTimeStamp(s).seconds - a) / (z - a)); return s } }
                if let ai, let ao { g.addTask { var lev = lev; await pump(ai, "audio") { guard let s = ao.copyNextSampleBuffer() else { return nil }; if lev != nil, let d = CMSampleBufferGetDataBuffer(s) { var n = 0, q: UnsafeMutablePointer<CChar>?; if CMBlockBufferGetDataPointer(d, atOffset: 0, lengthAtOffsetOut: &n, totalLengthOut: nil, dataPointerOut: &q) == noErr, let q { q.withMemoryRebound(to: Float.self, capacity: n / 4) { lev!.run($0, n / 8, 2) } } }; return s } } }
            }
        } onCancel: { r.cancelReading() }
        if Task.isCancelled || r.status == .failed || w.status == .failed { w.cancelWriting(); try Task.checkCancellation(); throw r.error ?? w.error ?? Problem("The export stopped partway.") }
        w.endSession(atSourceTime: Time.cm(z)); await w.finishWriting(); guard w.status == .completed else { throw w.error ?? Problem("The export couldn't be finished.") }
    }
    private static func pump(_ i: AVAssetWriterInput, _ name: String, _ next: @escaping () -> CMSampleBuffer?) async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in var done = false
            i.requestMediaDataWhenReady(on: DispatchQueue(label: "housecut.export." + name, qos: .userInitiated)) { while !done, i.isReadyForMoreMediaData { guard let s = autoreleasepool(invoking: next), i.append(s) else { done = true; i.markAsFinished(); c.resume(); return } } } }
    }
    private static func gif(_ p: Project, _ s: ExportSettings, _ url: URL, _ progress: Progress) async throws {
        let l = p.timeline, w = 480.0, b = try await Builder.shared.build(p, BuildOptions(size: CGSize(width: w, height: (w * Double(l.height) / Double(l.width) / 2).rounded() * 2))), (a, z) = try span(s, b), n = max(1, Int((z - a) * 12)); guard n <= 1440 else { throw Problem("GIFs can be up to two minutes long. Mark a shorter range first.") }
        let g = AVAssetImageGenerator(asset: b.composition); g.videoComposition = b.video; g.requestedTimeToleranceBefore = .zero; g.requestedTimeToleranceAfter = .zero
        guard let d = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, n, nil) else { throw Problem("The GIF couldn't be saved there.") }; CGImageDestinationSetProperties(d, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for i in 0..<n { try Task.checkCancellation(); CGImageDestinationAddImage(d, try await g.image(at: Time.cm(a + Double(i) / 12)).image, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 1.0 / 12]] as CFDictionary); progress(Double(i) / Double(n)) }
        guard CGImageDestinationFinalize(d) else { throw Problem("The GIF couldn't be saved.") }
    }

    public static func subtitles(_ p: Project, _ f: Format) throws -> String {
        let words = p.spoken(pausesOver: 0); guard !words.isEmpty else { throw Problem("Nothing on the timeline has been transcribed yet.") }
        if f == .txt { return paragraphs(words).map { $0.map(\.text).joined(separator: " ") }.joined(separator: "\n\n") + "\n" }
        func tc(_ t: Double) -> String { let ms = Int((t * 1000).rounded()); return String(format: f == .srt ? "%02d:%02d:%02d,%03d" : "%02d:%02d:%02d.%03d", ms / 3600000, ms / 60000 % 60, ms / 1000 % 60, ms % 1000) }
        return (f == .vtt ? "WEBVTT\n\n" : "") + p.captionLines().enumerated().map { i, l in (f == .srt ? "\(i + 1)\n" : "") + "\(tc(l.start)) --> \(tc(l.end))\n" + l.words.map(\.text).joined(separator: " ") + "\n" }.joined(separator: "\n")
    }
    /// Breaks at long pauses, or at a sentence end once a paragraph is long enough.
    public static func paragraphs(_ w: [Spoken]) -> [[Spoken]] {
        var out: [[Spoken]] = [], cur: [Spoken] = [], count = 0
        for x in w { if let l = cur.last { let end = ".?!".contains(l.text.last ?? " ") || l.isPause; if x.start - l.end > 2.5 || (l.isPause && l.end - l.start > 2.5) || (end && count > 60) { out.append(cur); cur = []; count = 0 } }; cur.append(x); if !x.isPause { count += 1 } }
        if !cur.isEmpty { out.append(cur) }; return out
    }
}
