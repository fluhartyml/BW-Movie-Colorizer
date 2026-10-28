//
//  Reframer.swift
//  BWMovieColorizer
//
//  Reframe 4:3 → 16:9: keep the full width, crop to 16:9, and slide the crop up and down to follow what matters.
//
// REM  HIS FEATURE, 2026-10-28: "zoom out recenter the contents like centerstage and then crop" · "add reframe to the
// REM  colorizer as a feature". A 4:3 picture has no spare width to pan into, so the only freedom is VERTICAL: the 16:9
// REM  window is the full width and three quarters of the height, and it slides to keep faces (or, with no faces, the
// REM  part Vision finds most eye-catching) in frame. Looked at every few frames and eased, so the frame glides rather
// REM  than jumps. A picture already 16:9 or wider is left alone.
//

import CoreVideo
import Vision

final class Reframer {
    /// Rows of the source frame the 16:9 crop keeps.
    let cropHeight: Int
    private let frameHeight: Int
    private var top: Double
    private var target: Double
    private var counter = 0

    /// Nil when the picture is already 16:9 or wider. `pixelAspect` is the width of one pixel over its height.
    /// `startTop` carries the crop over from an earlier run, so a resumed movie doesn't jump back to the middle.
    init?(width: Int, height: Int, pixelAspect: Double, startTop: Int? = nil) {
        let wanted = Int((Double(width) * pixelAspect * 9 / 16).rounded()) & ~1
        guard wanted < height - 1 else { return nil }
        cropHeight = wanted
        frameHeight = height
        top = startTop.map { Double(min(max($0, 0), height - wanted)) } ?? Double(height - wanted) / 2
        target = top
    }

    /// Where the crop is now.
    var currentTop: Int { min(max(Int(top.rounded()) & ~1, 0), frameHeight - cropHeight) }

    /// The first row of the crop for this frame.
    func cropTop(for frame: CVPixelBuffer) -> Int {
        if counter % 6 == 0, let center = Self.interest(in: frame) {
            // Vision's y runs bottom-up; rows run top-down.
            let centerRow = (1 - center) * Double(frameHeight)
            target = min(max(centerRow - Double(cropHeight) / 2, 0), Double(frameHeight - cropHeight))
        }
        counter += 1
        top += (target - top) * 0.08
        return min(max(Int(top.rounded()) & ~1, 0), frameHeight - cropHeight)
    }

    /// The height (0 at the bottom, 1 at the top) of the faces in the frame, or else its most eye-catching part.
    private static func interest(in frame: CVPixelBuffer) -> Double? {
        let faces = VNDetectFaceRectanglesRequest()
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        let handler = VNImageRequestHandler(cvPixelBuffer: frame, options: [:])
        try? handler.perform([faces, saliency])
        if let found = faces.results, !found.isEmpty {
            let union = found.dropFirst().reduce(found[0].boundingBox) { $0.union($1.boundingBox) }
            return union.midY
        }
        if let box = saliency.results?.first?.salientObjects?.first?.boundingBox { return box.midY }
        return nil
    }
}
