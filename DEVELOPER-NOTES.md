# B&W Movie Colorizer — developer notes

Internal notes for whoever works on this next. Facts here were checked against the code at commit `2a5399f`
(build 25). Anything not checked is marked **unverified**.

The in-project notes file is `BWMovieColorizer/BWMovieColorizer_DeveloperNotes.swift` (comments only). Keep the two in
step.

## Identity

| | |
|---|---|
| Display name | B&W Movie Colorizer (`PRODUCT_NAME` and `CFBundleDisplayName`) |
| Bundle ID | `com.nightgard.BWMovieColorizer` |
| Platforms | macOS 14+ (arm64 only: `EXCLUDED_ARCHS[sdk=macosx*] = x86_64`), iOS / iPadOS 17+ (iPhone and iPad) |
| Language | Swift 5 language mode, SwiftUI, Observation (`@Observable`) |
| Targets | One app target. No test target, no app extensions, no Swift packages. |
| Version | `MARKETING_VERSION = 1.0`; build number = git commit count |

## Architecture in one paragraph

`QueueStore` (main actor, `@Observable`) owns the queue and runs one movie at a time. For each movie it builds a
`MovieJob` and runs `makePieces` on a detached task. The job reads frames with `AVAssetReader`, asks `Colorizer` for
each frame's color, steadies the color over 7 frames, paints the frame (or a title card), optionally reshapes it
(`Anamorphic`), and writes 1-minute H.264 pieces with `AVAssetWriter`. When every piece exists, `MovieJob.assemble`
joins them with the original's other tracks by passthrough export, `Narration.mix` optionally adds the spoken cards,
and `QueueStore.moveIntoPlace` copies the file to the folder the user chose. All UI is in `ContentView` and
`ColorAdjustView`.

## Files and key types

| File | Key types | Role |
|---|---|---|
| `BWMovieColorizerApp.swift` | `BWMovieColorizerApp`, `AboutWindow` (Mac) | Entry point. Calls `CLIRunner.runIfRequested()` on the Mac before any window. Sets the notification delegate. Replaces the Mac "About" menu item. |
| `ContentView.swift` | `ContentView`, `PreviewPane`, `WorkingStatus`, `WorkingDots`, `QueueList` | The single screen. Two `fileImporter`s: movies/folders, then the destination folder. Switch states are `@AppStorage` (`previewOn`, `titleCardsOn`, `widescreenOn`) and pushed into the store. |
| `ColorAdjustView.swift` | `ColorAdjustView`, `AdjustSlider` | Adjust Color sheet. Makes its own `Colorizer` (a second model instance), so it works while a movie is running. Each slider change saves via `QueueStore.setColors` and repaints the samples. |
| `QueueStore.swift` | `QueueStore`, `QueueItem`, `LockedFlag`, `Bookmarks` | Queue state, persistence, running, saving, retry timer, keep-awake. |
| `MovieJob.swift` | `MovieJob`, `Piece`, `JobProgress`, `JobError` | One movie: scan, pieces, join. |
| `Colorizer.swift` | `Colorizer`, `ColorMap`, `ColorAdjustments`, `Lab`, `ColorizerError` | Model inference and the per-pixel paint. |
| `ColorSamples.swift` | `ColorSamples`, `ColorSample` | Three sample frames for Adjust Color. |
| `Anamorphic.swift` | `Anamorphic` | Bar detection and the non-linear 4:3 / 16:9 reshape. |
| `Reframer.swift` | `Reframer` | Older face/saliency-following crop. Only used for a movie started before Anamorphic existed, or by CLI `--reframe`. |
| `TitleCards.swift` | `TitleCards`, `SpokenCard`, `TitleCards.CardLine`, `TitleCards.Look` | Finds, reads (OCR) and redraws title cards. |
| `Narration.swift` | `Narration` | Text-to-speech of story cards and the audio remix. |
| `NotificationRelay.swift` | `NotificationRelay` | Local notification when the queue is done; on the Mac a tap reveals the newest copy in Finder. |
| `AboutView.swift` | `AboutView`, `Links` | About page: build stamp, links, DDColor credit and full license, copyright. |
| `CLIRunner.swift` | `CLIRunner` (Mac only) | `--colorize IN OUT` command-line mode. See README for options. |
| `BuildStamp.swift` | `BuildStamp` | Commit, branch and build time, rewritten by `Scripts/stamp-build.sh`. Build number is read from the bundle. |
| `Typography.swift` | `Font.appBody` etc. | Fixed font sizes, 18 pt minimum, so the system can't shrink them. |
| `BWMovieColorizer_DeveloperNotes.swift` | — | Comment-only notes. |

## The pipeline, step by step

