//
//  TitleCards.swift
//  BWMovieColorizer
//
//  The words on a silent film's title cards: found, redrawn crisp, and (story and dialogue cards only) read aloud.
//
// REM  HIS IDEAS, 2026-10-29, watching The Lost World's cards come out purple-blue:
// REM  · "it would be neat if it used the british voice and dubbed tts over the title cards because this is a silent
// REM    film before they recorded voices" — Narration.swift speaks them; a British MALE voice (his standing rule: male only).
// REM  · "redo the title cards using a black background and the same text color but redid the text so it would look crisp"
// REM  · "cant it import the art like it were clipart?" — only the LETTERS are covered and redrawn; the art stays.
// REM  · "i want it to redraw ALL cards credits and dialog cards, i just dont want it to read credits or the movie title
// REM    alloud" — every card is redrawn; credits and the title card are never spoken.
// REM  A card is never colorized: it keeps the original's own color (no more purple cards).
// REM  HOW, after the build-13/16 tests on The Lost World:
// REM  · The movie is SCANNED ONCE before colorizing (about twice a second, careful reading). Measured on its cards: the
// REM    quick reader saw NOTHING on the title card or the cast list; the careful one read them nearly right.
// REM  · Each card is read on up to five of its frames and every line takes the reading most frames agree on. The
// REM    reader's own confidence is no guide — it was "100% sure" of "Mr. Levis Stone" and "Miss Margaret MeWach".
// REM  · One redrawn picture per card, used for every frame it is on screen — steadier than the film itself.
// REM  · Behind the old letters the card's own texture is filled in from either side, not a flat dark block.
// REM  · The ink color is taken from the letters' bodies (bright, still colored), lifted to the brightness of their cores.
//

import AVFoundation
import CoreGraphics
import CoreImage
import CoreText
import CoreVideo
import Foundation
import Vision

/// A card that is read aloud: where it is in the film, and its words.
struct SpokenCard: Codable, Equatable {
    var start: Double
    var end: Double
    var text: String
}

final class TitleCards {
    enum Look {
        /// Not a card — colorize as usual.
        case scene
        /// A card shown as the new picture.
        /// The card's own picture with its old letters filled in, and the words to draw on top — drawn LAST, on the
        /// finished frame, after any Anamorphic zoom and stretch (his design, 2026-10-29: the rebuilt words "shouldnt
        /// effect the zoom and stretch"). An unreadable card is its original picture and no words.
        case card(CIImage, [CardLine])
    }

    /// One line of a card's words: where it was on the original frame (pixels, top-left origin), its size and ink.
    struct CardLine {
        let text: String
        let rect: CGRect
        let size: CGFloat
        let color: CGColor
        /// Heavy lettering on the original is set in Futura Bold, lighter in Futura Medium.
        let heavy: Bool
    }

    private struct Segment {
        var start: Double
        var end: Double
        let image: CIImage
        let lines: [CardLine]
        let words: String
        let speech: String?
    }

    private var segments: [Segment] = []

    /// The cards to read aloud, in film order.
    var spoken: [SpokenCard] {
        segments.compactMap { s in s.speech.map { SpokenCard(start: s.start, end: s.end, text: $0) } }
    }

