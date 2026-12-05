# Animated Background

Animated wallpapers for Omarchy. A drop-in replacement for the stock
`omarchy.background` service that plays looping GIF and animated WebP files
from a theme's `backgrounds/` folder instead of freezing on their first
frame. Static wallpapers, theme transitions and the slanted reveal wipe are
unchanged; only the surfaces that draw an animated file go through
`AnimatedImage`.

Playback pauses on battery by default and can be driven over IPC, so a
keybinding or a power hook can stop the loop when it is not wanted.

## Install

```bash
omarchy plugin add https://github.com/WeaselBiggs/omarchy-animated-background.git --enable
omarchy restart shell
```

Enabling it disables `omarchy.background` automatically (the manifest says
which plugin it stands in for); `omarchy plugin disable dan.background`
brings the stock one back. Service plugins are not hot-swapped, so the
restart is required, and so is any later edit to the QML.

## Using it

Put a `.webp`, `.gif`, `.apng` or `.mng` in a theme's `backgrounds/` folder
next to the usual stills. `omarchy theme bg next`, the background picker and
`omarchy-theme-set` already list those extensions, so nothing else changes.
A theme that ships only loops works too.

Frames are decoded on the fly (`cache: false`): an `AnimatedImage` with
caching on holds every frame of a full-screen loop as raw RGBA, which runs to
hundreds of megabytes for a few seconds of video. The cost moves to the CPU
instead, measured on a Framework 13 (AMD 7040):

| Loop | Busy |
|---|---|
| 1440x960, 12 fps | about 13 % of one core |
| 1920x1280, 12 fps | 21 to 27 % of one core |
| paused | 0 % |

So keep clips modest. 1440x960 upscaled to a 2880x1920 panel is invisible on
soft imagery and halves the decode. Dark gradients band badly below WebP
quality 90; 95 is a safe floor. A seamless 8 s loop at 12 fps is 96 frames.

To turn a video into a loop with ffmpeg:

```bash
ffmpeg -i clip.mp4 -t 8 -vf "fps=12,scale=1440:960:flags=lanczos" \
  -c:v libwebp -lossless 0 -q:v 95 -loop 0 -an 1-clip.webp
```

## Controls

IPC target is `background`, the same as the stock plugin, so existing
callers keep working. New calls:

| Call | Effect |
|---|---|
| `omarchy-shell background pause` | Stop on the current frame |
| `omarchy-shell background play` | Resume |
| `omarchy-shell background togglePlay` | One for a keybinding |
| `omarchy-shell background isPlaying` | `true` / `false` |
| `omarchy-shell background frame` | Index of the frame on screen |
| `omarchy-shell background snapshot /tmp/bg.png` | Save what the wallpaper layer is drawing, windows excluded |
| `omarchy-shell background debugState` | JSON of the transition state and every surface's load status |

`pauseOnBattery` is a property at the top of `Background.qml`; set it to
`false` to keep playing unplugged. The battery check uses Quickshell's UPower
service, so nothing is polled.

A keybinding in `~/.config/hypr/bindings.lua`:

```lua
bind("SUPER ALT", "B", "exec", "omarchy-shell background togglePlay")
```

## How it works

Each of the three wallpaper surfaces (the base, the outgoing wallpaper and
the incoming one under the reveal mask) is a small `Frame` component holding
an `Image` and an `AnimatedImage`. The file extension decides which one is
visible and loaded; the other has an empty source. `Image` stays asynchronous,
cached and decoded at screen size exactly as in the stock plugin, so static
themes behave as before. Video wallpapers (mp4, webm and the like) are left
to Omarchy's own video layer, as in stock.

The plugin tracks the stock background shipped with Omarchy 4.6.0. These
things differ from the stock transition logic, all forced by `AnimatedImage`
loading local files synchronously where `Image` is asynchronous:

- The reveal is re-checked when `revealProgress` is reset to 0, because an
  animated incoming surface can already be Ready before that happens.
- Playback is asserted from a function rather than bound. `AnimatedImage`
  drops its own `playing` to false when a load lands while the surface is
  still hidden, and a binding whose inputs have not changed never restores
  it, which left the first clip after a still wallpaper on frame 0.
- Animated files skip the stock native-size probe, the decode-ahead
  `prepare` call and the lock screen's shared still cache, none of which
  apply to a clip decoded frame by frame.
- Readiness checks inside status handlers read the live `Image` or
  `AnimatedImage` status rather than a derived `ready` binding. QML
  refreshes dependent bindings only after the handlers for a status change
  have run, so the binding reads as the previous value at the one moment
  that matters, and nothing re-checks afterwards.

`omarchy-theme-set` deletes and recreates the current theme directory on
every switch. A loop being decoded from that directory loses its file,
errors and freezes on its last frame, and reassigning the same path to an
`AnimatedImage` does not reload it. `showBackground()` blanks the path first
when the file is animated, so the surface opens the new file.

## Files

```
manifest.json    plugin manifest (kinds: service, clonedFrom omarchy.background)
Background.qml   the renderer: transitions as stock, plus Frame, playback and IPC
```

Built for the author's Aurora Drift theme, whose four wallpapers are
procedural ffmpeg loops. Any theme can ship loops the same way.
