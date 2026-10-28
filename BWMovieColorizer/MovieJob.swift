//
//  MovieJob.swift
//  BWMovieColorizer
//
//  Colorizes one movie into a new file: every frame through the model, the color steadied across frames, the
//  original's sound and subtitles carried over untouched.
//
// REM  HIS RULES FOR THE OUTPUT, 2026-10-28:
// REM  · "yes keep the audio and subtitles" · "if it colorized with no sound that would be a broken app." Every other
// REM    track is copied as is (passthrough). If the container won't take a sound track as it is, the sound is
// REM    re-encoded to AAC rather than dropped. Only a subtitle track the container can't hold is left out, and the job
// REM    says so — never silently.
// REM  · The new file is written on the device first and moved next to the original only when finished
// REM    (QueueStore) — "im wondering if it should process it on device and then move it to the original folder".
// REM  STEADY COLOR: DDColor colors each frame on its own, so the color flickers. As in video-colorizer's smooth.sh,
// REM  only the COLOR is averaged over 7 frames — here centred (3 before, 3 after) so it doesn't lag a cut.
// REM  Brightness is never averaged, so nothing blurs.
//

import AVFoundation
import CoreImage
import CoreVideo

/// What a job reports while it runs.
struct JobProgress {
    var fraction: Double
    var framesDone = 0
    var totalFrames = 0
    /// The newest finished frame and the same frame as it came in, for Preview — only made while Preview is on.
    var colorized: CGImage?
    var original: CGImage?
}

enum JobError: LocalizedError {
    case noVideo, unreadable(String), writeFailed(String), stopped

    var errorDescription: String? {
        switch self {
        case .noVideo: "This file has no video in it."
        case .unreadable(let why): "This video can't be read: \(why)"
        case .writeFailed(let why): "The color copy couldn't be written: \(why)"
        case .stopped: "Stopped."
        }
    }
}

final class MovieJob {
    let source: URL
    let destination: URL
    let reframe: Bool
    /// Asked once per frame — Preview pictures are only made while it answers yes.
    var wantsPreview: () -> Bool = { false }
    var onProgress: (JobProgress) -> Void = { _ in }
    /// Notes for the person, e.g. a subtitle track that couldn't come along.
    private(set) var notes: [String] = []
    private var cancelled = false
    private let lock = NSLock()

    init(source: URL, destination: URL, reframe: Bool) {
        self.source = source
        self.destination = destination
        self.reframe = reframe
    }

    func cancel() { lock.withLock { cancelled = true } }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    static func fileType(for url: URL) -> AVFileType {
        switch url.pathExtension.lowercased() {
        case "mov": .mov
        case "m4v": .m4v
        default: .mp4
        }
    }

    /// Rough size of the finished file, to check there is room on the device before starting.
    static func estimatedBytes(for url: URL) async -> Int64 {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else { return 0 }
        let fps = Double((try? await track.load(.nominalFrameRate)) ?? 25)
        let video = videoBitRate(width: Int(size.width), height: Int(size.height), fps: fps)
        return Int64((video + 400_000) * seconds / 8)
    }

    private static func videoBitRate(width: Int, height: Int, fps: Double) -> Double {
        max(1_000_000, Double(width * height) * max(fps, 1) * 0.2)
    }

    // MARK: Run

    func run(colorizer: Colorizer) async throws {
        let asset = AVURLAsset(url: source)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.load(.tracks) } catch { throw JobError.unreadable(error.localizedDescription) }
        guard let videoTrack = tracks.first(where: { $0.mediaType == .video }) else { throw JobError.noVideo }

        let size = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let fps = Double(try await videoTrack.load(.nominalFrameRate))
        let duration = try await asset.load(.duration).seconds
        let totalFrames = max(1, Int((duration * (fps > 0 ? fps : 25)).rounded()))
        let format = try await videoTrack.load(.formatDescriptions).first
        let pixelAspect = Self.pixelAspect(format)
        // The stored picture's size — naturalSize is already stretched by the pixel aspect (704 × 576 shows as 768 × 576),
        // and the frames the reader hands over are the stored size.
        let stored = format.map { CMVideoFormatDescriptionGetDimensions($0) }
        let width = stored.map { Int($0.width) } ?? Int(size.width), height = stored.map { Int($0.height) } ?? Int(size.height)

        let reframer = reframe ? Reframer(width: width, height: height, pixelAspect: pixelAspect.ratio) : nil
        let outHeight = reframer?.cropHeight ?? height