### 1. Adding movies (`QueueStore.add`)
- The user picks movies or folders, then a destination folder.
- A folder adds every file whose type conforms to `.movie`, sorted by name, skipping hidden files and names that
  contain "(Colorized)".
- Anything whose `Name (Colorized).ext` already exists in the destination is skipped.
- The same file name already queued (not done or failed) is not added twice.
- Each item stores a bookmark to the file and to the destination folder (security-scoped on the Mac; plain bookmarks
  on iOS).

### 2. Starting a movie (`QueueStore.colorize`)
- Settings are frozen on the item the first time it runs: `reframe` (false for new movies), `widescreen` (the
  Anamorphic switch), `titleCards`, and `colors`. A resumed movie keeps them.
- Free-space check: `MovieJob.estimatedBytes` (bit rate estimate, counted twice) + 500 MB, against
  `volumeAvailableCapacityForImportantUsage` of the work folder.
- One `Colorizer` is created and reused across movies.

### 3. Title card scan (`TitleCards.scan`, only when Title Cards is on)
- The whole movie is read once before colorizing, about two frames a second. Progress shows as
  "Reading the title cards · N%".
- A frame is a card candidate when Vision (accurate, language correction on) reads at least 12 letters covering at
  least 12% of the frame.
- A card lasts while a 64 × 48 gray thumbnail changes in fewer than 3% of its patches (patch count, not average).
- Up to five frames per card are kept; the first is dropped if there are others (fade-in). Each is read enlarged 3×
  at −1, 0 and +1 EV. Each line takes the reading most of those agree on.
- Cards with the same words close together are merged (fade-ins).
- The film's first card is taken as the title if it starts within 120 s and is not in quote marks. It and credit-like cards (keywords such as "cast",
  "presents", "directed", dotted leaders) are not spoken.
- Redraw: the card becomes plain black. Each line keeps its position, gets an ink color from the letters' bodies
  lifted toward their cores, and is set in Futura Medium or Futura Bold (bold when more than 24% of the line's box is
  ink). Faint lines get the card's median ink color.
- Set `COLORIZER_DEBUG` in the environment to print each line's ink share and contrast.

### 4. Anamorphic plan (`Anamorphic.plan`)
- Bars: 12 frames across the movie (5% to 95%); a row or column is a bar only if it is dark (≤ 24 of 255) in every
  one. Slivers under 2% are ignored. If fewer than 4 frames could be read, no bars are assumed.
- Returns nil (no reshape) when there are no bars and the shape is within 3% of the target.
- Half zoom, half stretch: for ratio r between target and source, keep 1/√r of the height (narrower source) or √r of
  the width (wider source), then reshape the rest.
- Column mapping s = a·u + (1 − a)·u³ across the picture. Middle magnification is capped at 1.1 (stretch) or 0.92
  (squeeze); a ≤ 1.45 so the map never folds back. Output has square pixels.

### 5. Pieces (`MovieJob.makePieces` / `writePiece`)
- Piece length 60 s of film (`MovieJob.pieceSeconds`; CLI `--piece`). Each piece is a `.mov` named
  `piece-<UUID>.mov` in the work folder.
- Each piece reads 4 frames past each edge so the color steadying is the same across a join.
- Frames are read as 32BGRA. For each frame, `Colorizer.colorMap` runs the model.
- A frame is written once the 3 frames after it are in: its color is the mean of up to 7 maps (3 before, 3 after).
- Per frame: a title card frame uses the card image; otherwise `Colorizer.paint`. Then `Anamorphic.apply` if
  reshaping. Then the card's words are drawn last (`TitleCards.drawLines`), so the reshape never distorts them.
  Words keep their columns: left-half lines left-aligned, right-half lines right-aligned, middle lines centered.
- Encoder: H.264, average bit rate max(1 Mbit/s, width × height × fps × 0.2). The source's pixel aspect ratio is kept
  unless Anamorphic reshaped the picture.
- After each piece, `onPiece` saves it to the queue file synchronously on the main thread. That is what makes resume
  work.
- Stop sets a locked flag. The current piece is closed at the frame it reached and `JobError.stopped` is thrown.

### 6. The model and the paint (`Colorizer`)
- Model: `DDColor.mlmodelc` from the bundle. Compute units `.cpuAndGPU` (the Neural Engine washed out the color in a
  test on an M1, per the notes; not re-measured).
- Input `gray_rgb` Float16 1 × 3 × 512 × 512: the frame is shrunk bilinearly to 512 × 512 and each pixel becomes the
  sRGB encoding of its luminance Y, repeated in three channels.
