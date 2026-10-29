//
//  Anamorphic.swift
//  BWMovieColorizer
//
//  Reshapes the picture to the chosen output shape — 4:3 or 16:9 — without cropping it, the way his old widescreen
//  television's stretch mode did: the middle stays close to true, the sides take most of the stretch (or squeeze).
//
// REM  HIS DESIGN, 2026-10-29, replacing Reframe's face-following crop: "maybe have a title anamorphic, and next line
// REM  4:3 ( 0) 16:9 toggle between either the toggled 16:9 or 4:3 would be the output". The switch sets the OUTPUT
// REM  shape; a movie already that shape is left alone; any other is reshaped to fill it.
// REM  · His old Panasonic/Sony set "took the letter box bars off the television broadcast real time and fit everything
// REM    on the screen it stretched sometimes but you would forget it was being stretched" — a NON-LINEAR stretch.
// REM    The source column for each output column is s = a·u + (1 − a)·u³ (u and s both −1…1 across the picture):
// REM    gentle in the middle, strongest at the edges. Middle magnification ≈ 1.1 when stretching, ≈ 0.92 squeezing.
// REM  · "if it is set to 16:9 and the input has [2.]39:1 i want the bars above and below removed": black bars on any
// REM    side are found first (a dozen frames across the whole movie, so one dark scene isn't taken for a bar) and
// REM    trimmed; what is left is reshaped.
// REM  · The new picture has square pixels; a source with non-square pixels (704 × 576 PAL) is measured as shown.
//

import AVFoundation
import CoreVideo

struct Anamorphic {
    let outWidth: Int
    let outHeight: Int
    /// The rows of the source the output takes (the bars above and below trimmed off).
    private let top: Int
    /// For each output column: the source column to its left, and how far toward the next one (0…1).
    private let left: [Int]
    private let frac: [Float]

    /// Nil when the movie is already `target` shape (width over height, as shown) with no bars.
    static func plan(for asset: AVURLAsset, width: Int, height: Int, pixelAspect: Double, target: Double) async -> Anamorphic? {
        let active = await activeArea(asset, width: width, height: height)
        let shown = Double(active.width) * pixelAspect / Double(active.height)
        let barred = Int(active.width) < width || Int(active.height) < height
        guard barred || abs(shown / target - 1) > 0.03 else { return nil }
        return Anamorphic(active: active, pixelAspect: pixelAspect, target: target)
    }

    private init(active whole: CGRect, pixelAspect: Double, target: Double) {
        var active = whole
        // REM  HIS CHOICE, 2026-10-29 ("half zoom and half squeeze"): a picture WIDER than the output (2.39 inside a 16:9
        // REM  letterbox, set to 16:9) is not only squeezed — people would look thinner and taller. Half of the change is
        // REM  a zoom (the far sides trimmed), half a squeeze: keep √r of the width, then squeeze by √r. A NARROWER picture
        // REM  (4:3 set to 16:9) is the mirror: keep 1/√r of the height, then stretch by √r.
        let ratio = target / (Double(active.width) * pixelAspect / Double(active.height))
        if ratio < 1 {
            let keep = ratio.squareRoot()
            let kept = (Double(active.width) * keep).rounded()
            active = CGRect(x: (active.minX + (active.width - kept) / 2).rounded(), y: active.minY, width: kept, height: active.height)
        } else if ratio > 1 {
            // REM  "thats how i was thinking 4:3 should also be transformed to 16:9" — the same half and half the other
            // REM  way: a little off the top and bottom (the zoom), the rest a gentle stretch.
            let kept = (Double(active.height) / ratio.squareRoot()).rounded()
            active = CGRect(x: active.minX, y: (active.minY + (active.height - kept) / 2).rounded(), width: active.width, height: kept)
        }
        let aw = Int(active.width), ah = Int(active.height) & ~1
        top = Int(active.minY)
        outHeight = ah
        outWidth = Int((Double(ah) * target).rounded()) & ~1
        // How much wider (or narrower) the output is than the picture as shown.
        let s = target / (Double(aw) * pixelAspect / Double(ah))
        let middle = s > 1 ? min(s, 1.1) : max(s, 0.92)
        // Slope at the middle; kept under 1.5 so the mapping never folds back on itself.
        let a = min(1.45, s / middle)
        var left = [Int](repeating: 0, count: outWidth), frac = [Float](repeating: 0, count: outWidth)
        for x in 0..<outWidth {
            let u = (Double(x) + 0.5) / Double(outWidth) * 2 - 1
            let src = a * u + (1 - a) * u * u * u
            let px = Double(active.minX) + (src + 1) / 2 * Double(aw) - 0.5
            let clamped = max(Double(active.minX), min(Double(active.minX) + Double(aw) - 1.001, px))
            left[x] = Int(clamped.rounded(.down))
            frac[x] = Float(clamped - Double(left[x]))
        }
        self.left = left
        self.frac = frac
    }

