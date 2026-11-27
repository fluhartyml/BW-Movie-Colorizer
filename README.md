# B&W Movie Colorizer

A Mac, iPhone and iPad app that colorizes black-and-white movies. You pick movies (or a folder of them) and a folder
for the results. The app makes a color copy of each movie, one at a time, and saves it in that folder with
"(Colorized)" added to the name. The original file is never changed. A queue of movies can run overnight.

## What it does

- **Runs on the device.** The open-source DDColor model, converted to Core ML, runs on the CPU and GPU. Nothing is
  uploaded.
- **Only the color is new.** Each frame keeps the original's full-resolution brightness and detail. The model
  supplies the color, which is averaged over 7 neighbouring frames so it does not flicker.
- **Sound and subtitles come along.** Every non-video track of the original is copied into the color copy without
  re-encoding.
- **Files from anywhere the system file picker reaches**, including network and USB drives. The copy is made in the
  app's own storage and copied to your folder when it is finished. If the folder can't be reached, the app tries
  again every minute. It never overwrites a file of the same name.
- **Resume.** The picture is made in 1-minute pieces kept on disk. Stop, a crash, or quitting the app loses at most
  the piece in progress. Start carries on from there.
- **Adjust Color.** Per movie: Color strength, Contrast and Brightness sliders, judged on three sample frames from
  the movie, plus a **Golden Cinema Age** preset (richer color, S-curve contrast, a little warmth).
- **Anamorphic output shape.** Every copy comes out 4:3 or 16:9 (a switch). Black bars are found and trimmed first.
  A picture of the other shape is half zoomed and half stretched (or squeezed), with the stretch gentlest in the
  middle of the picture. A movie already the chosen shape is left alone.
- **Title Cards, Narration.** For silent films: title cards are found with text recognition and redrawn as sharp
  Futura lettering on plain black, in the card's own ink color. Story and dialogue cards are read aloud in a British
  male system voice, mixed over the film's sound (the film is turned down to a quarter while a card is read).
  Credits and the movie's title card are redrawn but not read. Needs a British English male voice installed on the
  device; without one the copy is still made, with the film's own sound.
- **Preview** shows each frame as it is made. On a wide window (700 points or more) the black-and-white original is
  shown beside it.
- **Progress:** a ring with the percent to a tenth, "Frame N of total", and time left from the last minute's pace.
- **When the queue is done:** a notification. On the Mac, Finder opens with the new copies selected.

## Requirements

- macOS 14 or later on Apple silicon (the Mac build excludes x86_64), or iOS / iPadOS 17 or later.
- Xcode 27 or later to build (the project was created with Xcode 27.0; project format objectVersion 77, which uses
  folder-synchronized groups).
- About 450 MB of disk for the Core ML model, and free space for the copy being made. The app checks for roughly
  twice the expected output size plus 500 MB before it starts a movie.

## Building

1. **Make the Core ML model.** `BWMovieColorizer/DDColor.mlpackage` (about 450 MB) is not in this repository because
   it is over GitHub's file size limit. Make it with
   [video-colorizer](https://github.com/fluhartyml/video-colorizer)'s `coreml/convert.py` (default weights:
   `ddcolor_modelscope`) and put the result at `BWMovieColorizer/DDColor.mlpackage`. The app expects an input named
   `gray_rgb` (1 × 3 × 512 × 512) and an output named `ab` (1 × 2 × 512 × 512). Without the model the app builds, but
   colorizing fails with "The colorizing model is missing from the app."
2. **Install the git hooks once per clone:** `sh Scripts/install-hooks.sh`. They set the build number to the
   repository's commit count after every commit, checkout and merge.
3. Open `BWMovieColorizer.xcodeproj` in Xcode, pick the **BWMovieColorizer** scheme and a destination (My Mac, an
   iPhone or an iPad), set your own signing team, and press Run. The scheme's Run action uses the **Release**
   configuration, because the per-pixel code is about 4 times slower in Debug.

## Using it

1. Press **Add Videos or a Folder** and pick one or more movies, or a folder (every movie in it is added, in name
   order; files that already have "(Colorized)" in the name are skipped).
2. A second window asks **"Where should the color copies go?"** Pick a folder and press **Save Here**. A movie whose
   color copy is already in that folder is not added.
3. If you added one movie, **Adjust Color** opens on its own. Otherwise each row has an **Adjust Color…** button. The
   settings are kept with that movie and are fixed once it starts.
4. Set the switches: **Preview**, **Anamorphic** (4:3 / 16:9) and **Title Cards, Narration**. Anamorphic and Title
   Cards are locked while the queue runs; each movie keeps the settings it started with.
5. Press **Start**. Press **Stop** at any time; **Start** picks up where it left off, even after the app was quit.
6. Finished rows show the folder each copy was saved in. **Clear Finished** removes them from the list. If the app
   isn't allowed to save in a folder, the row shows **Choose Folder…**.

The About page (app menu on the Mac, the info button on iPhone and iPad) shows the exact build, links and the full
DDColor license.

### Command-line mode (Mac)

The Mac app can colorize one file without opening a window. It is used for end-to-end tests. The app is sandboxed, so
the files must be somewhere it may read and write, such as its own container
(`~/Library/Containers/com.nightgard.BWMovieColorizer/Data/tmp/`).

```
"B&W Movie Colorizer.app/Contents/MacOS/B&W Movie Colorizer" --colorize IN OUT [options]
```

