import Foundation
import AVFoundation
import AppKit
import Accelerate
import UniformTypeIdentifiers

/// Reading files: what they are, their waveforms and pictures, and converting what macOS can't open.
public enum Media {
    public static let ffmpeg: String? = ["/opt/homebrew/bin/ffmpeg", "/usr/local/bin/ffmpeg", "/opt/local/bin/ffmpeg"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static let foreign: Set = ["mkv", "webm", "avi", "wmv", "flv", "ogg", "oga", "opus", "ogv", "mxf", "wma", "ts", "vob"]
    static let native: Set = ["mov", "mp4", "m4v", "mpg", "mpeg", "3gp", "mts", "m2ts", "wav", "mp3", "m4a", "aac", "aif", "aiff", "aifc", "caf", "flac", "bwf", "w64", "rf64", "png", "jpg", "jpeg", "heic", "tif", "tiff", "gif", "bmp", "webp", "psd"]
    public static func supported(_ u: URL) -> Bool { let e = u.pathExtension.lowercased(); return native.contains(e) || foreign.contains(e) }

    /// Files inside folders, in name order.
    public static func expand(_ urls: [URL]) -> [URL] {
        urls.flatMap { u -> [URL] in
            var d: ObjCBool = false; guard FileManager.default.fileExists(atPath: u.path, isDirectory: &d) else { return [] }; if !d.boolValue { return [u] }
            let e = FileManager.default.enumerator(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
            return (e?.allObjects as? [URL] ?? []).filter(supported).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
    }

    public static func probe(_ url: URL) async throws -> MediaItem {
        guard FileManager.default.fileExists(atPath: url.path) else { throw Problem("There's no file at \(url.path).") }
        var m = MediaItem(); m.path = url.path; m.name = url.deletingPathExtension().lastPathComponent
        let type = UTType(filenameExtension: url.pathExtension)
        if type?.conforms(to: .image) == true {
            guard let s = CGImageSourceCreateWithURL(url as CFURL, nil), let p = CGImageSourceCopyPropertiesAtIndex(s, 0, nil) as? [CFString: Any], let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { throw Problem("\(url.lastPathComponent) couldn't be read as a picture.") }
            let turned = (p[kCGImagePropertyOrientation] as? Int ?? 1) > 4; m.kind = .image; m.width = turned ? h : w; m.height = turned ? w : h; m.duration = 5; return m
        }
        var play = url
        if foreign.contains(url.pathExtension.lowercased()) { play = try await convert(url); m.playPath = play.path }
        let a = asset(play); let dur: Double, tracks: [AVAssetTrack]
        do { (dur, tracks) = (try await a.load(.duration).seconds, try await a.load(.tracks)) } catch { throw Problem("\(url.lastPathComponent) couldn't be opened. \(error.localizedDescription)") }
        m.duration = dur
        if let v = tracks.first(where: { $0.mediaType == .video }) {
            let (size, tf, rate, minFrame) = try await v.load(.naturalSize, .preferredTransform, .nominalFrameRate, .minFrameDuration)
            let r = CGRect(origin: .zero, size: size).applying(tf); m.width = Int(abs(r.width).rounded()); m.height = Int(abs(r.height).rounded())
            m.fps = tidy(minFrame.isValid && minFrame.seconds > 0 && abs(1 / minFrame.seconds - Double(rate)) < 1 ? 1 / minFrame.seconds : Double(rate)); m.kind = .video
        } else { m.kind = .audio }
        if let s = tracks.first(where: { $0.mediaType == .audio }), let f = try await s.load(.formatDescriptions).first { m.channels = Int(CMAudioFormatDescriptionGetStreamBasicDescription(f)?.pointee.mChannelsPerFrame ?? 2) }
        guard m.duration.isFinite, m.duration > 0, m.kind == .video || m.channels > 0 else { throw Problem("\(url.lastPathComponent) has no picture or sound House Cut can use.") }
        return m
    }
    static func tidy(_ f: Double) -> Double { [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60].min { abs($0 - f) < abs($1 - f) }.flatMap { abs($0 - f) < 0.02 ? $0 : nil } ?? (f * 1000).rounded() / 1000 }

    public static func asset(_ u: URL) -> AVURLAsset { AVURLAsset(url: u, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true]) }

    /// Makes a copy macOS can play, next to nothing lost, using ffmpeg when it's installed.
    static func convert(_ url: URL) async throws -> URL {
        guard ffmpeg != nil else { throw Problem("macOS can't open .\(url.pathExtension) files. Install ffmpeg (brew install ffmpeg) and House Cut will convert them for you.") }
        let key = Media.key(url), mov = Folder.renders.appendingPathComponent("import-\(key).mov"), wav = Folder.renders.appendingPathComponent("import-\(key).wav")
        for u in [mov, wav] where FileManager.default.fileExists(atPath: u.path) { return u }
        do { let t = mov.deletingLastPathComponent().appendingPathComponent("part-\(UUID().uuidString).mov"); defer { try? FileManager.default.removeItem(at: t) }
            try await runFFmpeg(["-i", url.path, "-map", "0:v:0", "-map", "0:a:0?", "-c:v", "h264_videotoolbox", "-q:v", "75", "-pix_fmt", "yuv420p", "-c:a", "pcm_s16le", t.path]); try FileManager.default.moveItem(at: t, to: mov); return mov
        } catch { try await runFFmpeg(["-i", url.path, "-vn", "-c:a", "pcm_s16le", wav.path]); return wav }
    }
    public static func runFFmpeg(_ args: [String]) async throws {
        guard let f = ffmpeg else { throw Problem("This needs ffmpeg. Install it with: brew install ffmpeg") }
        let p = Process(), e = Pipe(); p.executableURL = URL(fileURLWithPath: f); p.arguments = ["-y", "-nostdin", "-hide_banner", "-loglevel", "error"] + args; p.standardError = e; p.standardOutput = FileHandle.nullDevice
        try await withTaskCancellationHandler {
            let d = try await Task.detached { var d = Data(); try p.runToEnd { d = e.fileHandleForReading.readDataToEndOfFile() }; return d }.value; try Task.checkCancellation()
            guard p.terminationStatus == 0 else { throw Problem("ffmpeg couldn't finish. \(String(decoding: d.suffix(300), as: UTF8.self))") }
        } onCancel: { if p.isRunning { p.terminate() } }
    }
    /// Names a cached file after the source's path, size and date, so a changed file isn't mistaken for the old one.
    public static func key(_ u: URL, _ extra: String = "") -> String {
        let a = try? FileManager.default.attributesOfItem(atPath: u.path); var h: UInt64 = 0xcbf29ce484222325
        for b in "\(u.path)|\(a?[.size] ?? 0)|\((a?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)|\(extra)".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }; return String(h, radix: 36)
    }

    // MARK: Sound

    /// Streams a file's sound as float channels, starting at the file's time 0 even if its audio starts late.
    public static func readAudio(_ url: URL, rate: Double, channels: Int, from: Double = 0, to: Double? = nil, _ body: ([UnsafePointer<Float>], Int) throws -> Void) async throws {
        let a = asset(url); guard let t = try await a.loadTracks(withMediaType: .audio).first else { throw Problem("\(url.lastPathComponent) has no sound.") }
        let r = try AVAssetReader(asset: a), o = AVAssetReaderTrackOutput(track: t, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false])
        o.alwaysCopiesSampleData = false; r.add(o); if from > 0 || to != nil { r.timeRange = CMTimeRange(start: Time.cm(from), end: to.map(Time.cm) ?? .positiveInfinity) }
        guard r.startReading() else { throw r.error ?? Problem("The sound in \(url.lastPathComponent) couldn't be read.") }
        var first = true, split = [[Float]](repeating: [], count: channels)
        func send(_ n: Int) throws { try withExtendedLifetime(split) { let p = split.map { $0.withUnsafeBufferPointer { $0.baseAddress! } }; try body(p, n) } }
        while let s = o.copyNextSampleBuffer() {
            try Task.checkCancellation(); let n = CMSampleBufferGetNumSamples(s); guard n > 0, let b = CMSampleBufferGetDataBuffer(s) else { continue }
            if first { first = false; let late = Int(((CMSampleBufferGetPresentationTimeStamp(s).seconds - from) * rate).rounded()); if late > 0 { split = split.map { _ in [Float](repeating: 0, count: late) }; try send(late) } }
            var raw = [Float](repeating: 0, count: n * channels); CMBlockBufferCopyDataBytes(b, atOffset: 0, dataLength: n * channels * 4, destination: &raw)
            for c in 0..<channels { split[c] = [Float](unsafeUninitializedCapacity: n) { d, k in raw.withUnsafeBufferPointer { cblas_scopy(Int32(n), $0.baseAddress! + c, Int32(channels), d.baseAddress!, 1) }; k = n } }
            try send(n)
        }
        if r.status == .failed { throw r.error ?? Problem("The sound in \(url.lastPathComponent) couldn't be read.") }
    }
    public static func mono(_ url: URL, rate: Double, from: Double = 0, to: Double? = nil) async throws -> [Float] {
        var out: [Float] = []; try await readAudio(url, rate: rate, channels: 1, from: from, to: to) { p, n in out.append(contentsOf: UnsafeBufferPointer(start: p[0], count: n)) }; return out
    }

