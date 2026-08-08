# Changelog

## 0.3.0

**Frame pacing**

- Auto FPS now removes SA-MP's frame cap and GTA's 14 ms frame delay itself.
  Both used to live in a separate `fixes.lua`; they belong to whichever script
  owns frame pacing.
- The SA-MP patch is a port of `crashes.asi`'s `FPSStrafeHook` rather than the
  usual "NOP the three sleeps". NOPing the sleeps leaves SA-MP's measure arm
  writing `50/fps` over `CTimer::ms_fTimeStep` every 250 ms, which is what makes
  strafing run at the wrong speed at high frame rates. See
  [docs/frame-pacing.md](docs/frame-pacing.md).
- GTA's frame delay byte (`0x53E94C`) is now written as `0`, the patch everyone
  else ships. It was previously written as `1`, which left a ~1 ms floor the
  limiter had to work around, and it was written blind - it is shape-checked and
  verified now.
- The in-game **Frame Limiter** video option becomes the switch: on restores
  stock SA-MP pacing, off leaves this script as the only thing pacing frames.
- Targets are resolved by a built-in `.text` signature scan with a per-build
  offset table behind it. No external scanner module. The signatures are
  patch-tolerant, so an already-patched `samp.dll` still resolves by signature -
  `crashes.asi` loads before MoonLoader and would otherwise defeat the scan.
- Detects when `crashes.asi` already owns the hook and stands down instead of
  writing a second jmp over it.

**Menu**

- New theme, applied only to this window and popped after it, so nothing leaks
  into other scripts' windows.
- The eleven identical full-width sliders become four labelled groups of
  icon + short-noun rows. The row for the mode you are currently in is
  highlighted.
- New header card showing the detected mode, the live cap, and a status line
  that names the one thing actually stopping the cap. The mode is out of the
  window title.
- A slider above the threshold now reads `No limit` instead of `...: 120+`.
- Tooltips on **Low CPU**, **Reset** and **Uncapped above**.
- The FontAwesome font the script already loaded is finally used, and degrades
  cleanly to no glyphs when the module or the TTF is missing.

## 0.2.0

- Rewritten limiter: `QueryPerformanceCounter` timestamps instead of
  `timeGetTime`, whose DWORD wraps every 49.7 days - one wrap made the computed
  wait hugely negative and asked for a sleep of the same magnitude.
- **Low CPU** mode: sleep the bulk of each capped frame and spin only the last
  2 ms, instead of spinning the whole interval.
- Mode detection runs on a 100 ms tick rather than every frame, in one pass
  rather than up to eleven closures per evaluation.
- The player ped is validated before any `isChar*`/`getCar*` opcode. Feeding one
  an invalid handle is a game crash, not a Lua error.
- Config is sanitised key by key, window position clamped to the current
  resolution, and a broken file reports and falls back instead of dying.
- Cursor, ImGui input capture and the player lock handed to `akacross.cursor`,
  which re-derives them per frame from the live set of open windows - so Escape,
  a self-closing window or an error mid-frame can no longer strand the cursor.
- Widget buffers allocated once instead of thirteen fresh cdata objects per
  rendered frame.
