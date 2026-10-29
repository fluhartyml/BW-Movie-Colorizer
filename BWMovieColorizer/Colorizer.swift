//
//  Colorizer.swift
//  BWMovieColorizer
//
//  One frame in, its color out — DDColor (Apache-2.0, Kang et al., ICCV 2023) converted to Core ML.
//
// REM  THE SAME MATH AS video-colorizer's colorize-coreml.py, which matches DDColor's own ColorizationPipeline:
// REM  the frame's LIGHTNESS (L of Lab) is kept at full size; the model sees only a 512 × 512 gray copy and
// REM  predicts the two COLOR channels (a, b), which are enlarged nearest-neighbour and joined to the original L.
// REM  So the picture's detail and brightness are always the original's — only the color comes from the model.
// REM  Lab here is OpenCV's float Lab (sRGB gamma, D65), so the numbers the model was trained on line up.
// REM  CPU + GPU, not the Neural Engine: measured on Lab B's M1 2026-10-27, the Neural Engine is faster (4.58 fps
// REM  vs 2.72) but its FP16 math washes the color out. His idea, 2026-10-27; quality first (maximum quality bar).
//

import Accelerate
import CoreML
import CoreVideo
import Foundation

/// One frame's color as the model gave it: Lab a and b, 512 × 512 each.
struct ColorMap {
    var a: [Float]
    var b: [Float]

    /// The mean of several maps — the color steadied across neighbouring frames.
    static func average(_ maps: [ColorMap]) -> ColorMap {
        guard var sumA = maps.first?.a, var sumB = maps.first?.b else { return ColorMap(a: [], b: []) }
        for map in maps.dropFirst() {
            vDSP.add(sumA, map.a, result: &sumA)
            vDSP.add(sumB, map.b, result: &sumB)
        }
        let scale = 1 / Float(maps.count)
        return ColorMap(a: vDSP.multiply(scale, sumA), b: vDSP.multiply(scale, sumB))
    }
}

/// The user's three sliders for one movie. Each runs −1…1 and rests at 0, which is the picture exactly as the model and
/// the original give it.
// REM  HIS ASK, 2026-10-28: "sliders maybe and a sample clip of the movie they chose to use sliders against? maybe across
// REM  two to five frames" — after "the sapia is being traded for dull and dingy colors". All three act AFTER the model,
// REM  so moving a slider never runs the model again: the sample frames repaint at once.
// REM  · Color strength scales the model's a/b — −1 is gray, +1 is twice the color.
// REM  · Contrast and Brightness act on the lightness, in sRGB's even-looking steps (not linear light), around middle gray.
struct ColorAdjustments: Codable, Equatable {
    var strength = 0.0
    var contrast = 0.0
    var brightness = 0.0
    /// The Golden Cinema Age look (his preset, 2026-10-29: "where the color doesnt look dull or washed out" — "it seems
    /// like its HDR almost"). Nil is off; optional so movies saved before it still load.
    var golden: Bool?

    static let normal = ColorAdjustments()
    /// The preset's starting point — the sliders still move from here.
    static let goldenCinemaAge = ColorAdjustments(strength: 0.3, contrast: 0.25, brightness: 0.05, golden: true)
    var isGolden: Bool { golden == true }
    var isNormal: Bool { self == .normal }

    /// What the model's a and b are multiplied by.
    var colorScale: Float { Float(1 + strength) }

    /// Linear lightness in 4096 steps → the adjusted linear lightness; nil when Contrast and Brightness are both at rest.
    var lightnessCurve: [Float]? {
        guard contrast != 0 || brightness != 0 || isGolden else { return nil }
        let k = Float(1 + 0.5 * contrast), offset = Float(0.2 * brightness)
        let golden = isGolden
        return (0...4095).map { i in
            var e = Lab.encode(Float(i) / 4095)
            // Golden Cinema Age: an S-curve — deeper shadows, brighter highlights — the rich look of three-strip prints.
            if golden { e -= 0.07 * sinf(2 * .pi * e) }
            return Lab.decode(max(0, min(1, (e - 0.5) * k + 0.5 + offset)))
        }
    }
}

enum ColorizerError: LocalizedError {
    case modelMissing, badFrame, badOutput

    var errorDescription: String? {
        switch self {
        case .modelMissing: "The colorizing model is missing from the app."
        case .badFrame: "A frame of this video couldn't be read."
        case .badOutput: "The colorizing model gave an answer the app couldn't use."
        }
    }
}

