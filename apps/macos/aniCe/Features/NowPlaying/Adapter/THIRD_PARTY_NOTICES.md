# Now Playing adapter attribution

This component adapts macOS MediaRemote and scripting-dictionary support from [Vorssaint](https://github.com/vorssaint/vorssaint-utils) (revision `b0599423cbf38dd0e28415ccd3f9874a2548668f`).

Copyright (C) 2026 Vorssaint. Licensed under `GPL-3.0-or-later`; the packaged `GPL-LICENSE.txt` and repository root `LICENSE` contain the full GNU GPL text. Original SPDX and copyright notices are retained in each adapted file. No notch UI, queue inspection, lyrics, radial menus, or upstream artwork is incorporated.

<details>
<summary>Adapted files and changes</summary>

- `Sources/NowPlayingAdapter/NowPlayingAdapter.swift`: notification-driven reads, bounded callback waits, and directed commands; queue calls removed and loader symbols renamed.
- `Sources/NowPlayingAdapter/NowPlayingSelection.swift`: native client/path discovery, recording validation, and command routing; retains selection across metadata gaps and recovered duration samples.
- `Sources/Vorssaint/Services/Notch/NotchPlaybackSource.swift`: bounded source inventory prioritizing playing sources before paused sources.
- `Sources/Vorssaint/Services/Notch/NotchPlaybackCommand.swift`: bounded line framing and recording-targeted requests; queue commands removed.
- `Sources/Vorssaint/Services/Notch/NotchMusicAutomationSupport.swift`: bounded scripting-dictionary parsing with shuffle removed (adapted as `aniCe/Features/NowPlaying/PlaybackAutomation.swift`).
- `Resources/now-playing.pl`: fixed loader entry points renamed for aniCe.

</details>

The native implementation uses private MediaRemote APIs. Symbol or metadata availability alone does not establish directed-command support.
