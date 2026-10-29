//
//  MovieJob.swift
//  BWMovieColorizer
//
//  Colorizes one movie into a new file: every frame through the model, the color steadied across frames, the
//  original's sound and subtitles carried over untouched. Works in pieces so it can stop and pick up again.
//
// REM  HIS RULES FOR THE OUTPUT, 2026-10-28:
// REM  · "yes keep the audio and subtitles" · "if it colorized with no sound that would be a broken app." The sound
// REM    and subtitle tracks are taken from the ORIGINAL, whole and untouched, and joined to the new picture at the end.
// REM  · The new file is made on the device first and moved next to the original only when finished (QueueStore).
// REM  RESUME — his "yes build resume", 2026-10-28, after "if i press stop does it save what has been done?" (it didn't,
// REM  and his 68-minute film was a 6½-hour job). The picture is made in 1-minute PIECES, each a finished file in the
// REM  work folder. Stop closes the piece it is in at the frame it reached; a crash loses at most the piece in
// REM  progress. Start carries on from the end of the last piece. When the last piece is done, the pieces and the
// REM  original's other tracks are joined into the one finished file, copied as they are (no re-encoding).
// REM  STEADY COLOR: DDColor colors each frame on its own, so the color flickers. As in video-colorizer's smooth.sh,
// REM  only the COLOR is averaged over 7 frames — centred (3 before, 3 after). Each piece also reads a few frames past
// REM  its own edges so the steadying is the same across a join.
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
    /// While the title cards are read before colorizing: how far through the movie (0…1).
    var scanning: Double?
}

/// One finished piece of the new picture, in the work folder.
struct Piece: Codable, Equatable {
    /// File name in the work folder.
    var file: String
    /// Where in the original this piece starts, and how long it runs, in seconds.
    var start: Double
    var length: Double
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
    /// A minute of film per piece — at about 5 frames a second, an accidental close loses at most ~6 minutes of work.
    /// His words, 2026-10-28: "the user may get tired and close the app on accident we dont want his first 6 of 12
    /// hours to be lost."
    static let pieceSeconds = 60.0

    let source: URL
    let workFolder: URL
    let reframe: Bool
    /// Anamorphic: the output shape — true 16:9, false 4:3, nil for a movie started before Anamorphic (kept as it was).
    let widescreen: Bool?
    /// The user's sliders for this movie — fixed for the whole movie, like Reframe.
    let adjustments: ColorAdjustments
    /// Title cards kept uncolored, redrawn sharp, and story cards read aloud (TitleCards). His idea, 2026-10-29.
    let titleCards: Bool
    /// Cards to read aloud, found so far — carried across pieces and a resume.
    private(set) var spoken: [SpokenCard]
    /// Pieces already made by an earlier run — the job carries on after the last one.
    private(set) var pieces: [Piece]
    /// Where the reframe crop was at the end of the last piece, so a new piece doesn't jump.
    private(set) var cropTop: Int?
    var pieceLength = MovieJob.pieceSeconds
    /// Asked once per frame — Preview pictures are only made while it answers yes.
    var wantsPreview: () -> Bool = { false }
    var onProgress: (JobProgress) -> Void = { _ in }
    /// Called after each piece is finished, so it can be saved for a resume.
    var onPiece: (Piece, Int?, [SpokenCard]) -> Void = { _, _, _ in }
    private var cancelled = false
    private let lock = NSLock()