    public static let peakRate = 200.0
    /// Loudest sample in each 1/200 s, 0-255 on a square-root scale so quiet speech still shows.
    public static func peaks(_ m: MediaItem) async throws -> [UInt8] {
        let f = Folder.sub("Waveforms").appendingPathComponent(key(m.url)); if let d = try? Data(contentsOf: f) { return [UInt8](d) }
        var out: [UInt8] = [], top: Float = 0, k = 0; let step = 80   // 16 kHz
        try await readAudio(m.url, rate: 16000, channels: 1) { p, n in for i in 0..<n { top = max(top, abs(p[0][i])); k += 1; if k == step { out.append(UInt8(min(255, sqrt(top) * 255))); top = 0; k = 0 } } }
        try? Data(out).write(to: f); return out
    }

    // MARK: Pictures

    public static func thumbnail(_ m: MediaItem, at t: Double, height: CGFloat = 90) async -> CGImage? {
        if m.kind == .image { guard let s = CGImageSourceCreateWithURL(m.url as CFURL, nil) else { return nil }; return CGImageSourceCreateThumbnailAtIndex(s, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: height * 2] as CFDictionary) }
        guard m.kind == .video else { return nil }
        let g = AVAssetImageGenerator(asset: asset(m.url)); g.appliesPreferredTrackTransform = true; g.maximumSize = CGSize(width: 0, height: height)
        g.requestedTimeToleranceBefore = Time.cm(1); g.requestedTimeToleranceAfter = Time.cm(1); return try? await g.image(at: Time.cm(min(t, max(0, m.duration - 0.05)))).image
    }
}

