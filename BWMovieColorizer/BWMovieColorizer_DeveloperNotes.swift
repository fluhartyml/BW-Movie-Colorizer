//
//  BWMovieColorizer_DeveloperNotes.swift
//  BWMovieColorizer
//
//  Developer Notes — Persistent Memory for AI Assistants
//  Created: 2026 OCT 28 (Claude Code)
//

// ============================================================================
// MARK: - PROJECT IDENTITY
// ============================================================================
//
//  Name:           B&W Movie Colorizer   (his name, 2026-10-28: "yes B&W Movie Colorizer")
//  Bundle ID:      com.nightgard.BWMovieColorizer
//  Platforms:      macOS 14+ (Apple silicon), iOS / iPadOS 17+  ("lets make it for mac and ios")
//  Language:       Swift 5 mode, SwiftUI
//  Location:       /Users/michaelfluharty/Developer.complex/BW-Movie-Colorizer/
//  Design record:  apartment Mind → 3 Yellow - Roster/05 Apps/project_colorizer_app_design.md
//  Build number:   git rev-list --count HEAD via Scripts/ hooks (run Scripts/install-hooks.sh once per clone)

// ============================================================================
// MARK: - THE MODEL (not in git)
// ============================================================================
//
//  BWMovieColorizer/DDColor.mlpackage (~450 MB, FP16) is gitignored — over GitHub's file limit.
//  Made by video-colorizer's coreml/convert.py (DDColor commit 2adb63f, ddcolor_modelscope weights).
//  A copy lives on Lab B: ~/Colorize/coreml/DDColor.mlpackage. Input "gray_rgb" 1×3×512×512, output "ab" 1×2×512×512.
//  Runs CPU + GPU: the Neural Engine washes the color out (measured on M1, 2026-10-27).

// ============================================================================
// MARK: - FILES
// ============================================================================
//
//  Colorizer.swift          one frame → its Lab a/b color; paints original lightness + color into a frame
//  MovieJob.swift           one movie → new file; 7-frame centred color steadying; audio/subtitles passthrough
//  Reframer.swift           4:3 → 16:9 crop that slides up/down to follow faces / saliency (Vision)
//  QueueStore.swift         queue on disk, bookmarks, work-locally-then-move, retry each minute, keep awake
//  NotificationRelay.swift  "Your queue is done"; Mac tap reveals the file in Finder
//  ColorSamples.swift       3 sample frames (title cards skipped by Vision text recognition), colored once, repainted
//  ColorAdjustView.swift    the sample frames + Color strength / Contrast / Brightness sliders, saved per movie
//  ContentView.swift        preview (side by side when ≥ 700 pt wide), Preview / Reframe toggles, ring, queue
//  AboutView.swift          build stamp, links, DDColor credit + full Apache-2.0 text, disclaimer
//  CLIRunner.swift          Mac: --colorize IN OUT [--reframe] — end-to-end test without a window

// ============================================================================
// MARK: - MEASURED
// ============================================================================
//
//  2026-10-28, MacBook M4, Release, 8 s Supercar clip (704×576, PAR 12:11, AC3 + mov_text): 204 frames in 45.8 s
//  (≈4.4 fps) with reframe. Sound (AC3) and subtitles carried over; 16:9 output 704×432 with PAR kept.
//  Debug build is ~4× slower (the per-pixel loops) — time Release only.

// ============================================================================
// MARK: - NOT YET
// ============================================================================
//
//  · Not run on an iPhone or iPad yet. 16e speed with Preview on: to be measured, not assumed.
//  · iOS keeps the screen awake while working (idle timer off); it doesn't run with the app in the background.
//  · App icon: his, from Image Playground — the AppIcon set is empty until he provides it.
//  · Whether the foldable's fold also acts as a Preview toggle: decide with the phone in hand.

