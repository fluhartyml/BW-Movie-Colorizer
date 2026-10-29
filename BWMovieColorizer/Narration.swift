//
//  Narration.swift
//  BWMovieColorizer
//
//  Reads the story and dialogue cards aloud in a British voice and mixes it into the finished file's sound.
//
// REM  HIS IDEA, 2026-10-29: "dubbed tts over the title cards because this is a silent film before they recorded voices".
// REM  · A British MALE voice — his standing rule: never pick a female voice. The best quality installed is used
// REM    (premium, then enhanced, then the default, e.g. Daniel). No British male voice on the device → no narration,
// REM    and the row says so; the picture is still made.
// REM  · The film's own sound is turned down to a quarter while a card is read, faded over a quarter second each way,
// REM    so the music stays underneath.
// REM  · Only the SOUND is re-encoded; the picture and every other track are copied as they are.
//

import AVFoundation

enum Narration {
    /// How loud the film's own sound stays under the voice.
    private static let duck: Float = 0.25
    private static let fade = 0.25
    /// The voice starts a moment after the card appears, as a person would start reading.
    private static let lead = 0.3

    static func voice() -> AVSpeechSynthesisVoice? {
        let british = AVSpeechSynthesisVoice.speechVoices().filter { $0.language == "en-GB" && $0.gender == .male }
        return british.max { $0.quality.rawValue < $1.quality.rawValue }
    }

    /// Mixes the spoken cards into `file`'s first sound track, in place. Returns a note if it couldn't.
    static func mix(_ cards: [SpokenCard], into file: URL, workFolder: URL) async -> String? {
        guard !cards.isEmpty else { return nil }
        guard let voice = voice() else { return "The title cards weren't read aloud: this device has no British male voice." }
        let asset = AVURLAsset(url: file)
        guard let tracks = try? await asset.load(.tracks),
              let audio = tracks.first(where: { $0.mediaType == .audio }),
              let format = try? await audio.load(.formatDescriptions).first,
              let stream = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee
        else { return "The title cards weren't read aloud: the movie has no sound track to add them to." }
        let rate = stream.mSampleRate > 0 ? stream.mSampleRate : 44_100
        let channels = Int(max(1, min(2, stream.mChannelsPerFrame)))

        // The voice for every card, as plain samples at the film's sample rate.
        var clips: [(start: Int, samples: [Float])] = []
        for card in cards {
            if let samples = await speak(card.text, voice: voice, rate: rate), !samples.isEmpty {
                clips.append((Int((card.start + lead) * rate), samples))
            }
        }
        guard !clips.isEmpty else { return "The title cards couldn't be read aloud." }

        let out = workFolder.appendingPathComponent("narrated-\(UUID().uuidString).\(file.pathExtension)")
        do {
            try await rewrite(asset, tracks: tracks, audio: audio, rate: rate, channels: channels, clips: clips, to: out)
            _ = try FileManager.default.replaceItemAt(file, withItemAt: out)
            return nil
        } catch {
            try? FileManager.default.removeItem(at: out)
            return "The title cards couldn't be read aloud (\(error.localizedDescription)). The color copy has the film's own sound."
        }
    }

    // MARK: The voice

    /// Holds the synthesizer alive while it writes.
    private final class Speaker: @unchecked Sendable {
        /// Made on the main thread, where it is used — one made on a background thread never answered (build-17 test).
        var synthesizer: AVSpeechSynthesizer?
        var samples: [Float] = []
        var converter: AVAudioConverter?
    }

