# Auto FPS

A per-activity frame rate limiter for GTA: San Andreas / SA-MP, written for
[MoonLoader](https://blast.hk/moonloader/).

One cap per situation. Cruise at 60 in a car, sit at 120 indoors, drop to 25
while swimming, uncap on foot. The script watches what you are doing and moves
the cap for you.

![The Auto FPS settings window](media/menu.png)

It also removes the two throttles that would otherwise fight it: SA-MP's
built-in ~100 FPS cap and GTA's own 14 ms frame delay. That part matters for
more than headroom, and it is documented in
[docs/frame-pacing.md](docs/frame-pacing.md) - the usual "unlock the FPS" patch
leaves SA-MP still overwriting `CTimer::ms_fTimeStep`, which is what makes
strafing run at the wrong speed at high frame rates.

## Modes

| Group | Modes |
| --- | --- |
| On foot | Exterior, Interior, Sniper scope, Spray can |
| Land | Car, Motorcycle, Bicycle |
| Air | Helicopter, Plane |
| Water | Boat, Swimming |

Two-wheelers that are not in the moto or bicycle model lists (Pizzaboy, Quad)
fall through to the car cap.

Any cap set above the **Uncapped above** threshold means "do not limit at all",
and the slider reads `No limit` instead of a number.

## Install

Grab the zip from [Releases](https://github.com/akacross/autofps/releases) and
extract it over your `moonloader/` folder. The archive is laid out to match, so
every file lands where it belongs:

```
moonloader/
  autofps.lua
  lib/
    fAwesome5.lua
    akacross/cursor.lua
    mimgui/          (init, imgui, cdefs, dx9, win32, cimguidx9.dll)
  resource/
    fonts/fa-solid-900.ttf
```

You almost certainly already have `lib/mimgui/`. Skip it if you would rather keep
your copy - see [THIRD-PARTY.md](THIRD-PARTY.md).

Then type `/afps` in game to open the settings window. Escape closes it.

**Requires** MoonLoader 0.26+ and SAMPFUNCS + CLEO or moonsamp.

### Dependencies

| Module | Required | Bundled | Notes |
| --- | --- | --- | --- |
| `mimgui` | yes | yes | the menu |
| `akacross.cursor` | yes | yes | cursor / input / player-lock owner |
| `fAwesome5` + `fa-solid-900.ttf` | no | yes | icons only; the menu degrades cleanly without them |
| `moonloader` | yes | no | ships with MoonLoader (supplies the `VK_*` constants) |
| `memory` | yes | no | ships with MoonLoader |
| `windows.message` | yes | no | ships with MoonLoader |
| `encoding` | yes | no | ships with MoonLoader |
| `ffi`, `bit` | yes | no | LuaJIT built-ins |

Nothing that ships with MoonLoader is bundled - overwriting those with a copy
from one machine could downgrade an otherwise working install.

Every module is loaded through a guarded `require`. A missing *required* one
aborts the script with one readable line in chat instead of failing somewhere far
from the cause, and nothing below that point registers a hook, an `OnFrame` or a
chat command.

## Settings

| Control | What it does |
| --- | --- |
| **Enable Auto FPS** | Master switch. Off means no cap is ever applied. |
| **Low CPU** | Sleeps most of each capped frame instead of busy-waiting it. Leave it on unless you see pacing jitter. |
| **Reset** | Restores every cap and setting to its default. The window keeps its position. |
| **Uncapped above** | Any slider set above this reads `No limit`. Also the top of every slider. |

Hold **CTRL** and click a slider to type an exact value.

Settings live in `moonloader/config/autofps.json` and are written when the
window closes, when the script unloads, and on `Reset`. A malformed or
truncated file is reported and replaced with defaults rather than crashing the
script. See [docs/configuration.md](docs/configuration.md).

## How the limiter works

The cap is applied in `onD3DPresent`, from `QueryPerformanceCounter`
timestamps. In **Low CPU** mode the wait is split: `Sleep()` for the bulk of it
with `timeBeginPeriod(1)` raised so the granularity is about a millisecond, and
a busy spin only for the last 2 ms, which is what keeps the pacing accurate. A
pure spin pins a core for as long as the cap asks for - at a 60 FPS cap that is
roughly 90% of every frame.

Both loops are bounded. `QueryPerformanceCounter` is monotonic, and a single
present can never stall longer than 250 ms no matter what the clock reports.

The mode is re-derived on a 100 ms tick rather than every frame, and the whole
limiter switches itself off if no high-resolution timer is available.

## Documentation

- [docs/frame-pacing.md](docs/frame-pacing.md) - the three throttles this
  script removes, what each one is, and why "NOP the sleeps" is the wrong
  patch.
- [docs/configuration.md](docs/configuration.md) - the config file, every key,
  and what happens when it is broken.
- [THIRD-PARTY.md](THIRD-PARTY.md) - what is bundled, from where, under which
  license.

## Compatibility

Tested against SA-MP `0.3.7 R1`, `0.3.7 R3-1`, `0.3.7 R5` and `0.3.DL R1`. The
frame-cap patches resolve their targets by signature scan first and fall back to
a per-build offset table, so an unlisted build is still patched as long as the
signature matches, and an unrecognised one is reported and skipped rather than
written to blind.

`crashes.asi` applies the same SA-MP patch when `crashes.cfg` has `fpslimit 1`,
and it loads before MoonLoader. Auto FPS detects that, reports who owns the
hook, and leaves it alone.

The in-game **Frame Limiter** video option stays meaningful: switch it on and
SA-MP's stock pacing comes back.

## Credits

- The SA-MP frame-cap approach is a port of `crashes.asi`
  ([Whitetigerswt/gtasa_crashfix](https://github.com/Whitetigerswt/gtasa_crashfix),
  `crashes/quickload.cpp`: `disableFPSLock` / `FPSStrafeHook`).
- The 14 ms frame-delay patch is
  [MTA](https://github.com/multitheftauto/mtasa-blue)'s, by way of that project,
  where the comment reads "Remove 14ms wait (Was done every other frame for some
  reason)".
- Menu rendered with [mimgui](https://github.com/THE-FYP/mimgui).

## License

Auto FPS is GPL-3.0, see [LICENSE](LICENSE). Bundled third-party components keep
their own licenses - [THIRD-PARTY.md](THIRD-PARTY.md).