// ============================================================================
// MARK: - UPDATE 2026 NOV 27 (docs pass at build 25, commit 2a5399f)
// ============================================================================
//
//  Full write-up: DEVELOPER-NOTES.md at the repo root (architecture, pipeline, build settings, known issues, history).
//  README.md is the public face: what the app does, building, using, scripts, third-party credits.
//  Corrections to the notes above, checked in the code:
//  · App icon: no longer empty — icon-light-1024.png / icon-dark-1024.png added in 0910d9f (Mac slot uses the light one).
//  · Copies no longer go next to the original: after picking movies, one folder window asks where they go (b72a5b6).
//    Finder opens on all the copies when the batch is done.
//  · Reframe is replaced by Anamorphic for new movies (418e91c). Reframer.swift stays only so a movie started with it
//    resumes the same shape (QueueItem.reframe), and for CLI --reframe.
//  · Title cards now come out on plain black with the words redrawn in Futura (Bold for heavy lettering), in the card's
//    own ink color (77d4d11, 2a5399f) — not the original card picture.

// ============================================================================
// MARK: - FILES ADDED SINCE THE LIST ABOVE
// ============================================================================
//
//  Anamorphic.swift         bars trimmed (12 frames across the movie), then half zoom / half non-linear stretch or squeeze
//                           to 4:3 or 16:9; s = a·u + (1 − a)·u³; square-pixel output; place() maps card words after it
//  TitleCards.swift         scan the whole movie once (≈2 looks/s, Vision accurate); each card read on ≤5 frames at 3×,
//                           −1/0/+1 EV, voted per line; redrawn on black; title + credits never spoken
//  Narration.swift          best installed en-GB male voice; film ducked to 25 % under the voice, 0.25 s fades;
//                           only the sound is re-encoded (AAC); synthesizer made and started on the main thread, 60 s give-up
//  ColorSamples.swift       (listed above) — also used by CLI --samples FOLDER
//  BuildStamp.swift         rewritten by Scripts/stamp-build.sh; build number read from the bundle
//  Typography.swift         fixed sizes, 18 pt minimum

// ============================================================================
// MARK: - PIPELINE (one movie)
// ============================================================================
//
//  QueueStore.colorize → settings frozen on the item (reframe, widescreen, titleCards, colors) → free-space check
//  → MovieJob.makePieces: [TitleCards.scan] → [Anamorphic.plan] → 60 s pieces: read BGRA → Colorizer.colorMap
//    → mean of 7 maps (3 before, 3 after) → paint (or card image) → [Anamorphic.apply] → [card words drawn last]
//    → H.264 piece; each piece saved to queue.json at once (resume)
//  → MovieJob.assemble: pieces + every non-video track of the original, passthrough export
//  → [Narration.mix] → QueueStore.moveIntoPlace: NSFileCoordinator copy, never overwrite; needsFolder / retry each minute
//  Storage: Application Support/queue.json and Application Support/Working/.

// ============================================================================
// MARK: - BUILD SETTINGS (project.pbxproj)
// ============================================================================
//
//  macOS 14.0 (arm64 only, x86_64 excluded) · iOS 17.0 · iPhone + iPad · Swift 5.0 · App Sandbox + Hardened Runtime
//  User script sandboxing YES (why stamping is done by git hooks) · generated Info.plist · objectVersion 77 (synced folder)
//  Scheme: Run / Profile / Archive = Release; Test / Analyze = Debug. No test target. No Swift packages.

// ============================================================================
// MARK: - KNOWN ISSUES (2026 NOV 27)
// ============================================================================
//
//  · Narration not yet heard in the GUI app (CLI test was blocked by the sandbox) — unverified.
//  · OCR still misreads some names on cast cards; the vote helps, doesn't fix all.
//  · Golden Cinema Age reported a little magenta — not tuned yet.
//  · Title Cards switch help text still says "in their own color" (true for the ink only; the background is black now).
//  · TitleCards.draw(_:in:size:color:context:) is unused. QueueList.describe's .done "Saved next to the original" is
//    unreachable.
//  · "Already queued" matches by file name only.
