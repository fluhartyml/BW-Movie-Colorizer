# B&W Movie Colorizer

Colorizes black-and-white movies on your Mac, iPhone or iPad, and saves a color copy of each in the folder you
choose, with “(Colorized)” added to the name. Queue a folder of movies and let it run overnight.

- **On the device.** The open-source DDColor model, converted to Core ML, runs on the Apple GPU. Nothing is uploaded.
- **Only the color is new.** Each frame keeps the original's full-resolution brightness and detail; the model adds the
  color, which is steadied across neighboring frames so it doesn't flicker.
- **Sound and subtitles come along** untouched.
- **Files from anywhere the Files app reaches** — a network drive or a USB drive. The copy is made on the device and
  moved to the folder you chose when it's finished; Finder opens on the copies when the batch is done; if the drive isn't there, it waits and tries again.
- **Preview** shows the movie as it's colorized — beside the black-and-white original on a wide screen.
- **Reframe to 16:9** crops a 4:3 picture to widescreen and slides the frame to follow faces.
- A notification when the queue is done.

## Building

The Core ML model (`BWMovieColorizer/DDColor.mlpackage`, about 450 MB) is not in this repository — it is over
GitHub's file size limit. Make it with [video-colorizer](https://github.com/fluhartyml/video-colorizer)'s
`coreml/convert.py` and put it at that path. Then run `Scripts/install-hooks.sh` once, so every build carries its
commit count as the build number.

## Credits and licenses

- **DDColor** — the colorizing model and its weights — by Xiaoyang Kang, Tao Yang, Wenqi Ouyang, Peiran Ren, Lingzhi Li
  and Xuansong Xie (ICCV 2023), [github.com/piddnad/DDColor](https://github.com/piddnad/DDColor), Apache License 2.0.
  The license is included as `BWMovieColorizer/DDColor-LICENSE.txt` and shown in the app's About page.
- **video-colorizer** (MIT) — the scripts and measurements this app's colorizing follows.

Directed by Michael Fluharty. Written by Claude.

Copyright © 2026 Michael Fluharty. This copyright covers Michael Fluharty's original work only. It does not claim or
intend ownership of the work of the original developers named here. DDColor and its weights belong to their authors.