final class Colorizer {
    static let side = 512
    private let model: MLModel
    private let input: MLMultiArray

    init() throws {
        guard let url = Bundle.main.url(forResource: "DDColor", withExtension: "mlmodelc") else { throw ColorizerError.modelMissing }
        let config = MLModelConfiguration()
        config.computeUnits = .cpuAndGPU
        model = try MLModel(contentsOf: url, configuration: config)
        input = try MLMultiArray(shape: [1, 3, NSNumber(value: Self.side), NSNumber(value: Self.side)], dataType: .float16)
    }

    // MARK: The model's input — a 512 × 512 gray picture of the frame

    /// Predicts the color of one BGRA frame.
    func colorMap(for frame: CVPixelBuffer) throws -> ColorMap {
        let n = Self.side
        var small = [UInt8](repeating: 0, count: n * n * 4)
        try scale(frame, into: &small)

        // L of the small frame with a = b = 0, turned back into RGB, is a gray whose value is the sRGB encoding of the
        // frame's luminance Y — so that is what goes in, the same in all three channels.
        let planeStride = input.strides[1].intValue, rowStride = input.strides[2].intValue
        let out = input.dataPointer.bindMemory(to: Float16.self, capacity: input.count)
        for y in 0..<n {
            for x in 0..<n {
                let p = (y * n + x) * 4
                let lum = Lab.luminance(b: small[p], g: small[p + 1], r: small[p + 2])
                let gray = Float16(Lab.encode(lum))
                let o = y * rowStride + x
                out[o] = gray
                out[planeStride + o] = gray
                out[2 * planeStride + o] = gray
            }
        }

        let result = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["gray_rgb": MLFeatureValue(multiArray: input)]))
        guard let ab = result.featureValue(for: "ab")?.multiArrayValue, ab.count == 2 * n * n else { throw ColorizerError.badOutput }
        return read(ab)
    }

    /// Bilinear shrink to 512 × 512 (OpenCV's resize default), BGRA kept as is.
    private func scale(_ frame: CVPixelBuffer, into small: inout [UInt8]) throws {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame) else { throw ColorizerError.badFrame }
        var source = vImage_Buffer(data: base, height: vImagePixelCount(CVPixelBufferGetHeight(frame)),
                                   width: vImagePixelCount(CVPixelBufferGetWidth(frame)), rowBytes: CVPixelBufferGetBytesPerRow(frame))
        let error = small.withUnsafeMutableBytes { bytes -> vImage_Error in
            var dest = vImage_Buffer(data: bytes.baseAddress, height: vImagePixelCount(Self.side), width: vImagePixelCount(Self.side), rowBytes: Self.side * 4)
            return vImageScale_ARGB8888(&source, &dest, nil, vImage_Flags(kvImageNoFlags))
        }
        guard error == kvImageNoError else { throw ColorizerError.badFrame }
    }

    private func read(_ ab: MLMultiArray) -> ColorMap {
        let n = Self.side
        let planeStride = ab.strides[1].intValue, rowStride = ab.strides[2].intValue
        var a = [Float](repeating: 0, count: n * n), b = a
        func copy<T: BinaryFloatingPoint>(_ type: T.Type) {
            let p = ab.dataPointer.bindMemory(to: T.self, capacity: ab.count)
            for y in 0..<n {
                for x in 0..<n {
                    a[y * n + x] = Float(p[y * rowStride + x])
                    b[y * n + x] = Float(p[planeStride + y * rowStride + x])
                }
            }
        }
        if ab.dataType == .float16 { copy(Float16.self) } else if ab.dataType == .float32 { copy(Float.self) } else { copy(Double.self) }
        return ColorMap(a: a, b: b)
    }

    // MARK: The finished frame — original lightness, the model's color

    /// Writes the colorized picture of `frame` into `output`, both BGRA. `cropTop` and the output's height choose the rows
    /// used when the picture is reframed; otherwise the two are the same size. `adjust` is the user's sliders.
    static func paint(_ frame: CVPixelBuffer, with map: ColorMap, cropTop: Int, into output: CVPixelBuffer,
                      adjust: ColorAdjustments = .normal) {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(frame, .readOnly)
        }
        guard let src = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self),
              let dst = CVPixelBufferGetBaseAddress(output)?.assumingMemoryBound(to: UInt8.self) else { return }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        let outW = min(w, CVPixelBufferGetWidth(output)), outH = CVPixelBufferGetHeight(output)
        let srcRow = CVPixelBufferGetBytesPerRow(frame), dstRow = CVPixelBufferGetBytesPerRow(output)
        let n = side
        // Which column of the 512-wide color map each picture column takes (nearest neighbour).
        let mapX = (0..<w).map { min(n - 1, $0 * n / w) }
        let scale = adjust.colorScale
        let golden = adjust.isGolden
        let curve = adjust.lightnessCurve ?? []
        let curved = !curve.isEmpty

        map.a.withUnsafeBufferPointer { a in
            map.b.withUnsafeBufferPointer { b in
                DispatchQueue.concurrentPerform(iterations: outH) { row in
                    let y = row + cropTop
                    guard y < h else { return }
                    let my = min(n - 1, y * n / h) * n
                    let s = src + y * srcRow, d = dst + row * dstRow
                    for x in 0..<outW {
                        let p = x * 4
                        var lum = Lab.luminance(b: s[p], g: s[p + 1], r: s[p + 2])
                        if curved { lum = curve[min(4095, Int(lum * 4095 + 0.5))] }
                        let m = my + mapX[x]
                        var ca = a[m] * scale, cb = b[m] * scale
                        if golden {
                            // Rich, never washed out: faint color is lifted most, strong color a little, and a touch of warmth.
                            let chroma = (ca * ca + cb * cb).squareRoot()
                            let lift = 1.3 + 0.5 * max(0, 1 - chroma / 35)
                            ca *= lift
                            cb = cb * lift + 3
                        }
                        let (r, g, bl) = Lab.rgb(luminance: lum, a: ca, b: cb)
                        d[p] = bl; d[p + 1] = g; d[p + 2] = r; d[p + 3] = 255
                    }
                }
            }
        }
    }
}

