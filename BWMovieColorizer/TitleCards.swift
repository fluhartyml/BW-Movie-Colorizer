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
// REM  · "the credits dont need narration though" — credit cards are redrawn but never spoken.
// REM  A card is never colorized: it keeps the original's own color (no more purple cards).
// REM  A card the reader isn't sure of (hand lettering, a bad print) is kept exactly as the original — a wrong word
// REM  drawn sharp is worse than a right word drawn blurry.
// REM  A card holds still for seconds, so it is read ONCE and the same redrawn picture is used for every frame it is
// REM  on screen — steadier than the film itself. Checked about 5 times a second, not every frame (Vision costs time).
//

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
        /// A card shown as the new picture: redrawn, or the original as it was.
        case card(CIImage)
    }

    private struct Card {
        /// A tiny gray copy of the card, to tell "still the same card" without reading it again.
        let thumb: [Float]
        let image: CIImage
        let speech: String?
        let start: Double
        var end: Double
    }

    /// Cards to be read aloud, in film order.
    private(set) var spoken: [SpokenCard]
    private let checkEvery: Int
    /// Frames since the last look for words — starts due, so the first frame is checked.
    private var sinceCheck: Int
    private var current: Card?

    init(fps: Double, spoken: [SpokenCard] = []) {
        checkEvery = max(1, Int((fps / 5).rounded()))
        sinceCheck = checkEvery
        self.spoken = spoken
    }

    /// What frame `frame` at `seconds` should look like.
    func look(_ frame: CVPixelBuffer, at seconds: Double) -> Look {
        sinceCheck += 1
        if sinceCheck >= checkEvery {
            sinceCheck = 0
            check(frame, at: seconds)
        }
        guard var card = current else { return .scene }
        card.end = seconds
        current = card
        return .card(card.image)
    }

    /// Closes the card on screen, if any — called at the end of a piece's frames and of the film.
    func finish() {
        close()
    }

    // MARK: Reading

    private func check(_ frame: CVPixelBuffer, at seconds: Double) {
        let thumb = Self.thumbnail(frame)
        // Still the same card: the picture hasn't changed. Reading it again could give a different layout (build-12 test:
        // one card was redrawn five different ways while it was on screen).
        if let current, Self.difference(current.thumb, thumb) < 0.04 { return }
        let lines = Self.read(frame, level: .fast)
        guard Self.isCard(lines) else { close(); return }
        close()
        // A new card: read it carefully once, and redraw it.
        let careful = Self.read(frame, level: .accurate)
        let text = careful.map(\.text).joined(separator: " ")
        let credits = Self.isCredits(careful)
        let image = Self.redraw(frame, careful, strict: credits) ?? CIImage(cvPixelBuffer: frame)
        current = Card(thumb: thumb, image: image, speech: credits ? nil : Self.speech(text), start: seconds, end: seconds)
    }

    private func close() {
        guard let card = current else { return }
        current = nil
        guard let speech = card.speech, !speech.isEmpty else { return }
        // A card cut across two pieces is one card.
        if let last = spoken.last, last.text == speech, card.start - last.end < 0.5 {
            spoken[spoken.count - 1].end = card.end
        } else {
            spoken.append(SpokenCard(start: card.start, end: card.end, text: speech))
        }
    }

    private struct Line {
        let text: String
        let confidence: Float
        /// In Vision's 0…1 space, origin bottom left.
        let box: CGRect
    }

    private static func read(_ frame: CVPixelBuffer, level: VNRequestTextRecognitionLevel) -> [Line] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = level
        request.usesLanguageCorrection = level == .accurate
        guard (try? VNImageRequestHandler(cvPixelBuffer: frame).perform([request])) != nil else { return [] }
        return (request.results ?? []).compactMap { observation in
            guard let best = observation.topCandidates(1).first else { return nil }
            return Line(text: best.string, confidence: best.confidence, box: observation.boundingBox)
        }
    }

    /// The frame as 32 × 24 gray levels, 0…1.
    private static func thumbnail(_ frame: CVPixelBuffer) -> [Float] {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)
        var out: [Float] = []
        for ty in 0..<24 {
            for tx in 0..<32 {
                let p = base + (ty * h / 24) * row + (tx * w / 32) * 4
                out.append((Float(p[0]) * 0.0722 + Float(p[1]) * 0.7152 + Float(p[2]) * 0.2126) / 255)
            }
        }
        return out
    }

    private static func difference(_ a: [Float], _ b: [Float]) -> Float {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Float(a.count)
    }

    /// A card is mostly words: a dozen letters or more, read with some confidence, covering a fair share of the frame.
    /// A shop sign in a scene has a few words in a small corner.
    private static func isCard(_ lines: [Line]) -> Bool {
        let sure = lines.filter { $0.confidence >= 0.3 }
        let letters = sure.reduce(0) { $0 + $1.text.filter(\.isLetter).count }
        guard letters >= 12 else { return false }
        let covered = sure.reduce(CGRect.null) { $0.union($1.box) }
        return covered.width * covered.height >= 0.12
    }

    /// Credits: a cast list, the studio, "presents", dotted leaders between names.
    private static func isCredits(_ lines: [Line]) -> Bool {
        let text = lines.map(\.text).joined(separator: " ").lowercased()
        if text.contains("....") || text.contains("…") { return true }
        let marks = ["cast", "presents", "pictures", "inc.", "copyright", "arrangement", "directed", "photograph",
                     "production", "produced", "scenario", "screen play", "titles by", "art direction", "the end"]
        return marks.contains { text.contains($0) }
    }

    /// The words as they should be spoken: quote marks and dashes become pauses.
    private static func speech(_ text: String) -> String {
        var s = text
        for mark in ["\u{201C}", "\u{201D}", "\"", "`", "\u{00B4}", "*"] { s = s.replacingOccurrences(of: mark, with: "") }
        // Single quotes go too, but not an apostrophe inside a word ("It's").
        s = s.replacingOccurrences(of: "[\u{2018}\u{2019}]", with: "'", options: .regularExpression)
        s = s.replacingOccurrences(of: "(?<![A-Za-z])'|'(?![A-Za-z])", with: "", options: .regularExpression)
        for dash in ["— —", "--", "—", "–"] { s = s.replacingOccurrences(of: dash, with: ", ") }
        s = s.replacingOccurrences(of: " ,", with: ",")
        while s.contains(",,") { s = s.replacingOccurrences(of: ",,", with: ",") }
        while s.contains("  ") { s = s.replacingOccurrences(of: "  ", with: " ") }
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
    }

    // MARK: Redrawing

    /// The card with its letters covered and drawn again sharp, in their own color. Nil when the reading isn't sure enough.
    private static func redraw(_ frame: CVPixelBuffer, _ lines: [Line], strict: Bool) -> CIImage? {
        let floor: Float = strict ? 0.8 : 0.5
        guard !lines.isEmpty, lines.allSatisfy({ $0.confidence >= floor }),
              lines.reduce(0, { $0 + $1.text.filter(\.isLetter).count }) >= 12 else { return nil }

        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let source = CVPixelBufferGetBaseAddress(frame)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let w = CVPixelBufferGetWidth(frame), h = CVPixelBufferGetHeight(frame), row = CVPixelBufferGetBytesPerRow(frame)

        // A copy of the frame to paint on, top row first (as the pixel buffer is).
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for y in 0..<h { memcpy(&pixels[y * w * 4], source + y * row, w * 4) }

        struct Plan { let text: String; let rect: CGRect; let color: CGColor }
        var plans: [Plan] = []
        for line in lines {
            // Vision's box, in pixels, top-left origin, a little larger so the letters' edges are inside it.
            let pad = line.box.height * Double(h) * 0.2
            let rect = CGRect(x: line.box.minX * Double(w) - pad, y: (1 - line.box.maxY) * Double(h) - pad,
                              width: line.box.width * Double(w) + 2 * pad, height: line.box.height * Double(h) + 2 * pad)
                .integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))
            guard rect.width > 2, rect.height > 2 else { continue }

            // Brightness of every pixel in the box: the letters are the bright ones, the card behind them the dark ones.
            var levels: [(Float, Int)] = []
            for y in Int(rect.minY)..<Int(rect.maxY) {
                for x in Int(rect.minX)..<Int(rect.maxX) {
                    let i = (y * w + x) * 4
                    levels.append((Float(pixels[i]) * 0.0722 + Float(pixels[i + 1]) * 0.7152 + Float(pixels[i + 2]) * 0.2126, i))
                }
            }
            levels.sort { $0.0 < $1.0 }
            // The ink is the brightest few pixels — the letters' cores, not their soft edges (build 12 drew them too dim).
            let dark = levels.prefix(max(1, levels.count * 3 / 10)), bright = levels.suffix(max(1, levels.count / 25))
            func mean(_ part: ArraySlice<(Float, Int)>) -> (b: Float, g: Float, r: Float, level: Float) {
                var b: Float = 0, g: Float = 0, r: Float = 0, l: Float = 0
                for (level, i) in part { b += Float(pixels[i]); g += Float(pixels[i + 1]); r += Float(pixels[i + 2]); l += level }
                let n = Float(part.count)
                return (b / n, g / n, r / n, l / n)
            }
            let back = mean(dark), ink = mean(bright)
            // Not enough difference between letters and card to tell them apart — leave the whole card as it is.
            guard ink.level - back.level > 40 else { return nil }

            // Cover the letters: every pixel nearer the ink than the card, and its neighbours, gets the card's own color.
            // Low, so the soft glow around each old letter goes too (build 12 left ghosts).
            let cut = back.level + (ink.level - back.level) * 0.15
            var mask = Set<Int>()
            for (level, i) in levels where level > cut { mask.insert(i / 4) }
            for p in mask {
                let px = p % w, py = p / w
                for dy in -2...2 {
                    for dx in -2...2 {
                        let x = px + dx, y = py + dy
                        guard x >= 0, x < w, y >= 0, y < h else { continue }
                        let i = (y * w + x) * 4
                        pixels[i] = UInt8(back.b); pixels[i + 1] = UInt8(back.g); pixels[i + 2] = UInt8(back.r)
                    }
                }
            }
            plans.append(Plan(text: line.text, rect: rect.insetBy(dx: pad, dy: pad),
                              color: CGColor(srgbRed: CGFloat(ink.r / 255), green: CGFloat(ink.g / 255), blue: CGFloat(ink.b / 255), alpha: 1)))
        }
        guard !plans.isEmpty else { return nil }

        // The letters, drawn again at full sharpness.
        guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        context.setShouldAntialias(true)
        context.setShouldSmoothFonts(true)
        // One size for the whole card, as a title writer would set it — the smallest that fits every line.
        let texts = plans.map { quotes($0.text) }
        let size = zip(plans, texts).map { fit($1, in: $0.rect) }.min() ?? 12
        for (plan, text) in zip(plans, texts) {
            // CoreGraphics counts from the bottom; the plan counts from the top.
            let box = CGRect(x: plan.rect.minX, y: Double(h) - plan.rect.maxY, width: plan.rect.width, height: plan.rect.height)
            draw(text, in: box, size: size, color: plan.color, context: context)
        }
        guard let image = context.makeImage() else { return nil }
        return CIImage(cgImage: image)
    }

    /// Opening and closing quote marks, which the reader often takes for asterisks on these old cards.
    private static func quotes(_ text: String) -> String {
        var t = text.replacingOccurrences(of: "(^|\\s)[*'\"`]+(?=\\S)", with: "$1\u{201C}", options: .regularExpression)
        t = t.replacingOccurrences(of: "(?<=\\S)[*\"`]+(\\s|$)", with: "\u{201D}$1", options: .regularExpression)
        return t
    }

    private static let fontName = "Futura-Medium" as CFString

    /// The largest size at which `text` fits `box` (top-left pixels): as wide as the original line, never taller.
    private static func fit(_ text: String, in box: CGRect) -> CGFloat {
        let font = CTFontCreateWithName(fontName, 100, nil)
        let width = CTLineGetTypographicBounds(line(text, font: font, color: CGColor(gray: 1, alpha: 1)), nil, nil, nil)
        guard width > 0 else { return 12 }
        let capHeight = CTFontGetCapHeight(font) / 100
        return min(100 * box.width / width, box.height * 0.95 / max(capHeight * 1.35, 0.1))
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
        context.textPosition = CGPoint(x: box.midX - width / 2, y: box.minY + min(CTFontGetDescent(font), box.height * 0.2))
        CTLineDraw(drawn, context)
    }
}
