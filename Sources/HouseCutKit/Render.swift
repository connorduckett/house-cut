import Foundation
import AVFoundation
import CoreImage
import CoreImage.CIFilterBuiltins
import AppKit

// MARK: Colour

/// Colour correction is baked into a 3D lookup table: one GPU pass however many controls are in use.
public enum Grade {
    static let size = 33
    private static var cache: [ColorSettings: Data] = [:], luts: [String: (Int, [Float])?] = [:]; private static let lock = NSLock()

    public static func apply(_ c: ColorSettings, to i: CIImage) -> CIImage {
        guard !c.isNeutral else { return i }
        let f = CIFilter.colorCubeWithColorSpace(); f.inputImage = i; f.cubeDimension = Float(size); f.cubeData = table(c); f.colorSpace = Look.space; return f.outputImage ?? i
    }
    static func table(_ c: ColorSettings) -> Data {
        lock.lock(); defer { lock.unlock() }; if let d = cache[c] { return d }
        var v = [Float](repeating: 1, count: size * size * size * 4), k = 0; let lut = c.lut.isEmpty ? nil : cube(c.lut)
        for b in 0..<size { for g in 0..<size { for r in 0..<size {
            var p = correct(c, SIMD3(Double(r), Double(g), Double(b)) / Double(size - 1)); if let lut { let q = look(lut, p); p += (q - p) * c.lutAmount }
            for j in 0..<3 { v[k + j] = Float(min(max(p[j], 0), 1)) }; k += 4
        } } }
        let d = v.withUnsafeBytes { Data($0) }; if cache.count > 200 { cache.removeAll() }; cache[c] = d; return d
    }
    /// One pixel, in display-encoded RGB.
    static func correct(_ c: ColorSettings, _ v: SIMD3<Double>) -> SIMD3<Double> {
        func each(_ x: SIMD3<Double>, _ f: (Double) -> Double) -> SIMD3<Double> { SIMD3(f(x.x), f(x.y), f(x.z)) }
        var p = each(v) { pow(max(0, $0), 2.2) } * pow(2, c.exposure)
        p *= SIMD3(1 + c.temperature * 0.4, 1 - c.tint * 0.2, 1 - c.temperature * 0.4) * SIMD3(1 + c.tint * 0.08, 1, 1 + c.tint * 0.08)
        p = each(p) { pow(max(0, $0), 1 / 2.2) }
        if c.contrast != 0 { let s = c.contrast >= 0 ? 1 + c.contrast * 1.2 : 1 + c.contrast * 0.8; p = (p - 0.435) * s + 0.435 }
        let w = SIMD3(0.2126, 0.7152, 0.0722); var y = min(max((p * w).sum(), 0), 1)
        let dark: Double = c.shadows * 0.35 * (1 - y) * (1 - y) * min(1, y * 6 + 0.15), bright: Double = c.highlights * 0.35 * y * y; p += dark + bright
        func wheel(_ w: RGB, _ level: Double, _ k: Double) -> SIMD3<Double> { SIMD3<Double>(w.r + level, w.g + level, w.b + level) * k }
        let lift = wheel(c.lift, c.liftLevel, 0.25), gain = wheel(c.gain, c.gainLevel, 0.5) + 1, gam = wheel(c.gamma, c.gammaLevel, 0.6)
        p = p * gain + lift * (1 - p)
        for j in 0..<3 { p[j] = pow(max(0, p[j]), pow(2, -gam[j] * 1.4)) }
        y = (p * w).sum(); let sat = p.max() > 0 ? (p.max() - p.min()) / p.max() : 0
        let s = max(0, 1 + c.saturation) * (1 + c.vibrance * (1 - min(1, sat))); return SIMD3(repeating: y) + (p - y) * s
    }
    /// Reads a .cube file.
    public static func cube(_ path: String) -> (Int, [Float])? {
        if let c = luts[path] { return c }; var n = 0, v: [Float] = []
        if let s = try? String(contentsOfFile: path, encoding: .utf8) { for l in s.split(whereSeparator: \.isNewline) { let w = l.split(separator: " "); if w.first == "LUT_3D_SIZE", w.count > 1 { n = Int(w[1]) ?? 0 } else if w.count >= 3, let a = Float(w[0]), let b = Float(w[1]), let c = Float(w[2]) { v += [a, b, c] } } }
        let out = n > 1 && n <= 129 && v.count == n * n * n * 3 ? (n, v) : nil; luts[path] = .some(out); return out
    }
    private static func look(_ l: (Int, [Float]), _ p: SIMD3<Double>) -> SIMD3<Double> {
        let n = l.0, q = p.clamped(lowerBound: .zero, upperBound: .one) * Double(n - 1), a = q.rounded(.down), f = q - a; var out = SIMD3<Double>.zero
        for i in 0..<8 { let o = SIMD3<Double>(Double(i & 1), Double(i >> 1 & 1), Double(i >> 2)), c = simd_min3(a + o, Double(n - 1)), w = (0..<3).reduce(1.0) { $0 * (o[$1] == 1 ? f[$1] : 1 - f[$1]) }
            if w > 0 { let k = (Int(c.x) + Int(c.y) * n + Int(c.z) * n * n) * 3; out += SIMD3(Double(l.1[k]), Double(l.1[k + 1]), Double(l.1[k + 2])) * w } }
        return out
    }
    private static func simd_min3(_ a: SIMD3<Double>, _ m: Double) -> SIMD3<Double> { SIMD3(min(a.x, m), min(a.y, m), min(a.z, m)) }