// MARK: Multicam sync

public enum Sync {
    /// Lines files up by their sound. The result is each file's offset from the first, plus how sure the match is (0-1).
    public static func bySound(_ items: [MediaItem]) async throws -> [(offset: Double, confidence: Double)] {
        guard items.allSatisfy(\.hasAudio) else { throw Problem("Every angle needs sound to sync by audio. Use Start of file instead, or record camera audio.") }
        var shapes: [[Float]] = []; for m in items { shapes.append(onset(try await Media.peaks(m).map { let v = Float($0) / 255; return v * v })) }
        var out = [(offset: 0.0, confidence: 1.0)]
        for i in 1..<items.count {
            let (lag, sure) = correlate(shapes[0], shapes[i]); var off = Double(lag) / Media.peakRate
            // Then to the sample level, on a stretch both files share.
            let a = max(0, -off), b = min(items[0].duration, items[i].duration - off), mid = a + max(0, (b - a) / 2 - 10), len = min(20, b - mid)
            if len > 2, mid + off - 0.1 >= 0 {
                let x = try await Media.mono(items[0].url, rate: 8000, from: mid, to: mid + len), y = try await Media.mono(items[i].url, rate: 8000, from: mid + off - 0.1, to: mid + off + len + 0.1)
                let (fine, s) = correlate(x, y, within: 0...1600); if s > 0.1 { off += Double(fine) / 8000 - 0.1 }
            }
            out.append((off, sure))
        }
        return out
    }
    /// Rises in level, which match between a close mic and a far one better than level itself.
    static func onset(_ p: [Float]) -> [Float] { var slow: Float = 0; return p.map { v in slow += (v - slow) * 0.05; return v - slow } }
    /// How far `b` lags `a`, in samples, with the normalised peak height.
    static func correlate(_ a: [Float], _ b: [Float], within: ClosedRange<Int>? = nil) -> (Int, Double) {
        guard !a.isEmpty, !b.isEmpty else { return (0, 0) }
        let lg = vDSP_Length(ceil(log2(Double(a.count + b.count)))), n = 1 << Int(lg), h = n / 2; guard let s = vDSP_create_fftsetup(lg, FFTRadix(kFFTRadix2)) else { return (0, 0) }; defer { vDSP_destroy_fftsetup(s) }
        func fwd(_ x: [Float]) -> ([Float], [Float]) {
            let x = x + [Float](repeating: 0, count: n - x.count); var re = [Float](repeating: 0, count: h), im = re
            re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!); x.withUnsafeBytes { vDSP_ctoz($0.bindMemory(to: DSPComplex.self).baseAddress!, 2, &z, 1, vDSP_Length(h)) }; vDSP_fft_zrip(s, &z, 1, lg, FFTDirection(FFT_FORWARD)) } }; return (re, im)
        }
        let (ar, ai) = fwd(a), (br, bi) = fwd(b); var re = [Float](repeating: 0, count: h), im = re; re[0] = ar[0] * br[0]; im[0] = ai[0] * bi[0]
        for k in 1..<h { re[k] = ar[k] * br[k] + ai[k] * bi[k]; im[k] = ar[k] * bi[k] - ai[k] * br[k] }
        var c = [Float](repeating: 0, count: n)
        re.withUnsafeMutableBufferPointer { r in im.withUnsafeMutableBufferPointer { i in var z = DSPSplitComplex(realp: r.baseAddress!, imagp: i.baseAddress!); vDSP_fft_zrip(s, &z, 1, lg, FFTDirection(FFT_INVERSE)); c.withUnsafeMutableBytes { vDSP_ztoc(&z, 1, $0.bindMemory(to: DSPComplex.self).baseAddress!, 2, vDSP_Length(h)) } } }
        var best = (0, -Float.infinity); for l in within ?? (-(a.count - 1)...(b.count - 1)) { let v = c[l < 0 ? n + l : l]; if v > best.1 { best = (l, v) } }
        let e = sqrt(vDSP.sumOfSquares(a)) * sqrt(vDSP.sumOfSquares(b)); return (best.0, e > 0 ? Double(best.1) / Double(e) / Double(4 * n) * 1 : 0)
    }
}

extension Process {
    /// Runs until the program ends. `waitUntilExit` can miss the end when called from a background task, and then it waits forever.
    public func runToEnd(_ meanwhile: () -> Void = {}) throws { let s = DispatchSemaphore(value: 0); terminationHandler = { _ in s.signal() }; try run(); meanwhile(); s.wait() }
}