- Output `ab` 1 × 2 × 512 × 512: Lab a and b.
- Paint: for each output pixel, take the original's full-resolution luminance, look up a/b nearest-neighbour from the
  512 map, and convert Lab → sRGB (OpenCV's float Lab, D65). Rows run in parallel with `concurrentPerform`.
- Sliders act after the model, so moving one never reruns it. Color strength scales a/b by (1 + s). Contrast and
  Brightness act on the sRGB-encoded lightness around middle gray, through a 4096-entry curve. Golden Cinema Age
  starts at strength 0.3, contrast 0.25, brightness 0.05, adds an S-curve to lightness, lifts faint color most
  (×1.3 to ×1.8) and adds +3 to b (warmth).

### 7. Join (`MovieJob.assemble`)
- An `AVMutableComposition` gets the pieces' video at their start times, and every non-video track of the original
  for its full duration, with language codes.
- Exported with `AVAssetExportPresetPassthrough` to `<item UUID>.<ext>` in the work folder. File type follows the
  name's extension: `.mov`, `.m4v`, else `.mp4`.
- A track that can't be added becomes a note on the row ("A sound track couldn't be carried over.").
- If the join fails, the pieces are kept and the item goes back to Stopped.

### 8. Narration (`Narration.mix`, only when cards were found to speak)
- Voice: the highest-quality installed `en-GB` voice whose gender is male. None installed → a note, no narration.
- Each card is spoken with `AVSpeechSynthesizer.write` (created and started on the main thread, 60 s give-up),
  converted to mono Float32 at the film's sample rate, and placed 0.3 s after the card appears.
- The file is rewritten: the first audio track is decoded to PCM, the film's sound is ducked to 25% under the voice
  with 0.25 s fades, and re-encoded as AAC (128 kbit/s mono, 192 kbit/s stereo). Other tracks are copied. The result
  replaces the file in place.
- The CLI keeps the main run loop turning while it waits, because the speech engine delivers on the main thread.

### 9. Save (`QueueStore.moveIntoPlace`)
- Copies the finished file to the destination folder with `NSFileCoordinator`. If a file of that name exists, the
  copy stays in the app and the row says so (never overwrites).
- Permission error → status `needsFolder` and a **Choose Folder…** button. Folder unreachable → `waitingForFolder`,
  retried every 60 s by a timer.
- When the whole batch finishes, the Mac opens one Finder window with every saved copy selected, and a notification
  is posted (notification permission is requested each time Start is pressed).

### Persistence and storage
- Queue: `Application Support/queue.json` (JSON of `[QueueItem]`), saved after every change.
- Work folder: `Application Support/Working/` — pieces, finished files waiting to be saved, narration temp files.
- On launch, an item left `working` or `saving` becomes `waiting`; if it has pieces, the row says Start picks up
  where it left off.
- Keep-awake: Mac `ProcessInfo.beginActivity(.userInitiated, .idleSystemSleepDisabled)`; iOS
  `isIdleTimerDisabled`. iOS does not keep working in the background.

### Threading
- `QueueStore` is `@MainActor`. The job runs on a detached task.
- The job reads Preview through `LockedFlag`, not the store (reading the main-actor store from the job's thread
  crashed, fixed in `bd67074`).
- `onProgress` hops to main asynchronously; `onPiece` hops synchronously so the store and job agree on pieces.

## Build settings (from `project.pbxproj`)

| Setting | Value |
|---|---|
| `SDKROOT` | `auto`; `SUPPORTED_PLATFORMS = iphoneos iphonesimulator macosx`; `TARGETED_DEVICE_FAMILY = 1,2` |
| `MACOSX_DEPLOYMENT_TARGET` | 14.0 |
| `IPHONEOS_DEPLOYMENT_TARGET` | 17.0 |
| `SWIFT_VERSION` | 5.0 |
| `ENABLE_APP_SANDBOX` | YES (entitlements: app sandbox, user-selected read-write, app-scope bookmarks) |
| `ENABLE_HARDENED_RUNTIME` | YES |
| `ENABLE_USER_SCRIPT_SANDBOXING` | YES (why the build number is stamped by git hooks, not a Run Script phase) |
| `GENERATE_INFOPLIST_FILE` | YES; category `public.app-category.photography`; `ITSAppUsesNonExemptEncryption = NO` |
| `CODE_SIGN_STYLE` | Automatic (set your own team to build) |
| `CURRENT_PROJECT_VERSION` | rewritten by `Scripts/stamp-build.sh` to the commit count |
| Project | objectVersion 77, `PBXFileSystemSynchronizedRootGroup` (files in `BWMovieColorizer/` are picked up automatically) |
| Scheme | Run, Profile and Archive use Release; Test and Analyze use Debug |

The model package is gitignored. It is compiled to `DDColor.mlmodelc` by Xcode and loaded by that name.

## Build number

`Scripts/stamp-build.sh` writes `CURRENT_PROJECT_VERSION = git rev-list --count HEAD` and fills
`BuildStamp.commit/branch/built`. Hooks (`post-commit`, `post-checkout` for branch/tag checkouts only, `post-merge`)
run it; `Scripts/install-hooks.sh` installs and test-fires them. The post-commit stamp lands after the commit, so the
tree always shows `project.pbxproj` and `BuildStamp.swift` as modified. Do not commit those two just for the stamp.

## Testing

- There is no XCTest target.
- End-to-end tests use the Mac CLI mode (`--colorize`, see README). `--stop-at 0.5` exercises resume,
  `--piece` short joins, `--preview` the Preview path, `--samples` the Adjust Color frames, `--title-cards` the
  card scan and narration.
- Measured 2026-10-28 (from the notes, not re-run): MacBook M4, Release, 8 s PAL clip (704 × 576, PAR 12:11, AC3 +
  mov_text): 204 frames in 45.8 s (about 4.4 fps), sound and subtitles carried over.
- Time Release builds only; Debug is about 4× slower.
- What to check on each build: the copy has the original's sound and subtitle tracks; Stop then Start resumes; a
  title-card movie keeps its cards uncolored.

## Known issues and loose ends

- **Not run on an iPhone or iPad yet** (per the notes; unverified whether that changed). Speed there is unmeasured.
- **Narration in the GUI app is untested** (per working notes; the CLI test was blocked by the sandbox). Unverified.
- **OCR misreads names** on old cast cards (for example "Lowis" for "Lewis"). The 3-exposure vote helps but does not
  fix all of them.
- **Golden Cinema Age may look too magenta** (a working note; not tuned since).
- The **Title Cards switch's help text** says cards are kept "in their own color"; since build 24 the background is
  plain black and only the ink keeps the card's color.
- `TitleCards.draw(_:in:size:color:context:)` is unused (dead code).
- The `.done` case "Saved next to the original" in `QueueList.describe` is unreachable (done rows return earlier).
- `Reframer` is legacy: new movies always get `reframe = false`. It stays so a movie started with it resumes in the
  same shape.
- Movies are matched for "already queued" by file name only, so two different files with the same name in different
  folders count as one.
- The iOS file picker grants access per file; saving into a folder needs the destination folder pick (or
  **Choose Folder…**).
- The foldable-phone behaviour (fold as a Preview toggle) is undecided. Width ≥ 700 pt is the only rule now.

## History (from `git log`)

25 commits on `main`, all 2026-10-28 and 2026-10-29. Build number = commit count.

**2026-10-28**
- `33273b7` (build 1) First commit: Mac and iOS app, DDColor Core ML, queue, Preview, Reframe, notifications, CLI. Copies were saved next to the original.
- `0910d9f` App icon (light and dark 1024 px; Mac slot uses the light one).
- `71452f1` Preview and Reframe are switches on every device.
- `bd67074` Fix crash with Preview on: the job reads Preview through a locked flag.
- `f405ea4` Visible progress: frame N of total, time left, percent to a tenth; Run uses Release.
- `5e740cc` Resume: 1-minute pieces kept on disk.
- `ec25843` Color sliders per movie, judged on 3 sample frames.
- `a8b92ab` Start resumes a stopped movie (Start was grayed out after Stop).

**2026-10-29**
- `981e055`, `7ff0f4d` Choose Folder actually saves, and opens the folder with the copy selected.
- `6524a10` Mac empty-queue text says Finder.
- `b72a5b6` Batch saves to one folder chosen after picking movies; Finder opens when the batch is done.
- `d7a09e6` Title Cards and Narration (`TitleCards.swift`, `Narration.swift`).
- `418e91c` Anamorphic 4:3 / 16:9 output replaces Reframe; Golden Cinema Age preset; CLI `--16x9`, `--4x3`,
  `--golden`.
- `7bedc82`, `6ad9573`, `a846d73` Title Cards switch label: "Title Cards" with "Narration" under it, same font.
- `eff8e89` Title cards rework: scan once before colorizing, read on several frames and voted, patch-count card
  detection, title rule; speech engine on the main thread with a one-minute give-up.
- `bc19d89` Finished rows show the folder the copy was saved in.
- `c3a9e75`, `593b3a6` Anamorphic: half zoom, half squeeze or stretch, both directions.
- `e2216f6` OCR junk letters at line ends become quote marks again.
- `47b4957` Card words drawn last, after Anamorphic; cards read at 3×; fade-in frames skipped.
- `77d4d11` Card words keep their columns; cards on plain black.
- `2a5399f` (build 25) Futura Bold for heavy lettering, brighter ink, faint lines still drawn, three-exposure voting.

## Credits

DDColor by Xiaoyang Kang, Tao Yang, Wenqi Ouyang, Peiran Ren, Lingzhi Li and Xuansong Xie (ICCV 2023), Apache 2.0.
See README "Third-party code". Copyright © 2026 Michael Fluharty; that copyright claims none of DDColor's work.