    private static func speak(_ text: String, voice: AVSpeechSynthesisVoice, rate: Double) async -> [Float]? {
        guard let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false) else { return nil }
        let speaker = Speaker()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = voice
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        return await withCheckedContinuation { continuation in
            // The speech engine hands its sound over on the main thread; it is started there, and given up on after a
            // minute so a stuck engine can't hold the finished movie forever (build-13 test: it never answered).
            let once = NSLock()
            var finished = false
            func end(_ result: [Float]?) {
                once.lock(); defer { once.unlock() }
                guard !finished else { return }
                finished = true
                continuation.resume(returning: result)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) { end(speaker.samples.isEmpty ? nil : speaker.samples) }
            DispatchQueue.main.async {
              let synthesizer = AVSpeechSynthesizer()
              speaker.synthesizer = synthesizer
              synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer, pcm.frameLength > 0 else {
                    end(speaker.samples)
                    return
                }
                if speaker.converter == nil { speaker.converter = AVAudioConverter(from: pcm.format, to: target) }
                guard let converter = speaker.converter else { return }
                let capacity = AVAudioFrameCount(Double(pcm.frameLength) * rate / pcm.format.sampleRate) + 64
                guard let converted = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
                var given = false
                converter.convert(to: converted, error: nil) { _, status in
                    if given { status.pointee = .noDataNow; return nil }
                    given = true
                    status.pointee = .haveData
                    return pcm
                }
                if let data = converted.floatChannelData?[0] {
                    speaker.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: Int(converted.frameLength)))
                }
              }
            }
        }
    }

    // MARK: Writing the new file

    private final class Feed: @unchecked Sendable {
        let output: AVAssetReaderOutput
        let input: AVAssetWriterInput
        let mixes: Bool
        init(_ output: AVAssetReaderOutput, _ input: AVAssetWriterInput, mixes: Bool) {
            self.output = output; self.input = input; self.mixes = mixes
        }
    }

    private static func rewrite(_ asset: AVURLAsset, tracks: [AVAssetTrack], audio: AVAssetTrack, rate: Double, channels: Int,
                                clips: [(start: Int, samples: [Float])], to out: URL) async throws {
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: out, fileType: MovieJob.fileType(for: out))
        var feeds: [Feed] = []
        for track in tracks {
            let hint = try await track.load(.formatDescriptions).first
            if track == audio {
                let pcm: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32,
                                          AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false,
                                          AVLinearPCMIsBigEndianKey: false, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels]
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: pcm)
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                    AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: rate, AVNumberOfChannelsKey: channels,
                    AVEncoderBitRateKey: channels == 1 ? 128_000 : 192_000,
                ])
                input.languageCode = try? await track.load(.languageCode)
                guard reader.canAdd(output), writer.canAdd(input) else { throw JobError.writeFailed("the sound track couldn't be rewritten") }
                reader.add(output); writer.add(input)
                feeds.append(Feed(output, input, mixes: true))
            } else {
                let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
                let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: hint)
                if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
                input.languageCode = try? await track.load(.languageCode)
                // A track this file type can't carry is left out rather than losing the whole copy.
                guard reader.canAdd(output), writer.canAdd(input) else { continue }
                reader.add(output); writer.add(input)
                feeds.append(Feed(output, input, mixes: false))
            }
        }
        guard reader.startReading() else { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        guard writer.startWriting() else { throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown") }
        writer.startSession(atSourceTime: .zero)

        let fadeSamples = Int(fade * rate)
        let spans = clips.map { ($0.start, $0.start + $0.samples.count) }
        func gain(_ n: Int) -> Float {
            var g: Float = 1
            for (a, b) in spans {
                if n >= a && n < b { return duck }
                if n >= a - fadeSamples && n < a { g = min(g, 1 - (1 - duck) * Float(n - (a - fadeSamples)) / Float(fadeSamples)) }
                if n >= b && n < b + fadeSamples { g = min(g, duck + (1 - duck) * Float(n - b) / Float(fadeSamples)) }
            }
            return g
        }
        func voiceSample(_ n: Int) -> Float {
            var v: Float = 0
            for clip in clips where n >= clip.start && n < clip.start + clip.samples.count { v += clip.samples[n - clip.start] }
            return v * 0.9
        }

        await withTaskGroup(of: Void.self) { group in
            for feed in feeds {
                group.addTask {
                    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                        let queue = DispatchQueue(label: "narration.feed")
                        feed.input.requestMediaDataWhenReady(on: queue) {
                            while feed.input.isReadyForMoreMediaData {
                                guard var sample = feed.output.copyNextSampleBuffer() else {
                                    feed.input.markAsFinished()
                                    done.resume()
                                    return
                                }
                                if feed.mixes, let mixed = mixVoice(into: sample, rate: rate, channels: channels, gain: gain, voice: voiceSample) {
                                    sample = mixed
                                }
                                if !feed.input.append(sample) {
                                    feed.input.markAsFinished()
                                    done.resume()
                                    return
                                }
                            }
                        }
                    }
                }
            }
        }
        if reader.status == .failed { writer.cancelWriting(); throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        await writer.finishWriting()
        guard writer.status == .completed else { throw JobError.writeFailed(writer.error?.localizedDescription ?? "unknown") }
    }

    /// The same sound with the film turned down and the voice added, as a new sample buffer.
    private static func mixVoice(into sample: CMSampleBuffer, rate: Double, channels: Int,
                                 gain: (Int) -> Float, voice: (Int) -> Float) -> CMSampleBuffer? {
        let frames = CMSampleBufferGetNumSamples(sample)
        guard frames > 0, let format = CMSampleBufferGetFormatDescription(sample),
              let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let bytes = frames * channels * MemoryLayout<Float>.size
        var copy: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil,
                                                 customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0,
                                                 blockBufferOut: &copy) == noErr, let copy,
              CMBlockBufferAssureBlockMemory(copy) == noErr else { return nil }
        var pointer: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(copy, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: nil, dataPointerOut: &pointer) == noErr,
              let pointer,
              CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: pointer) == noErr else { return nil }
        let floats = UnsafeMutableRawPointer(pointer).assumingMemoryBound(to: Float.self)
        let first = Int((CMSampleBufferGetPresentationTimeStamp(sample).seconds * rate).rounded())
        for f in 0..<frames {
            let n = first + f, g = gain(n), v = voice(n)
            guard g != 1 || v != 0 else { continue }
            for c in 0..<channels {
                let i = f * channels + c
                floats[i] = max(-1, min(1, floats[i] * g + v))
            }
        }
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: CMTimeScale(rate)),
                                        presentationTimeStamp: CMSampleBufferGetPresentationTimeStamp(sample),
                                        decodeTimeStamp: .invalid)
        var size = channels * MemoryLayout<Float>.size
        var out: CMSampleBuffer?
        guard CMSampleBufferCreateReady(allocator: nil, dataBuffer: copy, formatDescription: format, sampleCount: frames,
                                        sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &out) == noErr
        else { return nil }
        return out
    }
}