        // Reader
        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: asset) } catch { throw JobError.unreadable(error.localizedDescription) }
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(videoOut)

        // Writer
        try? FileManager.default.removeItem(at: destination)
        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: destination, fileType: Self.fileType(for: destination)) } catch { throw JobError.writeFailed(error.localizedDescription) }
        var compression: [String: Any] = [AVVideoAverageBitRateKey: Self.videoBitRate(width: width, height: outHeight, fps: fps)]
        if fps > 0 { compression[AVVideoExpectedSourceFrameRateKey] = fps }
        var videoSettings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: outHeight,
            AVVideoCompressionPropertiesKey: compression,
        ]
        if pixelAspect.ratio != 1 {
            videoSettings[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: pixelAspect.h,
                                                         AVVideoPixelAspectRatioVerticalSpacingKey: pixelAspect.v]
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoIn.transform = transform
        videoIn.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: outHeight,
        ])
        writer.add(videoIn)

        // Every other track — sound, subtitles, captions — carried over.
        var copies: [(AVAssetReaderTrackOutput, AVAssetWriterInput)] = []
        for track in tracks where track.mediaType != .video {
            let hint = try? await track.load(.formatDescriptions).first
            let passIn = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
            passIn.expectsMediaDataInRealTime = false
            if writer.canAdd(passIn) {
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                guard reader.canAdd(out) else { continue }
                reader.add(out); writer.add(passIn)
                copies.append((out, passIn))
            } else if track.mediaType == .audio {
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM])
                let aacIn = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000, AVEncoderBitRateKey: 192_000,
                ])
                aacIn.expectsMediaDataInRealTime = false
                guard reader.canAdd(out), writer.canAdd(aacIn) else { notes.append("A sound track couldn't be carried over."); continue }
                reader.add(out); writer.add(aacIn)
                copies.append((out, aacIn))
                notes.append("The sound was re-encoded to AAC so this file type could hold it.")
            } else {
                notes.append("A subtitle or caption track couldn't be carried over into this file type.")
            }
        }

        guard reader.startReading() else { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        guard writer.startWriting() else { throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown") }
        writer.startSession(atSourceTime: .zero)

        // The other tracks feed themselves while the video works.
        let group = DispatchGroup()
        for (i, (out, input)) in copies.enumerated() {
            group.enter()
            let queue = DispatchQueue(label: "copy.\(i)")
            input.requestMediaDataWhenReady(on: queue) {
                while input.isReadyForMoreMediaData {
                    guard let sample = out.copyNextSampleBuffer() else {
                        input.markAsFinished(); group.leave(); return
                    }
                    if !input.append(sample) { input.markAsFinished(); group.leave(); return }
                }
            }
        }

        do {
            try writeVideo(reader: reader, videoOut: videoOut, videoIn: videoIn, adaptor: adaptor, colorizer: colorizer,
                           reframer: reframer, totalFrames: totalFrames)
        } catch {
            reader.cancelReading(); writer.cancelWriting()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }

        await withCheckedContinuation { done in group.notify(queue: .global()) { done.resume() } }
        await writer.finishWriting()
        if writer.status != .completed {
            try? FileManager.default.removeItem(at: destination)
            throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown")
        }
    }

    private struct Pending {
        let frame: CVPixelBuffer
        let time: CMTime
        let map: ColorMap
    }

    private func writeVideo(reader: AVAssetReader, videoOut: AVAssetReaderTrackOutput, videoIn: AVAssetWriterInput,
                            adaptor: AVAssetWriterInputPixelBufferAdaptor, colorizer: Colorizer, reframer: Reframer?,
                            totalFrames: Int) throws {
        let context = CIContext()
        // The frames around the one being written; window[0] is frame number `first`.
        var window: [Pending] = []
        var first = 0
        var written = 0
        var finishedReading = false

        func write(_ index: Int) throws {
            let lo = max(first, index - 3), hi = min(first + window.count - 1, index + 3)
            let item = window[index - first]
            let map = ColorMap.average(window[(lo - first)...(hi - first)].map(\.map))
            guard let pool = adaptor.pixelBufferPool else { throw JobError.writeFailed("no picture buffers") }
            var out: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
            guard let out else { throw JobError.writeFailed("no picture buffer") }
            let top = reframer?.cropTop(for: item.frame) ?? 0
            Colorizer.paint(item.frame, with: map, cropTop: top, into: out)
            while !videoIn.isReadyForMoreMediaData {
                if isCancelled { throw JobError.stopped }
                Thread.sleep(forTimeInterval: 0.01)
            }
            guard adaptor.append(out, withPresentationTime: item.time) else {
                throw JobError.writeFailed("the video encoder refused a frame")
            }
            written = index + 1
            var progress = JobProgress(fraction: min(1, Double(written) / Double(totalFrames)), framesDone: written, totalFrames: totalFrames)
            if wantsPreview() {
                progress.colorized = context.createCGImage(CIImage(cvPixelBuffer: out), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out)))
                let source = CIImage(cvPixelBuffer: item.frame)
                let h = Int(source.extent.height), cropH = CVPixelBufferGetHeight(out)
                // Core Image's y runs bottom-up: the same rows the crop kept.
                progress.original = context.createCGImage(source, from: CGRect(x: 0, y: h - top - cropH, width: Int(source.extent.width), height: cropH))
            }
            onProgress(progress)
            // Frames more than 3 behind the next one to write are no longer needed.
            while first < written - 3 { window.removeFirst(); first += 1 }
        }

        while !finishedReading {
            if isCancelled { throw JobError.stopped }
            try autoreleasepool {
                guard let sample = videoOut.copyNextSampleBuffer() else {
                    finishedReading = true
                    return
                }
                guard let frame = CMSampleBufferGetImageBuffer(sample) else { return }
                let map = try colorizer.colorMap(for: frame)
                window.append(Pending(frame: frame, time: CMSampleBufferGetPresentationTimeStamp(sample), map: map))
                // Frame `written` can go once the 3 after it are in.
                if first + window.count - 1 >= written + 3 { try write(written) }
            }
        }
        if reader.status == .failed { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        while written < first + window.count {
            if isCancelled { throw JobError.stopped }
            try autoreleasepool { try write(written) }
        }
        videoIn.markAsFinished()
    }

    private static func pixelAspect(_ format: CMFormatDescription?) -> (ratio: Double, h: Int, v: Int) {
        guard let format,
              let par = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_PixelAspectRatio) as? [String: Any],
              let h = par[kCMFormatDescriptionKey_PixelAspectRatioHorizontalSpacing as String] as? Int,
              let v = par[kCMFormatDescriptionKey_PixelAspectRatioVerticalSpacing as String] as? Int, h > 0, v > 0
        else { return (1, 1, 1) }
        return (Double(h) / Double(v), h, v)
    }
}