    /// Levels and white balance from the frame itself.
    public static func auto(_ i: CIImage) -> ColorSettings {
        let n = 64; var px = [UInt8](repeating: 0, count: n * n * 4); let s = i.extent
        let small = i.transformed(by: CGAffineTransform(translationX: -s.minX, y: -s.minY).concatenating(CGAffineTransform(scaleX: CGFloat(n) / s.width, y: CGFloat(n) / s.height)))
        Look.context.render(small, toBitmap: &px, rowBytes: n * 4, bounds: CGRect(x: 0, y: 0, width: n, height: n), format: .RGBA8, colorSpace: Look.space)
        var ys: [Double] = [], sum = SIMD3<Double>.zero, k = 0.0
        for j in stride(from: 0, to: px.count, by: 4) { let p = SIMD3(Double(px[j]), Double(px[j + 1]), Double(px[j + 2])) / 255, y = p.x * 0.2126 + p.y * 0.7152 + p.z * 0.0722; ys.append(y); if y > 0.15, y < 0.9, p.max() - p.min() < 0.35 { sum += p; k += 1 } }
        ys.sort(); let lo = ys[ys.count / 50], hi = ys[ys.count * 49 / 50], mid = ys[ys.count / 2]; var c = ColorSettings()
        c.exposure = min(max(log2(0.92 / max(hi, 0.1)) * 2.2 * 0.6, -1.2), 1.5); c.liftLevel = min(max((0.03 - lo) * 2, -0.4), 0.1); c.gammaLevel = min(max((0.42 - mid) * 0.5, -0.2), 0.25)
        if k > 40 { let a = sum / k; c.temperature = min(max((a.z - a.x) / max(0.1, a.x + a.z) * 1.6, -0.5), 0.5); c.tint = min(max((a.y - (a.x + a.z) / 2) / max(0.1, a.y) * 1.6, -0.4), 0.4) }
        c.vibrance = 0.12; return c
    }
}

// MARK: One frame

/// A picture on one video layer for a stretch of the timeline.
struct Layer {
    var clip: Clip, track: CMPersistentTrackID?, mask: CMPersistentTrackID?, turn: CGImagePropertyOrientation = .up, still: String? = nil
    /// Source time = (timeline time - clip.start) * speed + clip.inPoint + offset
    var offset = 0.0, angle: Int?
}
struct Caption { var start, end: Double, words: [(String, Double, Double)] }

final class Instruction: NSObject, AVVideoCompositionInstructionProtocol {
    let timeRange: CMTimeRange, enablePostProcessing = false, containsTweening = true, requiredSourceTrackIDs: [NSValue]?, passthroughTrackID = kCMPersistentTrackID_Invalid
    let layers: [Layer], captions: [Caption], look: CaptionSettings, clear: Bool, cams: Int
    init(_ r: CMTimeRange, _ l: [Layer], captions: [Caption], look: CaptionSettings, clear: Bool, cams: Int) {
        timeRange = r; layers = l; self.captions = captions; self.look = look; self.clear = clear; self.cams = cams
        requiredSourceTrackIDs = Set(l.flatMap { [$0.track, $0.mask].compactMap { $0 } }).sorted().map { NSNumber(value: $0) }
    }
}