| Option | What it does |
|---|---|
| `--16x9` / `--4x3` | Anamorphic output shape. Without either, the shape is unchanged. |
| `--reframe` | The older 4:3 → 16:9 face-following crop (only when neither Anamorphic option is given). |
| `--title-cards` | Title cards redrawn and story cards read aloud. |
| `--strength N --contrast N --brightness N` | The color sliders, each −1 to 1 (0 is Normal). |
| `--golden` | The Golden Cinema Age preset (replaces the three sliders). |
| `--preview` | Makes the Preview pictures too, as the app does with Preview on. |
| `--piece SECONDS` | Piece length (default 60), to test joins on a short clip. |
| `--stop-at FRACTION` | Stops part way (for example 0.5), then resumes from the kept pieces. |
| `--samples FOLDER` | Writes the three Adjust Color sample frames as PNGs instead of colorizing. |

It prints `DONE in N s → OUT` and exits 0, or `FAILED: …` and exits 1.

## Scripts

| Script | What it does |
|---|---|
| `Scripts/install-hooks.sh` | Copies the three hooks below into `.git/hooks/`, then runs each one to prove it works (including that `post-checkout` does nothing on a single-file checkout). Run once per clone. |
| `Scripts/stamp-build.sh` | Sets `CURRENT_PROJECT_VERSION` in `project.pbxproj` to `git rev-list --count HEAD`, and fills in the commit, branch and time in `BuildStamp.swift`. A `+` after the commit means the tree had other uncommitted changes. |
| `Scripts/post-commit` | Git hook: runs `stamp-build.sh` after each commit. |
| `Scripts/post-checkout` | Git hook: runs `stamp-build.sh` after a branch or tag checkout (not after a file checkout). |
| `Scripts/post-merge` | Git hook: runs `stamp-build.sh` after a merge or pull. |

Because the hook runs after the commit is written, the stamp shows up as an uncommitted change to `project.pbxproj`
and `BuildStamp.swift`. That is expected.

## Project layout

```
BWMovieColorizer.xcodeproj/        Xcode project (one app target, macOS + iOS) and the shared scheme
BWMovieColorizer/
  BWMovieColorizerApp.swift        App entry; starts CLI mode on the Mac; About window
  ContentView.swift                The one screen: Preview, switches, progress, Add / Start / Stop, the queue
  ColorAdjustView.swift            Adjust Color sheet: sample frames, Golden Cinema Age, three sliders
  QueueStore.swift                 The queue, saved to disk; runs movies in order; saves copies to the chosen folder
  MovieJob.swift                   One movie: frames through the model in pieces, then joined with the original's tracks
  Colorizer.swift                  The Core ML model, and the Lab color math that paints a frame
  ColorSamples.swift               Picks and colors the three sample frames
  Anamorphic.swift                 Bar trimming and the 4:3 / 16:9 reshape
  Reframer.swift                   Older face-following 4:3 → 16:9 crop (kept for movies started with it)
  TitleCards.swift                 Finds, reads and redraws title cards
  Narration.swift                  Speaks the cards and mixes the voice into the sound
  NotificationRelay.swift          "Your queue is done" notification
  AboutView.swift                  About page and credits
  CLIRunner.swift                  Mac command-line mode
  BuildStamp.swift                 Build stamp, rewritten by Scripts/stamp-build.sh
  Typography.swift                 App font sizes (18 pt minimum)
  BWMovieColorizer_DeveloperNotes.swift   Notes for developers (comments only)
  DDColor-LICENSE.txt              DDColor's Apache 2.0 license, shipped in the app
  DDColor.mlpackage                The model (not in git; see Building)
  Assets.xcassets                  App icon and accent color
Scripts/                           Build-number stamping and git hooks
DEVELOPER-NOTES.md                 Architecture, pipeline, known issues, history
```

## Third-party code

| Work | Author | License | How it is used |
|---|---|---|---|
| **DDColor** (model design and trained weights, `ddcolor_modelscope`) | Xiaoyang Kang, Tao Yang, Wenqi Ouyang, Peiran Ren, Lingzhi Li, Xuansong Xie (ICCV 2023), [github.com/piddnad/DDColor](https://github.com/piddnad/DDColor) | Apache License 2.0 | Converted to Core ML and run by the app. The license ships as `BWMovieColorizer/DDColor-LICENSE.txt` and is shown on the About page. The weights are not in this repository. |

Tools used only to make the model file, by `video-colorizer`'s `convert.py`. None of them is part of this repository
or the app:

| Tool | Author | License |
|---|---|---|
| PyTorch | The PyTorch Foundation / Meta and contributors | BSD-3-Clause |
| coremltools | Apple Inc. | BSD-3-Clause |
| NumPy | NumPy developers | BSD-3-Clause |
| huggingface_hub | Hugging Face | Apache License 2.0 |

`video-colorizer` (MIT) is Michael Fluharty's own project, not third-party. The app uses no Swift packages,
CocoaPods or other libraries; everything else is Apple's system frameworks (SwiftUI, AVFoundation, Core ML, Vision,
Core Image, Accelerate, Core Text, UserNotifications). The Futura typeface used for title cards is a system font on
Apple devices and is not bundled.

Michael Fluharty's copyright claims none of the work listed above. DDColor and its weights belong to their authors,
and each tool belongs to its authors.

## Copyright

Copyright © 2026 Michael Fluharty. This copyright covers Michael Fluharty's original work only. It does not claim or
intend ownership of the work of the original developers named above.
