//
//  ColorSamples.swift
//  BWMovieColorizer
//
//  A few frames from a movie, colored once by the model, then repainted as the color sliders move.
//
// REM  HIS ASK, 2026-10-28: "a sample clip of the movie they chose to use sliders against? maybe across two to five
// REM  frames". Three frames, at a quarter, a half and three quarters of the way in. A title card or a fade is passed
// REM  over for a frame a few seconds later, so the sliders are judged on real scenes.
// REM  TITLE CARDS ARE FOUND BY THEIR WORDS (Vision text recognition), not by darkness: measured on The Lost World
// REM  2026-10-28, its cards and its dark scenes had the same share of dark pixels and of midtones, and the first
// REM  version (darkness only) picked two cards out of three samples.
// REM  The model runs once per frame; the sliders only repaint (ColorAdjustments acts after the model).
//

import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Vision

/// One sample: the frame as it is in the movie, and the model's color for it.
struct ColorSample {
    let frame: CVPixelBuffer
    let map: ColorMap
}

enum ColorSamples {
    static let count = 3
    /// How far to look past a mostly-black frame, and how many times.
    private static let step = 7.0, tries = 8

    /// Finds the sample frames and colors each once.
    static func load(_ url: URL, colorizer: Colorizer) async throws -> [ColorSample] {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw JobError.noVideo }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = CMTime(seconds: 1, preferredTimescale: 600)

        var samples: [ColorSample] = []
        for n in 1...count {
            try Task.checkCancellation()
            var time = duration * Double(n) / Double(count + 1)
            var chosen: CVPixelBuffer?
            for attempt in 0..<tries where time < duration {
                guard let image = try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image,
                      let frame = pixelBuffer(image) else { time += step; continue }
                chosen = frame
                // The last try is kept whatever it shows — a movie that is dark throughout still gets its samples.
                if !(hasWords(frame) || mostlyBlack(frame)) || attempt == tries - 1 { break }
                time += step
            }
            guard let chosen else { continue }
            samples.append(ColorSample(frame: chosen, map: try colorizer.colorMap(for: chosen)))
        }
        guard !samples.isEmpty else { throw JobError.unreadable("no frames could be taken from it") }
        return samples
    }

    /// The samples painted with `adjust`.
    static func render(_ samples: [ColorSample], _ adjust: ColorAdjustments) -> [CGImage] {
        let context = CIContext()
        return samples.compactMap { sample in
            let w = CVPixelBufferGetWidth(sample.frame), h = CVPixelBufferGetHeight(sample.frame)
            guard let out = makeBuffer(width: w, height: h) else { return nil }
            Colorizer.paint(sample.frame, with: sample.map, cropTop: 0, into: out, adjust: adjust)
            return context.createCGImage(CIImage(cvPixelBuffer: out), from: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    // MARK: Frames

    private static func makeBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
                            &buffer)
        return buffer
    }

    /// A CGImage as the BGRA buffer the colorizer reads.
    private static func pixelBuffer(_ image: CGImage) -> CVPixelBuffer? {
        guard let buffer = makeBuffer(width: image.width, height: image.height) else { return nil }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: image.width, height: image.height,
                                      bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return buffer
    }

    /// True when the frame carries a line of words or more — a title card, a caption, the credits.
    private static func hasWords(_ frame: CVPixelBuffer) -> Bool {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.usesLanguageCorrection = false
        guard (try? VNImageRequestHandler(cvPixelBuffer: frame).perform([request])) != nil else { return false }
        let letters = (request.results ?? []).compactMap { $0.topCandidates(1).first }
            .filter { $0.confidence >= 0.3 }
            .reduce(0) { $0 + $1.string.filter(\.isLetter).count }
        return letters >= 12
    }

    /// True when nearly all of the frame is near black — a fade between scenes.
    private static func mostlyBlack(_ frame: CVPixelBuffer) -> Bool {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return false }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        var dark = 0, seen = 0
        for y in stride(from: 0, to: h, by: 4) {
            for x in stride(from: 0, to: w, by: 4) {
                let p = base + y * row + x * 4
                // Near black: below about 12% of full brightness as it looks on screen.
                if Lab.encode(Lab.luminance(b: p[0], g: p[1], r: p[2])) < 0.12 { dark += 1 }
                seen += 1
            }
        }
        return seen > 0 && Double(dark) / Double(seen) > 0.9
    }
}
