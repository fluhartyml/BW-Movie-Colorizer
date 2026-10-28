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
// REM  --preview makes the Preview pictures too, as the app does with Preview on (that path crashed once, 2026-10-28).
//

#if os(macOS)
import Foundation

enum CLIRunner {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let flag = args.firstIndex(of: "--colorize"), args.count > flag + 2 else { return }
        let source = URL(fileURLWithPath: args[flag + 1]), destination = URL(fileURLWithPath: args[flag + 2])
        let job = MovieJob(source: source, destination: destination, reframe: args.contains("--reframe"))
        let preview = args.contains("--preview")
        job.wantsPreview = { preview }
        var previews = 0
        let started = Date()
        var lastShown = -1
        job.onProgress = { progress in
            if progress.colorized != nil, progress.original != nil { previews += 1 }
            let percent = Int(progress.fraction * 100)
            if percent != lastShown, percent % 10 == 0 { lastShown = percent; print("\(percent)%"); fflush(stdout) }
        }
        let done = DispatchSemaphore(value: 0)
        var failure: Error?
        Task.detached {
            do { try await job.run(colorizer: try Colorizer()) } catch { failure = error }
            done.signal()
        }
        done.wait()
        if let failure {
            print("FAILED: \(failure.localizedDescription)")
            exit(1)
        }
        for note in job.notes { print("NOTE: \(note)") }
        if preview { print("PREVIEW pictures made: \(previews)") }
        print(String(format: "DONE in %.1f s → %@", Date().timeIntervalSince(started), destination.path))
        exit(0)
    }
}
#endif
