import Foundation
import AVFoundation
import Vision
import CoreImage

/// Finding and following people and objects, with Apple's on-device vision models.
public enum Subject {
    /// Frames of a file between two source times, upright size limited to `width`.
    private static func frames(_ m: MediaItem, _ a: Double, _ b: Double, width: Int, every: Double = 0, _ body: (CVPixelBuffer, Double) async throws -> Void) async throws -> CGImagePropertyOrientation {
        let as_ = Media.asset(m.url); guard let t = try await as_.loadTracks(withMediaType: .video).first else { throw Problem("\(m.name) has no picture.") }
        let (tf, size) = try await t.load(.preferredTransform, .naturalSize), d = Int((atan2(tf.b, tf.a) * 180 / .pi).rounded()), turn: CGImagePropertyOrientation = d == 90 ? .right : abs(d) == 180 ? .down : d == -90 ? .left : .up
        let s = min(1, Double(width) / max(size.width, size.height)), r = try AVAssetReader(asset: as_)
        let o = AVAssetReaderTrackOutput(track: t, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: Int(size.width * s) / 2 * 2, kCVPixelBufferHeightKey as String: Int(size.height * s) / 2 * 2, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]); o.alwaysCopiesSampleData = false; r.add(o)
        r.timeRange = Time.range(max(0, a), b); guard r.startReading() else { throw r.error ?? Problem("\(m.name) couldn't be read.") }; var next = -Double.infinity
        while let sb = o.copyNextSampleBuffer() { try Task.checkCancellation(); guard let px = CMSampleBufferGetImageBuffer(sb) else { continue }; let pt = CMSampleBufferGetPresentationTimeStamp(sb).seconds; if pt < next { continue }; next = pt + every - 0.001; try await body(px, pt) }
        if r.status == .failed { throw r.error ?? Problem("\(m.name) couldn't be read.") }; return turn
    }
    private static func turn(_ m: MediaItem) async throws -> CGImagePropertyOrientation {
        guard let t = try await Media.asset(m.url).loadTracks(withMediaType: .video).first else { return .up }; let tf = try await t.load(.preferredTransform), d = Int((atan2(tf.b, tf.a) * 180 / .pi).rounded()); return d == 90 ? .right : abs(d) == 180 ? .down : d == -90 ? .left : .up
    }

    // MARK: Masking

    /// Small copy of the model's label map: which object owns each cell.
    private struct Labels { var w = 0, h = 0, v: [UInt8] = []
        init(_ o: VNInstanceMaskObservation) { let b = o.instanceMask; CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }; let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b), p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self); w = min(160, W); h = min(90, H); v = [UInt8](repeating: 0, count: w * h); for y in 0..<h { for x in 0..<w { v[y * w + x] = p[(y * H + H / 2) / h * row + (x * W + W / 2) / w] } } }
        /// The object at a point (0-1, top-left origin), or the nearest one within reach.
        func at(_ p: CGPoint) -> UInt8 { let px = Int(p.x * Double(w)), py = Int(p.y * Double(h)); var best: UInt8 = 0, far = 14 * 14 + 1; for y in max(0, py - 14)..<min(h, py + 15) { for x in max(0, px - 14)..<min(w, px + 15) where v[y * w + x] != 0 { let d = (x - px) * (x - px) + (y - py) * (y - py); if d < far { far = d; best = v[y * w + x] } } }; return best }
        func cells(_ l: UInt8) -> [Bool] { v.map { $0 == l } }
        /// The box around each object, in Vision's bottom-left coordinates.
        var boxes: [CGRect] { var b: [UInt8: (Int, Int, Int, Int, Int)] = [:]; for y in 0..<h { for x in 0..<w { let l = v[y * w + x]; if l == 0 { continue }; let o = b[l] ?? (x, x, y, y, 0); b[l] = (min(o.0, x), max(o.1, x), min(o.2, y), max(o.3, y), o.4 + 1) } }; return b.values.filter { $0.4 > w * h / 150 }.map { CGRect(x: Double($0.0) / Double(w), y: 1 - Double($0.3 + 1) / Double(h), width: Double($0.1 - $0.0 + 1) / Double(w), height: Double($0.3 - $0.2 + 1) / Double(h)) } }
        /// The object that overlaps the last known shape best.
        func match(_ prev: [Bool]) -> UInt8 { guard prev.count == v.count else { return 0 }; var both = [Int](repeating: 0, count: 256), size = both, was = 0; for i in v.indices { let l = Int(v[i]); size[l] += 1; if prev[i] { was += 1; both[l] += 1 } }
            let r = (1..<256).max { Double(both[$0]) / Double(max(1, size[$0] + was - both[$0])) < Double(both[$1]) / Double(max(1, size[$1] + was - both[$1])) }!; return both[r] * 5 > min(was, size[r]) ? UInt8(r) : 0 }
    }
    private static func instances(_ h: VNImageRequestHandler, people: Bool) throws -> VNInstanceMaskObservation? { if people { let r = VNGeneratePersonInstanceMaskRequest(); try h.perform([r]); return r.results?.first }; let r = VNGenerateForegroundInstanceMaskRequest(); try h.perform([r]); return r.results?.first }

    /// Cuts a subject out of source seconds [from, to]. With a point, whatever is there at time `at` is followed both ways. Without one, everybody in shot is kept.
    public static func mask(_ m: MediaItem, from: Double, to: Double, point: CGPoint?, at: Double, _ progress: @escaping Progress = { _ in }) async throws -> MaskSettings {
        let name = "mask-\(Media.key(m.url, UUID().uuidString)).mov", part = Folder.renders.appendingPathComponent("part-" + name), out = Folder.renders.appendingPathComponent(name), dir = try await turn(m), a = max(0, from), b = min(m.duration, to), span = max(0.01, b - a)
        defer { try? FileManager.default.removeItem(at: part) }
        var chosen: [Int: UInt8] = [:], people = false, shape: [Bool] = [], had = 0
        func key(_ t: Double) -> Int { Int((t * 1000).rounded()) }
        if let point {
            // Find what was clicked, then work back to the start of the clip.
            var back: [(Int, Labels, Labels?)] = []; let stop = min(max(at, a), b - 0.001)
            _ = try await frames(m, a, min(b, stop + 0.05), width: 960) { px, t in if t > stop + 0.02 { return }; let h = VNImageRequestHandler(cvPixelBuffer: px, orientation: dir)
                let f = try instances(h, people: false).map(Labels.init), p = try instances(h, people: true).map(Labels.init); if let f = f ?? p { back.append((key(t), f, p)) }; progress((t - a) / span * 0.4) }
            guard let last = back.last else { throw Problem("Nothing stands out from the background there. Try a frame where the subject is clearer.") }
            let l = last.1.at(point); if l != 0 { shape = last.1.cells(l); chosen[last.0] = l }
            // A person standing at a pulpit can come back as one object. If the people model finds them cleanly inside it, follow just the person.
            if let p = last.2 { let q = p.at(point); if q != 0 { let who = p.cells(q), n = who.filter { $0 }.count, inside = l == 0 || who.count != shape.count ? n : zip(who, shape).filter { $0 && $1 }.count; if l == 0 || (inside * 100 > n * 70 && n * 100 < shape.filter({ $0 }).count * 85) { people = true; chosen[last.0] = q; shape = who } } }
            guard chosen[last.0] != nil else { throw Problem("There's no clear subject where you clicked. Click the middle of the person or object.") }
            if shape.filter({ $0 }).count > shape.count * 92 / 100 { throw Problem("Nothing stands out from the background there. Try a frame where the subject is clearer.") }
            var s = shape; for e in back.dropLast().reversed() { guard let l = people ? e.2 : e.1 else { continue }; let n = l.match(s); chosen[e.0] = n; if n != 0 { s = l.cells(n) } }
        }
        let clicked = chosen.keys.max() ?? -1, seq = VNSequenceRequestHandler(), person = VNGeneratePersonSegmentationRequest(); person.qualityLevel = .accurate; person.outputPixelFormat = kCVPixelFormatType_OneComponent8
        var w: AVAssetWriter?, input: AVAssetWriterInput!, ad: AVAssetWriterInputPixelBufferAdaptor!, count = 0; let base = point == nil ? 0 : (min(max(at, a), b) - a) / span * 0.4
        let ctx = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        _ = try await frames(m, a, b, width: 1280) { px, t in
            var matte: CVPixelBuffer?; let h = VNImageRequestHandler(cvPixelBuffer: px, orientation: dir)
            if point == nil { try seq.perform([person], on: px, orientation: dir); matte = person.results?.first?.pixelBuffer }
            else if let o = try instances(h, people: people) { let l = Labels(o); var id = chosen[key(t)]; if id == nil || key(t) > clicked { id = l.match(shape); if id != 0 { shape = l.cells(id!) } }; if let id, id != 0, o.allInstances.contains(Int(id)) { matte = try o.generateScaledMaskForImage(forInstances: [Int(id)], from: h) } }
            let up = dir == .left || dir == .right, W = up ? CVPixelBufferGetHeight(px) : CVPixelBufferGetWidth(px), H = up ? CVPixelBufferGetWidth(px) : CVPixelBufferGetHeight(px)
            if w == nil { let n = try AVAssetWriter(outputURL: part, fileType: .mov); input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: W, AVVideoHeightKey: H, AVVideoCompressionPropertiesKey: [AVVideoQualityKey: 0.8]])
                ad = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferWidthKey as String: W, kCVPixelBufferHeightKey as String: H, kCVPixelBufferIOSurfacePropertiesKey as String: [:]]); n.add(input); guard n.startWriting() else { throw n.error ?? Problem("The mask couldn't be saved.") }; n.startSession(atSourceTime: .zero); w = n }
            var buf: CVPixelBuffer?; CVPixelBufferPoolCreatePixelBuffer(nil, ad.pixelBufferPool!, &buf); guard let buf else { throw Problem("The mask couldn't be saved.") }; let r = CGRect(x: 0, y: 0, width: W, height: H); var i = CIImage(color: .black).cropped(to: r)
            if let matte { had += 1; let whole = CIImage(cvPixelBuffer: matte, options: [.colorSpace: NSNull()]), k = whole.applyingFilter("CIColorMatrix", parameters: ["inputGVector": CIVector(x: 1, y: 0, z: 0), "inputBVector": CIVector(x: 1, y: 0, z: 0), "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0), "inputBiasVector": CIVector(x: 0, y: 0, z: 0, w: 1)]).cropped(to: whole.extent); i = k.transformed(by: CGAffineTransform(scaleX: CGFloat(W) / k.extent.width, y: CGFloat(H) / k.extent.height)).cropped(to: r) }
            ctx.render(i, to: buf, bounds: r, colorSpace: nil); while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(2)) }
            ad.append(buf, withPresentationTime: Time.cm(max(0, t - a))); count += 1; progress(base + (1 - base) * (t - a) / span)
        }
        guard let w, count > 0 else { throw Problem("No frames could be read for the mask.") }; input.markAsFinished(); await w.finishWriting(); guard w.status == .completed else { throw w.error ?? Problem("The mask couldn't be saved.") }
        guard had > 0 else { throw Problem(point == nil ? "No people were found in this clip. Click the subject instead." : "The subject couldn't be followed.") }
        try FileManager.default.moveItem(at: part, to: out); var s = MaskSettings(); s.file = name; s.from = a; s.to = b; return s
    }

    // MARK: Reframing

    /// Follows whoever is speaking on screen and returns a smooth path for a crop to take.
    public static func follow(_ m: MediaItem, from: Double, to: Double, _ progress: @escaping Progress = { _ in }) async throws -> [FramePoint] {
        if m.kind == .image { return [FramePoint(t: 0, x: 0.5, y: 0.5)] }
        let dir = try await turn(m), a = max(0, from), b = min(m.duration, to), step = 0.2; var seen: [(t: Double, p: CGPoint?, cut: Bool)] = [], last: CGPoint?, lost = 0, old: [Float] = []
        _ = try await frames(m, a, b, width: 960, every: step) { px, t in
            let now = Self.tiny(px), cut = !old.isEmpty && zip(now, old).reduce(Float(0)) { $0 + abs($1.0 - $1.1) } / Float(now.count) > 0.14; old = now; if cut { last = nil; lost = 0 }
            let h = VNImageRequestHandler(cvPixelBuffer: px, orientation: dir), face = VNDetectFaceRectanglesRequest(), body = VNDetectHumanRectanglesRequest(); body.upperBodyOnly = true; try h.perform([face, body])
            func pick(_ r: [CGRect]) -> CGPoint? { r.map { r -> (CGPoint, Double) in let c = CGPoint(x: r.midX, y: 1 - r.midY); return (c, Double(r.width * r.height).squareRoot() - (last.map { abs($0.x - c.x) * 0.8 } ?? 0)) }.max { $0.1 < $1.1 }?.0 }
            var p = pick((face.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox)) ?? pick((body.results ?? []).filter { $0.confidence > 0.5 }.map(\.boundingBox))
            if p == nil { p = pick(try instances(h, people: false).map { Labels($0).boxes.filter { $0.width < 0.8 } } ?? []) }   // turned away, or small in the frame
            // One odd detection far away is noise until it lasts.
            if let q = p, let l = last, abs(q.x - l.x) > 0.25, lost < 4 { lost += 1; p = nil } else if p != nil { lost = 0; last = p }
            seen.append((t, p, cut)); progress((t - a) / max(0.01, b - a))
        }
        guard seen.contains(where: { $0.p != nil }) else { return [FramePoint(t: a, x: 0.5, y: 0.5)] }
        var out: [FramePoint] = [], i = 0
        while i < seen.count { var j = i + 1; while j < seen.count, !seen[j].cut { j += 1 }; let shot = Array(seen[i..<j]); i = j
            guard let first = shot.compactMap(\.p).first else { out.append(FramePoint(t: shot[0].t, x: out.last?.x ?? 0.5, y: out.last?.y ?? 0.5, jump: true)); continue }
            var cur = first; let raw = shot.map { s -> CGPoint in if let p = s.p { cur = p }; return cur }
            // Hold still through small movements, the way a camera operator would, then glide.
            var hold = raw[0], moving = false; let held = raw.map { p -> CGPoint in let dx = p.x - hold.x, dy = p.y - hold.y; if abs(dx) > 0.04 || abs(dy) > 0.08 { moving = true }; if moving { hold.x += dx * 0.7; hold.y += dy * 0.7; if abs(dx) < 0.012, abs(dy) < 0.02 { moving = false } }; return hold }
            for k in held.indices { var sx = 0.0, sy = 0.0, sw = 0.0; for d in -6...6 { let q = min(max(k + d, 0), held.count - 1), w = exp(-Double(d * d) / 14); sx += held[q].x * w; sy += held[q].y * w; sw += w }; out.append(FramePoint(t: shot[k].t, x: sx / sw, y: sy / sw, jump: k == 0)) }
        }
        // Points on a straight line add nothing.
        var slim: [FramePoint] = []; for (k, p) in out.enumerated() { if k > 0, k < out.count - 1, !p.jump, !out[k + 1].jump, let l = slim.last { let n = out[k + 1], f = (p.t - l.t) / max(1e-6, n.t - l.t); if abs(l.x + (n.x - l.x) * f - p.x) < 0.001, abs(l.y + (n.y - l.y) * f - p.y) < 0.001, p.t - l.t < 5 { continue } }; slim.append(p) }
        return slim
    }
    /// 32 x 18 brightness thumbnail, for spotting camera cuts.
    private static func tiny(_ b: CVPixelBuffer) -> [Float] { CVPixelBufferLockBaseAddress(b, .readOnly); defer { CVPixelBufferUnlockBaseAddress(b, .readOnly) }; let W = CVPixelBufferGetWidth(b), H = CVPixelBufferGetHeight(b), row = CVPixelBufferGetBytesPerRow(b), p = CVPixelBufferGetBaseAddress(b)!.assumingMemoryBound(to: UInt8.self); var v: [Float] = []; for y in 0..<18 { for x in 0..<32 { let q = p + (y * H + H / 2) / 18 * row + (x * W + W / 2) / 32 * 4; v.append((Float(q[0]) + Float(q[1]) + Float(q[2])) / 765) } }; return v }
}