    /// What the frame at `seconds` should look like.
    func look(at seconds: Double) -> Look {
        var lo = 0, hi = segments.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if seconds < segments[mid].start { hi = mid - 1 } else if seconds > segments[mid].end { lo = mid + 1 } else { return .card(segments[mid].image, segments[mid].lines) }
        }
        return .scene
    }

    // MARK: Scanning the movie

    private struct Candidate {
        var start: Double
        var end: Double
        var thumb: [Float]
        var frames: [CVPixelBuffer]
        var lastKept: Double
    }

    /// Reads the whole movie once and prepares every card. `progress` gets 0…1; `cancelled` is asked as it goes.
    static func scan(_ asset: AVURLAsset, track: AVAssetTrack, fps: Double, duration: Double,
                     progress: (Double) -> Void, cancelled: () -> Bool) throws -> TitleCards {
        let cards = TitleCards()
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        guard reader.startReading() else { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        defer { reader.cancelReading() }

        let every = max(1, Int((fps / 2).rounded()))   // about two looks a second
        let step = Double(every) / fps
        var index = 0
        var candidate: Candidate?
        var lastLook = -step
        while let sample = output.copyNextSampleBuffer() {
            defer { index += 1 }
            guard index % every == 0, let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
            if cancelled() { throw JobError.stopped }
            let t = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if index % (every * 20) == 0 { progress(min(1, t / max(duration, 0.001))) }
            autoreleasepool {
                let thumb = Self.thumbnail(frame)
                if var c = candidate, Self.same(c.thumb, thumb) {
                    // Still the same card.
                    c.end = t; c.thumb = thumb
                    if c.frames.count < 5 && t - c.lastKept >= 0.6, let copy = Self.copy(frame) { c.frames.append(copy); c.lastKept = t }
                    candidate = c
                } else {
                    if let c = candidate { cards.finish(c, step: step) }
                    candidate = nil
                    if Self.isCard(Self.read(frame)), let copy = Self.copy(frame) {
                        // Starts half way back to the last look, which wasn't this card.
                        candidate = Candidate(start: (lastLook + t) / 2, end: t, thumb: thumb, frames: [copy], lastKept: t)
                    }
                }
            }
            lastLook = t
        }
        if reader.status == .failed { throw JobError.unreadable(reader.error?.localizedDescription ?? "unknown") }
        if let c = candidate { cards.finish(c, step: step) }
        progress(1)
        return cards
    }

    private func finish(_ candidate: Candidate, step: Double) {
        // Every kept frame read carefully; each line takes the reading most frames agree on.
        // Read at three times the size (much better on these small old frames: "Presents", "By arrangement with",
        // "Gladys" came through only enlarged), and the first kept frame is skipped when there are others — a card
        // fading in gave "THEOST VORLD".
        let usable = candidate.frames.count > 1 ? Array(candidate.frames.dropFirst()) : candidate.frames
        // REM  His idea, 2026-10-29 — the HDR "sandwich" for the cards: each frame is read three ways, a stop darker (bright
        // REM  letters don't bloom together), as it is, and a stop brighter (faint letters in a dark corner come up), and
        // REM  all of those readings vote.
        let exposures: [Double] = [-1, 0, 1]
        let readings = usable.flatMap { f in exposures.map { Self.read(f, enlarged: true, exposure: $0) } }
        guard let best = readings.indices.max(by: { Self.letters(readings[$0]) < Self.letters(readings[$1]) }),
              Self.isCard(readings[best]) else { return }
        let lines = readings[best].map { line -> Line in
            var votes: [String: Int] = [:]
            for reading in readings {
                if let match = reading.min(by: { Self.distance($0.box, line.box) < Self.distance($1.box, line.box) }),
                   Self.distance(match.box, line.box) < line.box.height * 0.6 {
                    votes[match.text, default: 0] += 1
                }
            }
            // Most votes wins; a tie goes to the best frame's own reading.
            let top = votes.values.max() ?? 0
            let text = votes[line.text] == top ? line.text : votes.first { $0.value == top }?.key ?? line.text
            return Line(text: text, box: line.box)
        }
        let frame = usable[best / exposures.count]
        let words = lines.map(\.text).joined(separator: " ")
        let (image, drawn) = Self.redraw(frame, lines) ?? (CIImage(cvPixelBuffer: frame), [])
        // Ends half way to the next look, which wasn't this card.
        let end = candidate.end + step / 2
        // A card fading in looks like several cards with the same words: one card, the later (brighter) picture.
        if let last = segments.last, candidate.start - last.end < step * 1.5, Self.sameWords(last.words, words) {
            segments[segments.count - 1] = Segment(start: last.start, end: end, image: image, lines: drawn, words: words, speech: last.speech)
            return
        }
        // The movie's title is its first card, near the start, and never a card in quote marks (a clip from the middle
        // starts on dialogue — the build-17 test took "As we swung the cage…" for the title).
        let quoted = words.contains("\u{201C}") || words.contains("\"") || words.hasPrefix("*") || words.hasPrefix("'")
        let credits = Self.isCredits(words, first: segments.isEmpty && candidate.start < 120 && !quoted)
        segments.append(Segment(start: max(0, candidate.start), end: end, image: image, lines: drawn, words: words,
                                speech: credits ? nil : Self.speech(words)))
    }

    // MARK: Reading

    private struct Line {
        let text: String
        /// In Vision's 0…1 space, origin bottom left.
        let box: CGRect
    }

    private static func read(_ frame: CVPixelBuffer, enlarged: Bool = false, exposure: Double = 0) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        var image = CIImage(cvPixelBuffer: frame)
        if exposure != 0 { image = image.applyingFilter("CIExposureAdjust", parameters: [kCIInputEVKey: exposure]) }
        if enlarged { image = image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: 3.0, kCIInputAspectRatioKey: 1.0]) }
        guard (try? VNImageRequestHandler(ciImage: image).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            observation.topCandidates(1).first.map { Line(text: clean($0.string), box: observation.boundingBox) }
        }
    }

    /// The reader sometimes takes these cards' curly quote marks for strings of foreign letters ("dinosaursiẠỊẠi",
    /// "ẠiI want…") — measured on The Lost World, 2026-10-29. A run like that at either end of a line is a quote mark;
    /// any such letter left inside is dropped.
    static func clean(_ text: String) -> String {
        let odd = "[^\\x00-\\x7F\\u2018-\\u201D\\u2014\\u2013]"
        var t = text.replacingOccurrences(of: "(?<=[A-Za-z.,!?])[iIl|]*\(odd)\\S*$", with: "\"", options: .regularExpression)
        t = t.replacingOccurrences(of: "^\\S*?\(odd)[iIl|]*(?=[A-Z])", with: "\"", options: .regularExpression)
        t = t.replacingOccurrences(of: odd, with: "", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    private static func letters(_ lines: [Line]) -> Int { lines.reduce(0) { $0 + $1.text.filter(\.isLetter).count } }

    /// A card is mostly words: a dozen letters or more, spread over a fair share of the frame. A shop sign in a scene is
    /// a few words in a corner.
    private static func isCard(_ lines: [Line]) -> Bool {
        guard letters(lines) >= 12 else { return false }
        let covered = lines.reduce(CGRect.null) { $0.union($1.box) }
        return covered.width * covered.height >= 0.12
    }

    private static func distance(_ a: CGRect, _ b: CGRect) -> CGFloat { hypot(a.midX - b.midX, a.midY - b.midY) }

    private static func sameWords(_ a: String, _ b: String) -> Bool {
        func set(_ s: String) -> Set<Substring> { Set(s.lowercased().split { !$0.isLetter }.filter { $0.count > 2 }) }
        let x = set(a), y = set(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        return Double(x.intersection(y).count) / Double(x.union(y).count) >= 0.5
    }

    /// Credits and the movie's own title card — never read aloud. The first card of the film is taken as its title.
    private static func isCredits(_ text: String, first: Bool) -> Bool {
        if first { return true }
        let t = text.lowercased()
        if t.contains("....") || t.contains("…") { return true }
        let marks = ["cast", "presents", "pictures", "inc.", "copyright", "arrangement", "directed", "photograph",
                     "production", "produced", "scenario", "screen play", "titles by", "art direction", "the end"]
        return marks.contains { t.contains($0) }
    }

    /// The words as they should be spoken: quote marks gone, dashes become pauses.
    private static func speech(_ text: String) -> String {
        var s = text
        for mark in ["\u{201C}", "\u{201D}", "\"", "`", "\u{00B4}", "*"] { s = s.replacingOccurrences(of: mark, with: "") }
        // Single quotes go too, but not an apostrophe inside a word ("It's").
        s = s.replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![A-Za-z])'|'(?![A-Za-z])", with: "", options: .regularExpression)
        for dash in ["— —", "- -", "--", "—", "–"] { s = s.replacingOccurrences(of: dash, with: ", ") }
        s = s.replacingOccurrences(of: "(?<=[a-z])-(?=\\s|$)", with: ",", options: .regularExpression)
        s = s.replacingOccurrences(of: " ,", with: ",")
        while s.contains(",,") { s = s.replacingOccurrences(of: ",,", with: ",") }
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
    }

    // MARK: Frames

    private static func copy(_ frame: CVPixelBuffer) -> CVPixelBuffer? {
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame)
        var out: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA, nil, &out)
        guard let out else { return nil }
        CVPixelBufferLockBaseAddress(frame, .readOnly); CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []); CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let s = CVPixelBufferGetBaseAddress(frame), let d = CVPixelBufferGetBaseAddress(out) else { return nil }
        let sr = CVPixelBufferGetBytesPerRow(frame), dr = CVPixelBufferGetBytesPerRow(out)
        for y in 0..<h { memcpy(d + y * dr, s + y * sr, w * 4) }
        return out
    }

    /// The frame as 64 × 48 gray levels, 0…1.
    private static func thumbnail(_ frame: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        var out: [Float] = []
        for ty in 0..<48 {
            for tx in 0..<64 {
                let p = base + (ty * h / 48) * row + (tx * w / 64) * 4
                out.append((Float(p[0]) * 0.0722 + Float(p[1]) * 0.7152 + Float(p[2]) * 0.2126) / 255)
            }
        }
        return out
    }

    /// Still the same picture: hardly any patch of it changed. Not an average over the whole frame — a dark scene and a
    /// dark card average out nearly alike (build 16 held a card over the man on the telephone for that reason).
    private static func same(_ a: [Float], _ b: [Float]) -> Bool {
        guard a.count == b.count, !a.isEmpty else { return false }
        let changed = zip(a, b).filter { abs($0 - $1) > 0.06 }.count
        return Double(changed) / Double(a.count) < 0.03
    }

    // MARK: Redrawing

    /// The card with its letters covered and drawn again sharp, in their own color. Nil when letters and card can't be
    /// told apart anywhere.
    private static func redraw(_ frame: CVPixelBuffer, _ lines: [Line]) -> (CIImage, [CardLine])? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)

        // A copy of the frame to paint on, top row first (as the pixel buffer is).
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { memcpy(&pixels[y * w * 4], source + y * row, w * 4) }
        func level(_ i: Int) -> Float { Float(pixels[i]) * 0.0722 + Float(pixels[i + 1]) * 0.7152 + Float(pixels[i + 2]) * 0.2126 }

        struct Plan { let text: String; let rect: CGRect; var color: CGColor?; let heavy: Bool }
        var plans: [Plan] = []
        for line in lines where line.text.contains(where: \.isLetter) {
            // Vision's box, in pixels, top-left origin, a little larger so the letters' edges are inside it.
            let pad = line.box.height * Double(h) * 0.2
            let rect = CGRect(x: line.box.minX * Double(w) - pad, y: (1 - line.box.maxY) * Double(h) - pad,
                              width: line.box.width * Double(w) + 2 * pad, height: line.box.height * Double(h) + 2 * pad)
                .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard rect.width > 2, rect.height > 2 else { continue }

            // Brightness of every pixel in the box: the letters are the bright ones, the card behind them the dark ones.
            var levels: [(Float, Int)] = []
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) { let i = (y * w + x) * 4; levels.append((level(i), i)) }
            }
            levels.sort { $0.0 < $1.0 }
            let n = levels.count
            func mean(_ part: ArraySlice<(Float, Int)>) -> (b: Float, g: Float, r: Float, level: Float) {
                var b: Float = 0, g: Float = 0, r: Float = 0, l: Float = 0
                for (lv, i) in part { b += Float(pixels[i]); g += Float(pixels[i + 1]); r += Float(pixels[i + 2]); l += lv }
                let c = Float(max(1, part.count))
                return (b / c, g / c, r / c, l / c)
            }
            let back = mean(levels.prefix(max(1, n * 3 / 10)))
            let core = mean(levels.suffix(max(1, n / 25)))
            // The letters' bodies hold their color; the very cores are near white. Body color, core brightness.
            let body = mean(levels[(n * 80 / 100)..<max(n * 80 / 100 + 1, n * 96 / 100)])
            // REM  His catch, build 24: "the font weights arnt similar to the originals" — and the ink was dimmer. The
            // REM  share of the box the letters cover tells heavy lettering from light; the ink is the letters' own
            // REM  color brought up to the brightness of their cores.
            let mid = back.level + (core.level - back.level) * 0.5
            let share = Float(levels.filter { $0.0 > mid }.count) / Float(max(1, n))
            let heavy = share > 0.24
            if ProcessInfo.processInfo.environment["COLORIZER_DEBUG"] != nil {
                print(String(format: "LINE share %.3f contrast %.0f %@ %@", share, core.level - back.level, heavy ? "BOLD" : "medium", line.text))
            }
            // A faint line (the dark corner of a card — build 24 lost "Jacko … By himself") is still drawn, in the
            // card's usual ink, worked out below from the other lines.
            var color: CGColor?
            if core.level - back.level > 30 {
                let lift = min(2.5, core.level / max(body.level, 1))
                let ink = (b: min(255, body.b * lift * 0.6 + core.b * 0.4), g: min(255, body.g * lift * 0.6 + core.g * 0.4),
                           r: min(255, body.r * lift * 0.6 + core.r * 0.4))
                color = CGColor(srgbRed: CGFloat(ink.r / 255), green: CGFloat(ink.g / 255), blue: CGFloat(ink.b / 255), alpha: 1)
            }
            plans.append(Plan(text: line.text, rect: rect.insetBy(dx: pad, dy: pad), color: color, heavy: heavy))
        }
        // The card's usual ink — the middle one of the lines that could be measured.
        let measured = plans.compactMap(\.color).sorted { ($0.components?.reduce(0, +) ?? 0) < ($1.components?.reduce(0, +) ?? 0) }
        guard let usual = measured.isEmpty ? nil : measured[measured.count / 2] else { return nil }
        for i in plans.indices where plans[i].color == nil { plans[i].color = usual }

        // REM  His word, build 23: "the background can be blank because its a weird background image" — and his first
        // REM  ask was "a black background and the same text color". The card becomes plain black; its words are drawn
        // REM  on it last (drawLines), in their own ink color. (The fill that smeared the art sideways is gone.)
        // One size for the card, as a title writer would set it; a line too long for its place is set a little smaller.
        let texts = plans.map { quotes($0.text) }
        let fits = zip(plans, texts).map { fit($1, in: $0.rect) }
        let size = fits.sorted()[fits.count / 2]
        let drawn = zip(zip(plans, texts), fits).map {
            CardLine(text: $0.1, rect: $0.0.rect, size: min(size, $1), color: $0.0.color ?? usual, heavy: $0.0.heavy)
        }
        let black = CIImage(color: CIColor(red: 0, green: 0, blue: 0)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        return (black, drawn)
    }

    /// Draws a card's words onto the finished frame `out` (BGRA). `place` takes a point on the original frame (pixels,
    /// top-left) to the same point on the finished one. If the words would run past the top or bottom (Anamorphic's
    /// zoom trims a little there), the whole block is drawn smaller and closer together so every line stays in view.
    static func drawLines(_ lines: [CardLine], into out: CVPixelBuffer, place: (CGPoint) -> CGPoint) {
        guard !lines.isEmpty else { return }
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        let w = CVPixelBufferGetWidth(out), h = CVPixelBufferGetHeight(out)
        guard let context = CGContext(data: CVPixelBufferGetBaseAddress(out), width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: CVPixelBufferGetBytesPerRow(out), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(true)
        let centers = lines.map { place(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
        // REM  His catch, build 23: "they are not in colums". A line on the left half of the card keeps its LEFT edge,
        // REM  one on the right half its RIGHT edge, one across the middle stays centered — so a cast list's names and
        // REM  actors stay in straight columns and a title stays centered.
        let cardMid = (lines.map(\.rect.minX).min()! + lines.map(\.rect.maxX).max()!) / 2
        let lefts = lines.map { place(CGPoint(x: $0.rect.minX, y: $0.rect.midY)).x }
        let rights = lines.map { place(CGPoint(x: $0.rect.maxX, y: $0.rect.midY)).x }
        let tops = zip(lines, centers).map { $1.y - $0.size * 0.7 }, bottoms = zip(lines, centers).map { $1.y + $0.size * 0.7 }
        let margin = Double(h) * 0.04
        let low = tops.min() ?? 0, high = bottoms.max() ?? Double(h)
        let room = Double(h) - 2 * margin
        let squeeze = min(1, room / max(high - low, 1))
        let middle = (low + high) / 2
        for (k, (line, center)) in zip(lines, centers).enumerated() {
            var y = Double(h) / 2 + (center.y - middle) * squeeze
            if squeeze == 1 { y = min(max(center.y, margin + line.size * 0.7), Double(h) - margin - line.size * 0.7) }
            let face = line.heavy ? boldName : fontName
            let font = CTFontCreateWithName(face, line.size * squeeze, nil)
            var drawn = Self.line(line.text, font: font, color: line.color)
            var width = CTLineGetTypographicBounds(drawn, nil, nil, nil)
            // Never wider than the frame.
            if width > Double(w) * 0.94 {
                let smaller = CTFontCreateWithName(face, line.size * squeeze * Double(w) * 0.94 / width, nil)
                drawn = Self.line(line.text, font: smaller, color: line.color)
                width = CTLineGetTypographicBounds(drawn, nil, nil, nil)
            }
            let slack = line.rect.width * 0.1
            let start: Double
            if line.rect.maxX < cardMid + slack { start = lefts[k] }                 // left column
            else if line.rect.minX > cardMid - slack { start = rights[k] - width }   // right column
            else { start = center.x - width / 2 }                                   // across the middle
            let x = min(max(start, Double(w) * 0.03), Double(w) * 0.97 - width)
            let cap = CTFontGetCapHeight(font)
            // CoreGraphics counts from the bottom.
            context.textPosition = CGPoint(x: x, y: Double(h) - y - cap / 2)
            CTLineDraw(drawn, context)
        }
    }

    /// Opening and closing quote marks, which the reader often takes for asterisks on these old cards.
    private static func quotes(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "(^|\\s)[*'\"`]+(?=\\S)", with: "$1\u{201C}", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?<=\\S)[*\"`]+(\\s|$)", with: "\u{201D}$1", options: .regularExpression)
        // A closing mark set apart at the end of the line ("uproar! *") joins the word before it.
        t = t.replacingOccurrences(of: "\\s+[*\"`'\u{201D}]+$", with: "\u{201D}", options: .regularExpression)
        return t
    }

    private static let fontName = "Futura-Medium" as CFString
    private static let boldName = "Futura-Bold" as CFString

    /// The largest size at which `text` fits `box` (pixels): as wide as the original line, and short enough that lines
    /// never run into each other.
    private static func fit(_ text: String, in box: CGRect) -> CGFloat {
        let font = CTFontCreateWithName(fontName, 100, nil)
        let width = CTLineGetTypographicBounds(line(text, font: font, color: CGColor(gray: 1, alpha: 1)), nil, nil, nil)
        guard width > 0 else { return 12 }
        let capHeight = CTFontGetCapHeight(font) / 100
        return min(100 * box.width / width, box.height * 0.8 / max(capHeight * 1.35, 0.1))
    }

    private static func line(_ text: String, font: CTFont, color: CGColor) -> CTLine {
        // Core Text's own keys — the same on Mac and iPhone.
        let attributes: [NSAttributedString.Key: Any] = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                                                          NSAttributedString.Key(kCTForegroundColorAttributeName as String): color]
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }

    /// One line of words at `size`, centered where the original line was. Futura is close to the clean lettering of
    /// 1920s cards, and ships on every Apple device.
    private static func draw(_ text: String, in box: CGRect, size: CGFloat, color: CGColor, context: CGContext) {
        let font = CTFontCreateWithName(fontName, size, nil)
        let drawn = line(text, font: font, color: color)
        let width = CTLineGetTypographicBounds(drawn, nil, nil, nil)
        let capHeight = CTFontGetCapHeight(font)
        context.textPosition = CGPoint(x: box.midX - width / 2, y: box.midY - capHeight / 2)
        CTLineDraw(drawn, context)
    }
}
