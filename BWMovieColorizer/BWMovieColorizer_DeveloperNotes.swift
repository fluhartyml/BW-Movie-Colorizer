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