    init(source: URL, workFolder: URL, reframe: Bool, widescreen: Bool? = nil, adjustments: ColorAdjustments = .normal, titleCards: Bool = false,
         spoken: [SpokenCard] = [], pieces: [Piece] = [], cropTop: Int? = nil) {
        self.titleCards = titleCards
        self.spoken = spoken
        self.source = source
        self.workFolder = workFolder
        self.reframe = reframe
        self.widescreen = widescreen
        self.adjustments = adjustments
        self.pieces = pieces
        self.cropTop = cropTop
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

    /// Rough size of the finished file, to check there is room on the device before starting. Counted twice: the pieces
    /// and the joined file are both on the device for a moment at the end.
    static func estimatedBytes(for url: URL) async -> Int64 {
        let asset = AVURLAsset(url: url)
        guard let seconds = try? await asset.load(.duration).seconds, seconds.isFinite,
              let track = try? await asset.loadTracks(withMediaType: .video).first,
              let size = try? await track.load(.naturalSize) else { return 0 }
        let fps = Double((try? await track.load(.nominalFrameRate)) ?? 25)
        let video = videoBitRate(width: Int(size.width), height: Int(size.height), fps: fps)
        return Int64((video + 400_000) * seconds / 8) * 2
    }

    private static func videoBitRate(width: Int, height: Int, fps: Double) -> Double {
        max(1_000_000, Double(width * height) * max(fps, 1) * 0.2)
    }

    // MARK: The picture, piece by piece

    private struct Source {
        let asset: AVURLAsset
        let track: AVAssetTrack
        let duration: Double
        let fps: Double
        let width: Int, height: Int
        let transform: CGAffineTransform
        let pixelAspect: (ratio: Double, h: Int, v: Int)
    }

    /// Makes every piece not made yet. Throws `JobError.stopped` after closing the piece it was in.
    func makePieces(colorizer: Colorizer) async throws {
        let asset = AVURLAsset(url: source)
        let tracks: [AVAssetTrack]
        do { tracks = try await asset.loadTracks(withMediaType: .video) } catch { throw JobError.unreadable(error.localizedDescription) }
        guard let track = tracks.first else { throw JobError.noVideo }
        let size = try await track.load(.naturalSize)
        let format = try await track.load(.formatDescriptions).first
        // The stored picture's size — naturalSize is already stretched by the pixel aspect (704 × 576 shows as 768 × 576),
        // and the frames the reader hands over are the stored size.
        let stored = format.map { CMVideoFormatDescriptionGetDimensions($0) }
        let nominal = Double(try await track.load(.nominalFrameRate))
        let info = Source(asset: asset, track: track,
                          duration: try await asset.load(.duration).seconds,
                          fps: nominal > 0 ? nominal : 25,
                          width: stored.map { Int($0.width) } ?? Int(size.width),
                          height: stored.map { Int($0.height) } ?? Int(size.height),
                          transform: try await track.load(.preferredTransform),
                          pixelAspect: Self.pixelAspect(format))
        // Anamorphic reshapes the whole picture; the older face-following crop only runs for a movie started with it.
        var shape: Anamorphic?
        if let widescreen {
            shape = await Anamorphic.plan(for: asset, width: info.width, height: info.height, pixelAspect: info.pixelAspect.ratio,
                                          target: widescreen ? 16.0 / 9 : 4.0 / 3)
        }
        // Title cards: the whole movie is read once, before any colorizing (TitleCards.scan).
        var cards: TitleCards?
        if titleCards {
            let duration = info.duration
            cards = try TitleCards.scan(asset, track: track, fps: info.fps, duration: duration,
                                        progress: { [weak self] f in self?.onProgress(JobProgress(fraction: 0, scanning: f)) },
                                        cancelled: { [weak self] in self?.isCancelled ?? true })
            spoken = cards?.spoken ?? []
        }
        let reframer = reframe && widescreen == nil ? Reframer(width: info.width, height: info.height, pixelAspect: info.pixelAspect.ratio, startTop: cropTop) : nil

        while true {
            let start = pieces.last.map { $0.start + $0.length } ?? 0
            // The last frame starts less than a frame before the end.
            guard start < info.duration - 0.5 / info.fps else { return }
            if isCancelled { throw JobError.stopped }
            let end = min(info.duration, start + pieceLength)
            let file = "piece-\(UUID().uuidString).mov"
            let made = try writePiece(info, from: start, to: end, file: file, reframer: reframer, shape: shape, cards: cards,
                                      colorizer: colorizer)
            cropTop = reframer?.currentTop
            if let made {
                pieces.append(made)
                onPiece(made, cropTop, spoken)
            }
            if made == nil || made!.start + made!.length < end - 0.5 / info.fps {
                // Closed early — stopped part way through.
                throw JobError.stopped
            }
        }
    }

    private struct Pending {
        let frame: CVPixelBuffer
        let time: CMTime
        let map: ColorMap
    }

    /// One piece: frames from `start` up to `end`. Returns nil if stopped before any frame was written.
    private func writePiece(_ info: Source, from start: Double, to end: Double, file: String, reframer: Reframer?,
                            shape: Anamorphic?, cards: TitleCards?, colorizer: Colorizer) throws -> Piece? {
        let url = workFolder.appendingPathComponent(file)
        let outWidth = shape?.outWidth ?? info.width
        let outHeight = shape?.outHeight ?? reframer?.cropHeight ?? info.height
        let margin = 4 / info.fps   // a few frames either side, for the color steadying

        let reader: AVAssetReader
        do { reader = try AVAssetReader(asset: info.asset) } catch { throw JobError.unreadable(error.localizedDescription) }
        let readFrom = max(0, start - margin)
        reader.timeRange = CMTimeRange(start: CMTime(seconds: readFrom, preferredTimescale: 600),
                                       end: CMTime(seconds: min(info.duration, end + margin), preferredTimescale: 600))
        let videoOut = AVAssetReaderTrackOutput(track: info.track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(videoOut)

        let writer: AVAssetWriter
        do { writer = try AVAssetWriter(outputURL: url, fileType: .mov) } catch { throw JobError.writeFailed(error.localizedDescription) }
        var settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: outWidth,
            AVVideoHeightKey: outHeight,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: Self.videoBitRate(width: outWidth, height: outHeight, fps: info.fps),
                                              AVVideoExpectedSourceFrameRateKey: info.fps],
        ]
        // An anamorphic picture is made with square pixels.
        if info.pixelAspect.ratio != 1 && shape == nil {
            settings[AVVideoPixelAspectRatioKey] = [AVVideoPixelAspectRatioHorizontalSpacingKey: info.pixelAspect.h,
                                                    AVVideoPixelAspectRatioVerticalSpacingKey: info.pixelAspect.v]
        }
        let videoIn = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoIn.transform = info.transform
        videoIn.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outWidth,
            kCVPixelBufferHeightKey as String: outHeight,
        ])
        writer.add(videoIn)

        guard reader.startReading() else { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        guard writer.startWriting() else { throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown") }
        writer.startSession(atSourceTime: .zero)

        let context = CIContext()
        // With Anamorphic, each frame is painted full size here first, then reshaped into the output.
        var full: CVPixelBuffer?
        if shape != nil {
            CVPixelBufferCreate(nil, info.width, info.height, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary, &full)
            guard full != nil else { throw JobError.writeFailed("no picture buffer") }
        }
        let totalFrames = max(1, Int((info.duration * info.fps).rounded()))
        // Every frame read, in order; frames are written once the 3 after them are in.
        var window: [Pending] = []
        var first = 0          // frame number of window[0]
        var nextToWrite = 0    // index (in reading order) of the next frame to write or skip
        var firstWritten: CMTime?
        var lastWritten: CMTime?
        var stopped = false

        func inPiece(_ t: CMTime) -> Bool { t.seconds >= start - 0.25 / info.fps && t.seconds < end - 0.25 / info.fps }

        func handle(_ index: Int) throws {
            let item = window[index - first]
            if inPiece(item.time) {
                let lo = max(first, index - 3), hi = min(first + window.count - 1, index + 3)
                let map = ColorMap.average(window[(lo - first)...(hi - first)].map(\.map))
                guard let pool = adaptor.pixelBufferPool else { throw JobError.writeFailed("no picture buffers") }
                var out: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out)
                guard let out else { throw JobError.writeFailed("no picture buffer") }
                let top = reframer?.cropTop(for: item.frame) ?? 0
                let target = full ?? out
                var words: [TitleCards.CardLine] = []
                if case .card(let card, let lines) = cards?.look(at: item.time.seconds) ?? .scene {
                    words = lines
                    // A title card: its own color, never the model's — the rows the crop keeps, top row first.
                    let h = card.extent.height, outH = CGFloat(CVPixelBufferGetHeight(target))
                    let shown = card.cropped(to: CGRect(x: 0, y: h - CGFloat(top) - outH, width: card.extent.width, height: outH))
                        .transformed(by: CGAffineTransform(translationX: 0, y: -(h - CGFloat(top) - outH)))
                    context.render(shown, to: target, bounds: CGRect(x: 0, y: 0, width: card.extent.width, height: outH),
                                   colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                } else {
                    Colorizer.paint(item.frame, with: map, cropTop: top, into: target, adjust: adjustments)
                }
                if let shape, let full { shape.apply(full, into: out) }
                // A card's words go on last, onto the finished frame, so the zoom and stretch never touch them.
                if !words.isEmpty {
                    TitleCards.drawLines(words, into: out) { p in shape?.place(p) ?? CGPoint(x: p.x, y: p.y - Double(top)) }
                }
                while !videoIn.isReadyForMoreMediaData { Thread.sleep(forTimeInterval: 0.01) }
                let base = firstWritten ?? item.time
                guard adaptor.append(out, withPresentationTime: item.time - base) else {
                    throw JobError.writeFailed(writer.error?.localizedDescription ?? "the video encoder refused a frame")
                }
                if firstWritten == nil { firstWritten = item.time }
                lastWritten = item.time

                let done = Int((item.time.seconds * info.fps).rounded()) + 1
                var progress = JobProgress(fraction: min(1, item.time.seconds / max(info.duration, 0.001)),
                                           framesDone: min(done, totalFrames), totalFrames: totalFrames)
                if wantsPreview() {
                    progress.colorized = context.createCGImage(CIImage(cvPixelBuffer: out), from: CGRect(x: 0, y: 0, width: CVPixelBufferGetWidth(out), height: CVPixelBufferGetHeight(out)))
                    let original = CIImage(cvPixelBuffer: item.frame)
                    // With Anamorphic the original is shown whole, as it is.
                    let h = Int(original.extent.height), cropH = shape == nil ? CVPixelBufferGetHeight(out) : h
                    // Core Image's y runs bottom-up: the same rows the crop kept.
                    progress.original = context.createCGImage(original, from: CGRect(x: 0, y: h - top - cropH, width: Int(original.extent.width), height: cropH))
                }
                onProgress(progress)
            }
            nextToWrite = index + 1
            while first < nextToWrite - 3 { window.removeFirst(); first += 1 }
        }

        do {
            var finishedReading = false
            while !finishedReading {
                if isCancelled { stopped = true; break }
                try autoreleasepool {
                    guard let sample = videoOut.copyNextSampleBuffer() else { finishedReading = true; return }
                    guard let frame = CMSampleBufferGetImageBuffer(sample) else { return }
                    let time = CMSampleBufferGetPresentationTimeStamp(sample)
                    // Frames just outside the piece are colored too: they lend their color to the steadying at the joins.
                    let map = try colorizer.colorMap(for: frame)
                    window.append(Pending(frame: frame, time: time, map: map))
                    if first + window.count - 1 >= nextToWrite + 3 { try handle(nextToWrite) }
                }
            }
            if !stopped && reader.status == .failed { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
            // The frames still waiting have every neighbour they'll get.
            while nextToWrite < first + window.count {
                try autoreleasepool { try handle(nextToWrite) }
            }
        } catch {
            reader.cancelReading(); writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        reader.cancelReading()

        guard let firstWritten, let lastWritten else {
            writer.cancelWriting()
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        let frameLength = CMTime(seconds: 1 / info.fps, preferredTimescale: 600)
        let length = lastWritten + frameLength - firstWritten
        videoIn.markAsFinished()
        writer.endSession(atSourceTime: length)
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: url)
            throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown")
        }
        // A stopped piece ends where its frames end; a whole one ends exactly where the next begins.
        let pieceLength = stopped ? length.seconds : end - start
        return Piece(file: file, start: start, length: pieceLength)
    }

    // MARK: Joining

    /// Joins the pieces with the original's sound, subtitles and every other track into `destination`, copied as they
    /// are. Returns notes for anything that couldn't come along.
    static func assemble(source: URL, pieces: [Piece], workFolder: URL, into destination: URL) async throws -> [String] {
        let original = AVURLAsset(url: source)
        let composition = AVMutableComposition()
        guard let video = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw JobError.writeFailed("the picture track couldn't be made")
        }
        var transformSet = false
        for piece in pieces {
            let asset = AVURLAsset(url: workFolder.appendingPathComponent(piece.file))
            guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw JobError.writeFailed("a piece is missing its picture") }
            let range = try await track.load(.timeRange)
            try video.insertTimeRange(range, of: track, at: CMTime(seconds: piece.start, preferredTimescale: 600))
            if !transformSet { video.preferredTransform = try await track.load(.preferredTransform); transformSet = true }
        }
        let duration = try await original.load(.duration)
        var notes: [String] = []
        for track in try await original.load(.tracks) where track.mediaType != .video {
            guard let added = composition.addMutableTrack(withMediaType: track.mediaType, preferredTrackID: kCMPersistentTrackID_Invalid) else {
                notes.append("A \(track.mediaType == .audio ? "sound" : "subtitle") track couldn't be carried over."); continue
            }
            do {
                try added.insertTimeRange(CMTimeRange(start: .zero, duration: duration), of: track, at: .zero)
                added.languageCode = try? await track.load(.languageCode)
                added.extendedLanguageTag = try? await track.load(.extendedLanguageTag)
            } catch {
                composition.removeTrack(added)
                notes.append("A \(track.mediaType == .audio ? "sound" : "subtitle") track couldn't be carried over.")
            }
        }

        try? FileManager.default.removeItem(at: destination)
        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw JobError.writeFailed("the pieces couldn't be joined")
        }
        do {
            try await export.export(to: destination, as: fileType(for: destination))
        } catch {
            throw JobError.writeFailed(error.localizedDescription)
        }
        return notes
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