/// OpenCV's float Lab conversion (sRGB, D65), only the parts the colorizer needs.
enum Lab {
    private static let toLinear: [Float] = (0..<256).map { i in
        let c = Float(i) / 255
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }
    /// Linear light → 8-bit sRGB, in 4096 steps — finer than the 256 an 8-bit picture can show.
    private static let encodeTable: [UInt8] = (0...4095).map { i in
        let c = Float(i) / 4095
        let s = c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
        return UInt8(max(0, min(255, (s * 255).rounded())))
    }

    /// Relative luminance Y (0…1) of an 8-bit sRGB pixel.
    @inline(__always)
    static func luminance(b: UInt8, g: UInt8, r: UInt8) -> Float {
        0.212671 * toLinear[Int(r)] + 0.715160 * toLinear[Int(g)] + 0.072169 * toLinear[Int(b)]
    }

    /// sRGB encoding (0…1) of a linear value.
    static func encode(_ linear: Float) -> Float {
        let c = max(0, min(1, linear))
        return c <= 0.0031308 ? c * 12.92 : 1.055 * powf(c, 1 / 2.4) - 0.055
    }

    /// sRGB encoding (0…1) → linear.
    static func decode(_ encoded: Float) -> Float {
        let c = max(0, min(1, encoded))
        return c <= 0.04045 ? c / 12.92 : powf((c + 0.055) / 1.055, 2.4)
    }

    @inline(__always)
    private static func byte(_ linear: Float) -> UInt8 {
        encodeTable[Int(max(0, min(1, linear)) * 4095 + 0.5)]
    }

    @inline(__always)
    private static func f(_ t: Float) -> Float { t > 0.008856 ? cbrtf(t) : 7.787 * t + 16 / 116 }

    @inline(__always)
    private static func fInverse(_ t: Float) -> Float { t > 0.206893 ? t * t * t : (t - 16 / 116) / 7.787 }

    /// Lab (with L given as its luminance Y) → 8-bit sRGB.
    @inline(__always)
    static func rgb(luminance y: Float, a: Float, b: Float) -> (UInt8, UInt8, UInt8) {
        let fy = f(y)
        let x = 0.950456 * fInverse(fy + a / 500)
        let z = 1.088754 * fInverse(fy - b / 200)
        let r = 3.240479 * x - 1.53715 * y - 0.498535 * z
        let g = -0.969256 * x + 1.875991 * y + 0.041556 * z
        let bl = 0.055648 * x - 0.204043 * y + 1.057311 * z
        return (byte(r), byte(g), byte(bl))
    }
}