public enum Look {
    public static let space = CGColorSpace(name: CGColorSpace.itur_709)!
    public static let context = CIContext(options: [.cacheIntermediates: false, .name: "House Cut"])
    /// Which camera is live while cutting multicam. Read on every frame, so switching never waits for a rebuild.
    public static var liveAngle: Int?
    /// Set while the scopes are on screen.
    public static var onScope: (([UInt8], Int, Int) -> Void)?
    private static let stills = NSCache<NSString, CIImage>(), texts = NSCache<NSString, CIImage>()

    static func still(_ p: String) -> CIImage? { if let i = stills.object(forKey: p as NSString) { return i }; guard let i = CIImage(contentsOf: URL(fileURLWithPath: p), options: [.applyOrientationProperty: true]) else { return nil }; stills.setObject(i, forKey: p as NSString); return i }

    static func compose(_ ins: Instruction, at t: Double, size: CGSize, frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let full = CGRect(origin: .zero, size: size); var out = CIImage(color: ins.clear ? .clear : .black).cropped(to: full)
        if ins.cams > 0 { return grid(ins, t, size, out, frame) }
        for l in ins.layers { if let i = picture(l, t, size, frame) { out = i.composited(over: out) } }
        for c in ins.captions where t >= c.start && t < c.end { if let i = caption(c, ins.look, t, size) { out = i.composited(over: out) } }
        return out.cropped(to: full)
    }