    /// Where a point on the original frame (pixels, top-left) lands on the reshaped picture — for drawing a card's words
    /// after the reshape.
    func place(_ p: CGPoint) -> CGPoint {
        // The output columns run left to right through the source in order: find the one nearest this source column.
        var lo = 0, hi = outWidth - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if Double(left[mid]) + Double(frac[mid]) < p.x { lo = mid + 1 } else { hi = mid }
        }
        return CGPoint(x: Double(lo), y: p.y - Double(top))
    }

    /// The reshaped picture of `frame` (BGRA, full source size) into `output` (BGRA, outWidth × outHeight).
    func apply(_ frame: CVPixelBuffer, into output: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        CVPixelBufferLockBaseAddress(output, [])
        defer {
            CVPixelBufferUnlockBaseAddress(output, [])
            CVPixelBufferUnlockBaseAddress(frame, .readOnly)
        }
        guard let src = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self),
              let dst = CVPixelBufferGetBaseAddress(output)?.assumingMemoryBound(to: UInt8.self) else { return }
        let srcRow = CVPixelBufferGetBytesPerRow(frame), dstRow = CVPixelBufferGetBytesPerRow(output)
        let h = min(outHeight, CVPixelBufferGetHeight(output), CVPixelBufferGetHeight(frame) - top)
        let w = min(outWidth, CVPixelBufferGetWidth(output))
        DispatchQueue.concurrentPerform(iterations: h) { row in
            let s = src + (row + top) * srcRow, d = dst + row * dstRow
            for x in 0..<w {
                let p0 = left[x] * 4, f = frac[x]
                for c in 0..<3 {
                    let v = Float(s[p0 + c]) * (1 - f) + Float(s[p0 + 4 + c]) * f
                    d[x * 4 + c] = UInt8(max(0, min(255, v.rounded())))
                }
                d[x * 4 + 3] = 255
            }
        }
    }

    // MARK: Finding the bars

    /// The part of the frame that isn't black bars, top-left origin. Rows and columns are bars only if they are dark in
    /// every one of a dozen frames from across the movie.
    private static func activeArea(_ asset: AVURLAsset, width: Int, height: Int) async -> CGRect {
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 1 else { return whole }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = false
        generator.requestedTimeToleranceBefore = CMTime(seconds: 1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)
        var rowLit = [Bool](repeating: false, count: height), colLit = [Bool](repeating: false, count: width)
        var looked = 0
        for n in 0..<12 {
            let t = duration * (0.05 + 0.9 * Double(n) / 11)
            // Drawn at the stored size whatever size the generator hands over (it may already be stretched for the
            // pixel aspect), so rows and columns line up with the frames the job reads.
            guard let image = try? await generator.image(at: CMTime(seconds: t, preferredTimescale: 600)).image,
                  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
            else { continue }
            context.draw(image, in: whole)
            guard let data = context.data?.assumingMemoryBound(to: UInt8.self) else { continue }
            looked += 1
            // A pixel brighter than about 9% gray means picture, not bar. CGContext rows run top to bottom here.
            for y in 0..<height {
                for x in 0..<width where data[y * width + x] > 24 {
                    rowLit[y] = true
                    colLit[x] = true
                }
            }
        }
        guard looked >= 4 else { return whole }
        let top = rowLit.firstIndex(of: true) ?? 0, bottom = (rowLit.lastIndex(of: true) ?? height - 1) + 1
        let leftEdge = colLit.firstIndex(of: true) ?? 0, rightEdge = (colLit.lastIndex(of: true) ?? width - 1) + 1
        // A sliver under 2% is the film's own edge, not a bar.
        let t = top < height / 50 ? 0 : top, b = height - bottom < height / 50 ? height : bottom
        let l = leftEdge < width / 50 ? 0 : leftEdge, r = width - rightEdge < width / 50 ? width : rightEdge
        guard b - t > height / 3, r - l > width / 3 else { return whole }
        return CGRect(x: l, y: t, width: r - l, height: b - t)
    }
}
