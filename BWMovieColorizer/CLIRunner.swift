//
//  CLIRunner.swift
//  BWMovieColorizer
//
//  The Mac app's command-line mode: colorize one file without opening a window.
//
// REM  His convention (feedback_he_means_cli_not_api): an app's "API" is a CLI mode — one CLIRunner.swift, called with
// REM  runIfRequested() from the App's init(). Used to test the colorizing end to end. The app is sandboxed, so the files
// REM  must be somewhere it may read and write, e.g. its own container
// REM  (~/Library/Containers/com.nightgard.BWMovieColorizer/Data/tmp/).
// REM
// REM    "B&W Movie Colorizer.app/Contents/MacOS/B&W Movie Colorizer" --colorize IN OUT [--reframe] [--preview]
// REM        [--piece SECONDS] [--stop-at FRACTION]
// REM  --preview      makes the Preview pictures too, as the app does with Preview on (that path crashed once, 2026-10-28).
// REM  --piece        piece length in seconds of film (default 60), to test joins on a short clip.
// REM  --stop-at 0.5  stops half way, then starts a NEW job from the pieces kept — the resume path, end to end.
// REM  --strength N --contrast N --brightness N   the color sliders, each −1…1 (0 = Normal).
// REM  --title-cards   title cards kept in their own color, redrawn sharp, story cards read aloud (TitleCards, Narration).
// REM  --16x9 / --4x3   Anamorphic output shape (bars trimmed, then stretched or squeezed). --golden  Golden Cinema Age.
// REM  --samples FOLDER   writes the three sample frames ColorAdjustView shows, as PNGs, painted with those sliders.
//

#if os(macOS)
import Foundation
import ImageIO

enum CLIRunner {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--colorize"), args.count > flag + 2 else { return }
        func value(_ name: String) -> Double? { args.firstIndex(of: name).flatMap { args.count > $0 + 1 ? Double(args[$0 + 1]) : nil } }
        let source = URL(fileURLWithPath: args[flag + 1]), destination = URL(fileURLWithPath: args[flag + 2])
        let work = destination.deletingLastPathComponent()
        let widescreen: Bool? = args.contains("--16x9") ? true : args.contains("--4x3") ? false : nil
        let reframe = args.contains("--reframe"), preview = args.contains("--preview"), cards = args.contains("--title-cards")
        let stopAt = value("--stop-at")
        let started = Date()
        var adjust = ColorAdjustments(strength: value("--strength") ?? 0, contrast: value("--contrast") ?? 0,
                                      brightness: value("--brightness") ?? 0)
        if args.contains("--golden") { adjust = .goldenCinemaAge }

        func makeJob(_ pieces: [Piece], _ top: Int?, _ spoken: [SpokenCard] = []) -> MovieJob {
            let job = MovieJob(source: source, workFolder: work, reframe: reframe, widescreen: widescreen, adjustments: adjust, titleCards: cards,
                               spoken: spoken, pieces: pieces, cropTop: top)
            if let piece = value("--piece") { job.pieceLength = piece }
            job.wantsPreview = { preview }
            return job
        }

        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        Task.detached {
            do {
                let colorizer = try Colorizer()
                if let at = args.firstIndex(of: "--samples"), args.count > at + 1 {
                    let folder = URL(fileURLWithPath: args[at + 1])
                    let samples = try await ColorSamples.load(source, colorizer: colorizer)
                    for (i, image) in ColorSamples.render(samples, adjust).enumerated() {
                        let url = folder.appendingPathComponent("sample-\(i + 1).png") as CFURL
                        guard let file = CGImageDestinationCreateWithURL(url, "public.png" as CFString, 1, nil) else { continue }
                        CGImageDestinationAddImage(file, image, nil)
                        CGImageDestinationFinalize(file)
                    }
                    print("SAMPLES: \(samples.count) written to \(folder.path)")
                    done.signal()
                    return
                }
                var job = makeJob([], nil)
                var previews = 0
                job.onProgress = { p in
                    if p.colorized != nil { previews += 1 }
                    if let stopAt, p.fraction >= stopAt { job.cancel() }
                }
                do {
                    try await job.makePieces(colorizer: colorizer)
                } catch JobError.stopped {
                    print("STOPPED with \(job.pieces.count) pieces, ending at \(String(format: "%.2f", job.pieces.last.map { $0.start + $0.length } ?? 0)) s")
                    job = makeJob(job.pieces, job.cropTop, job.spoken)
                    job.onProgress = { p in if p.colorized != nil { previews += 1 } }
                    try await job.makePieces(colorizer: colorizer)
                    print("RESUMED to \(job.pieces.count) pieces")
                }
                var notes = try await MovieJob.assemble(source: source, pieces: job.pieces, workFolder: work, into: destination)
                for card in job.spoken { print(String(format: "CARD %.1f–%.1f s: %@", card.start, card.end, card.text)) }
                if let note = await Narration.mix(job.spoken, into: destination, workFolder: work) { notes.append(note) }
                for piece in job.pieces { try? FileManager.default.removeItem(at: work.appendingPathComponent(piece.file)) }
                for note in notes { print("NOTE: \(note)") }
                if preview { print("PREVIEW pictures made: \(previews)") }
            } catch { failure = error }
            done.signal()
        }
        // The main thread keeps turning: the speech engine (Narration) hands its sound over on it.
        while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        if let failure {
            print("FAILED: \(failure.localizedDescription)")
            exit(1)
        }
        print(String(format: "DONE in %.1f s → %@", Date().timeIntervalSince(started), destination.path))
        exit(0)
    }
}
#endif