    static func picture(_ l: Layer, _ t: Double, _ size: CGSize, _ frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage? {
        let c = l.clip, local = t - c.start
        var alpha = c.opacity
        if c.dissolve > 0, local < c.dissolve { alpha *= max(0, local / c.dissolve) }
        if c.fadeIn > 0, local < c.fadeIn { alpha *= max(0, local / c.fadeIn) }; if c.fadeOut > 0, c.duration - local < c.fadeOut { alpha *= max(0, (c.duration - local) / c.fadeOut) }
        guard alpha > 0.001 else { return nil }
        var i: CIImage
        if let ti = c.title { i = title(ti, size) } else if let s = l.still { guard let x = still(s) else { return nil }; i = x } else { guard let id = l.track, let b = frame(id) else { return nil }; i = CIImage(cvPixelBuffer: b, options: [.colorSpace: space]).oriented(l.turn) }
        i = i.transformed(by: CGAffineTransform(translationX: -i.extent.minX, y: -i.extent.minY)); let src = i.extent
        guard src.width > 0, src.height > 0 else { return nil }

        // Subject mask, then colour, so a grade can apply to one side of it.
        let graded = Grade.apply(c.color, to: i); var done = c.color.target == .everything ? graded : i
        if let m = c.mask, let id = l.mask, let b = frame(id) {
            var k = CIImage(cvPixelBuffer: b, options: [.colorSpace: NSNull()]); k = k.transformed(by: CGAffineTransform(scaleX: src.width / k.extent.width, y: src.height / k.extent.height)).clampedToExtent()
            if m.grow != 0 { let f = m.grow > 0 ? CIFilter.morphologyMaximum() as CIFilter : CIFilter.morphologyMinimum() as CIFilter; f.setValue(k, forKey: kCIInputImageKey); f.setValue(abs(m.grow) * 0.02 * src.height, forKey: kCIInputRadiusKey); k = f.outputImage ?? k }
            if m.feather > 0 { k = k.applyingGaussianBlur(sigma: m.feather * 0.03 * src.height) }; if m.invert { k = k.applyingFilter("CIColorInvert") }; k = k.cropped(to: src)
            func mix(_ top: CIImage, _ under: CIImage) -> CIImage { let f = CIFilter.blendWithRedMask(); f.inputImage = top; f.backgroundImage = under; f.maskImage = k; return f.outputImage ?? top }
            if c.color.target == .subject { done = mix(graded, i) } else if c.color.target == .background { done = mix(i, graded) }
            switch m.effect {
            case .cutout: done = mix(done, CIImage(color: .clear).cropped(to: src))
            case .blurBackground: done = mix(done, done.clampedToExtent().applyingGaussianBlur(sigma: m.amount * 0.05 * src.height).cropped(to: src))
            case .dimBackground: done = mix(done, done.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: -m.amount * 4]))
            case .monoBackground: done = mix(done, done.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1 - m.amount * 2 < 0 ? 0 : 1 - m.amount * 2]))
            case .none: break
            }
        }
        if c.cropLeft + c.cropRight + c.cropTop + c.cropBottom > 0 { done = done.cropped(to: CGRect(x: src.width * c.cropLeft, y: src.height * c.cropBottom, width: max(0, src.width * (1 - c.cropLeft - c.cropRight)), height: max(0, src.height * (1 - c.cropTop - c.cropBottom)))) }

        // Fit or fill, reframe, then the clip's own position.
        var tf = CGAffineTransform(translationX: -src.midX, y: -src.midY); let path = c.reframe?.isEmpty == false ? c.reframe : nil
        if c.title == nil {
            let fit = min(size.width / src.width, size.height / src.height), cover = max(size.width / src.width, size.height / src.height), s = c.fill || path != nil ? cover : fit
            if let path { let p = center(path, at: local * c.speed + c.inPoint + l.offset), w = src.width * s, h = src.height * s, mx = max(0, (w - size.width) / 2) / s, my = max(0, (h - size.height) / 2) / s
                tf = tf.concatenating(CGAffineTransform(translationX: min(max((0.5 - p.x) * src.width, -mx), mx), y: min(max((p.y - 0.5) * src.height, -my), my))) }
            tf = tf.concatenating(CGAffineTransform(scaleX: s, y: s))
        }
        tf = tf.concatenating(CGAffineTransform(scaleX: c.flip ? -c.scale : c.scale, y: c.scale)).concatenating(CGAffineTransform(rotationAngle: -c.rotation * .pi / 180)).concatenating(CGAffineTransform(translationX: size.width * (0.5 + c.x), y: size.height * (0.5 - c.y)))
        done = done.transformed(by: tf, highQualityDownsample: abs(tf.a) < 0.6)
        if alpha < 0.999 { done = done.applyingFilter("CIColorMatrix", parameters: ["inputAVector": CIVector(x: 0, y: 0, z: 0, w: alpha)]) }
        return done
    }
    /// Where the reframed view looks at a source time.
    static func center(_ p: [FramePoint], at t: Double) -> CGPoint {
        var a = 0, b = p.count; while a < b { let m = (a + b) / 2; if p[m].t <= t { a = m + 1 } else { b = m } }
        guard a > 0 else { return CGPoint(x: p[0].x, y: p[0].y) }; let l = p[a - 1]; guard a < p.count, !p[a].jump else { return CGPoint(x: l.x, y: l.y) }
        let n = p[a], f = (t - l.t) / max(1e-6, n.t - l.t); return CGPoint(x: l.x + (n.x - l.x) * f, y: l.y + (n.y - l.y) * f)
    }

    /// Every camera at once, the live one outlined.
    private static func grid(_ ins: Instruction, _ t: Double, _ size: CGSize, _ base: CIImage, _ frame: (CMPersistentTrackID) -> CVPixelBuffer?) -> CIImage {
        let cols = Int(ceil(sqrt(Double(ins.cams)))), rows = (ins.cams + cols - 1) / cols; let w = size.width / CGFloat(cols), h = size.height / CGFloat(rows), live = liveAngle; var out = base
        for l in ins.layers { guard let a = l.angle else { continue }; let cell = CGRect(x: CGFloat(a % cols) * w, y: size.height - CGFloat(a / cols + 1) * h, width: w, height: h), on = a == (live ?? l.clip.angle)
            let edge = max(2, size.height * 0.006)
            var c = l.clip; c.scale = 1; c.x = 0; c.y = 0; c.rotation = 0; c.opacity = 1; c.reframe = nil; c.mask = nil; c.fadeIn = 0; c.fadeOut = 0; c.dissolve = 0; var n = l; n.clip = c; let r = cell.insetBy(dx: edge, dy: edge)
            if let i = picture(n, t, r.size, frame) { let p = i.cropped(to: CGRect(origin: .zero, size: r.size)).transformed(by: CGAffineTransform(translationX: r.minX, y: r.minY)); if on { out = CIImage(color: CIColor(red: 0.8, green: 0.33, blue: 0.75)).cropped(to: p.extent.insetBy(dx: -edge, dy: -edge)).composited(over: out) }; out = p.composited(over: out) } }
        return out.cropped(to: CGRect(origin: .zero, size: size))
    }

    // MARK: Text

    static func ns(_ c: RGB, _ a: CGFloat = 1) -> NSColor { NSColor(colorSpace: .sRGB, components: [c.r, c.g, c.b, a], count: 4) }
    static func font(_ name: String, _ s: CGFloat, bold: Bool) -> NSFont { let d = NSFontDescriptor(fontAttributes: [.family: name]); let f = (bold ? NSFont(descriptor: d.withSymbolicTraits(.bold), size: s).flatMap { $0.familyName == NSFont(descriptor: d, size: s)?.familyName ? $0 : nil } : nil) ?? NSFont(descriptor: d, size: s) ?? .systemFont(ofSize: s, weight: bold ? .bold : .regular); return f }
    private static func draw(_ size: CGSize, key: String, _ f: () -> Void) -> CIImage {
        let k = key as NSString; if let i = texts.object(forKey: k) { return i }
        let w = max(1, Int(size.width)), h = max(1, Int(size.height)); guard let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return CIImage.empty() }
        NSGraphicsContext.saveGraphicsState(); NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false); f(); NSGraphicsContext.restoreGraphicsState()
        let i = c.makeImage().map { CIImage(cgImage: $0) } ?? .empty(); texts.setObject(i, forKey: k); return i
    }
    /// Titles are drawn as a full frame, so position and scale work the same way as for video.
    static func title(_ t: TitleSettings, _ size: CGSize) -> CIImage {
        draw(size, key: "\(t)|\(size)") {
            let fs = size.height * t.size, para = NSMutableParagraphStyle(); para.alignment = t.style == .lowerThird || t.align < 0 ? .left : t.align > 0 ? .right : .center
            func text(_ s: String, _ k: CGFloat, _ bold: Bool, _ shadow: Bool) -> NSAttributedString {
                var a: [NSAttributedString.Key: Any] = [.font: font(t.font, fs * k, bold: bold), .foregroundColor: ns(t.color), .paragraphStyle: para]
                if shadow { let sh = NSShadow(); sh.shadowColor = NSColor.black.withAlphaComponent(0.55); sh.shadowBlurRadius = fs * 0.12; sh.shadowOffset = NSSize(width: 0, height: -fs * 0.03); a[.shadow] = sh }
                return NSAttributedString(string: s, attributes: a)
            }
            let wide = size.width * 0.86, main = text(t.text, 1, t.bold, t.style == .plain), sub = text(t.subtitle, 0.55, false, t.style == .plain), opt: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
            let a = main.boundingRect(with: CGSize(width: wide, height: 9999), options: opt).size, b = t.subtitle.isEmpty ? .zero : sub.boundingRect(with: CGSize(width: wide, height: 9999), options: opt).size
            let h = a.height + b.height, w = ceil(max(a.width, b.width)) + 2, pad = fs * 0.4, x: CGFloat, y: CGFloat
            if t.style == .lowerThird { x = size.width * 0.07 + pad; y = size.height * 0.1 + pad } else { x = t.align < 0 ? size.width * 0.07 : t.align > 0 ? size.width * 0.93 - w : (size.width - w) / 2; y = (size.height - h) / 2 }
            if t.style != .plain { let r = CGRect(x: x - pad, y: y - pad * 0.6, width: w + pad * 2, height: h + pad * 1.2); ns(t.barColor, 0.94).setFill(); NSBezierPath(roundedRect: r, xRadius: fs * 0.12, yRadius: fs * 0.12).fill() }
            main.draw(with: CGRect(x: x, y: y + b.height, width: w, height: a.height), options: opt); if b != .zero { sub.draw(with: CGRect(x: x, y: y, width: w, height: b.height), options: opt) }
        }
    }
    static func caption(_ c: Caption, _ s: CaptionSettings, _ t: Double, _ size: CGSize) -> CIImage? {
        let now = s.highlight ? c.words.lastIndex { $0.1 <= t } ?? 0 : -1, fs = min(size.height, size.width * 1.2) * s.size
        return draw(CGSize(width: size.width, height: size.height), key: "\(c.start)|\(c.words.map(\.0))|\(now)|\(s)|\(size)") {
            let a = NSMutableAttributedString(), p = NSMutableParagraphStyle(); p.alignment = .center; let f = font("Avenir Next", fs, bold: true)
            for (i, w) in c.words.enumerated() { let x = w.0.trimmingCharacters(in: .whitespaces); a.append(NSAttributedString(string: (i > 0 ? " " : "") + (s.upper ? x.uppercased() : x), attributes: [.font: f, .foregroundColor: i == now ? ns(RGB(1, 0.72, 0.95)) : NSColor.white, .paragraphStyle: p])) }
            let w = size.width * 0.84, opt: NSString.DrawingOptions = [.usesLineFragmentOrigin], b = a.boundingRect(with: CGSize(width: w, height: 9999), options: opt).size, y = size.height * (1 - s.y) - b.height / 2, pad = fs * 0.35
            NSColor.black.withAlphaComponent(0.62).setFill(); NSBezierPath(roundedRect: CGRect(x: (size.width - b.width) / 2 - pad, y: y - pad * 0.45, width: b.width + pad * 2, height: b.height + pad * 0.9), xRadius: fs * 0.25, yRadius: fs * 0.25).fill()
            a.draw(with: CGRect(x: (size.width - w) / 2, y: y, width: w, height: b.height), options: opt)
        }
    }
}

public class Compositor: NSObject, AVVideoCompositing {
    class var format: OSType { kCVPixelFormatType_32BGRA }
    public var sourcePixelBufferAttributes: [String: any Sendable]? { [kCVPixelBufferPixelFormatTypeKey as String: [Self.format, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange], kCVPixelBufferMetalCompatibilityKey as String: true] }
    public var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { [kCVPixelBufferPixelFormatTypeKey as String: Self.format, kCVPixelBufferMetalCompatibilityKey as String: true] }
    private let queue = DispatchQueue(label: "housecut.compositor", qos: .userInteractive); private var cancelled = false, lastScope = 0.0
    public func renderContextChanged(_ c: AVVideoCompositionRenderContext) {}
    public func cancelAllPendingVideoCompositionRequests() { queue.sync { cancelled = true }; queue.async { self.cancelled = false } }
    public func startRequest(_ r: AVAsynchronousVideoCompositionRequest) {
        queue.async { autoreleasepool {
            guard !self.cancelled else { r.finishCancelledRequest(); return }
            guard let ins = r.videoCompositionInstruction as? Instruction, let b = r.renderContext.newPixelBuffer() else { r.finish(with: Problem("A frame couldn't be drawn.")); return }
            let size = CGSize(width: CVPixelBufferGetWidth(b), height: CVPixelBufferGetHeight(b)), i = Look.compose(ins, at: r.compositionTime.seconds, size: size) { r.sourceFrame(byTrackID: $0) }
            CVBufferSetAttachment(b, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate); CVBufferSetAttachment(b, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate); CVBufferSetAttachment(b, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
            Look.context.render(i, to: b, bounds: CGRect(origin: .zero, size: size), colorSpace: Look.space); r.finish(withComposedVideoFrame: b)
            if let f = Look.onScope, CACurrentMediaTime() - self.lastScope > 0.08 { self.lastScope = CACurrentMediaTime(); let w = 256, h = 144; var px = [UInt8](repeating: 0, count: w * h * 4)
                Look.context.render(CIImage(cvPixelBuffer: b).transformed(by: CGAffineTransform(scaleX: CGFloat(w) / size.width, y: CGFloat(h) / size.height)), toBitmap: &px, rowBytes: w * 4, bounds: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: Look.space); f(px, w, h) }
        } }
    }
}
/// Half-float frames, for ProRes.
public final class DeepCompositor: Compositor { override class var format: OSType { kCVPixelFormatType_64RGBAHalf } }
