# Changelog

## 0.5.9

autofps also runs in ReSAMP, the 64-bit game. On 32-bit it behaves as before.

- **One release for both games.** The 64-bit files are downloaded and repaired in ReSAMP, the 32-bit files in the normal game.
- **ReSAMP has no frame limits to patch**: the frame rate is uncapped while the in-game Frame Limiter option is off.
- **Built on shared runtime 1.5.0.**

## 0.5.8

autofps now updates from akacross's own server. It behaves as before.

- **Updates and repairs come from updates.akacross.com** instead of GitLab, which kept refusing players with rate limits. If that server is down, the same files come from this GitHub repository.
- **Built on shared runtime 1.4.0**, which brings that fallback to every akacross mod.
- **Manifest.** Every file is pinned to v0.5.8 and the runtime files to runtime v1.4.0, with hashes, so a modified or missing file is repaired from the release.

## 0.5.5

Shared-runtime catch-up: autofps stays out of the way of open.mp launcher 1.7's in-game server browser too.

- **Hidden while open.mp's in-game server browser (F9) is open, with open.mp launcher 1.7 too.** The launcher's updated client was not recognised, so autofps drew over the browser again. Without open.mp nothing changes.

## 0.5.4

Shared-runtime catch-up: autofps stays out of the way of open.mp's in-game server browser.

- **Hidden while open.mp's in-game server browser (F9) is open**, so nothing draws over it; it comes back when the browser closes. Without open.mp nothing changes.

## 0.5.3

Settings move to `config/autofps/`, an Interface tab, and labels that fit at any UI scale.

- A missing or damaged file is repaired from this version's own copy, never a newer one.
- Settings moved to `config/autofps/` (your old autofps.json is imported once).
- Settings save themselves two seconds after you stop changing them, and when the game closes.
- An Interface tab with the UI scale every akacross mod shares.
- A Menu key you can bind to open this window (unbound by default).
- **Updates are offered, never installed on their own**: Interface tab > Updates shows what an update would download, and `/afps update` installs it. Checking at startup is off by default.
- Menus and on-screen panels redraw only when something changes or you use them, which leaves more frames for the game; `/perf` shows what every akacross mod costs per frame.
- A key you have just bound no longer fires on the same press that bound it.
- Closing the game no longer releases graphics objects into a device that is shutting down (a crash on exit).
- At a large UI scale the labels are no longer cut off ("Swimmin", "Sniper sc"), and the window opens fully on screen instead of past its edge.

## 0.5.2

Shared-runtime catch-up. autofps behaves as before; the changes are in the akacross libraries it ships.

- **A log file and a `/afps log` command.** Everything the mod reports now also goes to `moonloader/logs/akacross.log` (one file shared by every akacross mod, rotated at 1 MB). `/afps log` shows what reaches chat and where the file is; `/afps log <off|error|warn|info|debug|trace>` changes it. moonloader.log keeps only warnings and errors.
- **Toasts from different mods share one stack** instead of drawing over each other, with redesigned cards (a repeated message shows a count instead of stacking copies). Toasts no longer leak ImGui windows over a long session.

## 0.5.1

**Shared runtime**

- Catches up with the current `akacross` runtime. This mod's own behaviour is
  unchanged.
- When a mod that ships the shared overlay host is installed (autobind, hud,
  fastmap, driving, vstorage or wanted), this menu and other mods' menus
  stack in a consistent order, and clicking either one brings it to the
  front. Without one, the menu draws exactly as before.
- Ships the versioned mimgui bundle (`lib/akacross/mimgui/`), with 1.72 as
  the default binding.

## 0.5.0

**Shared runtime**

- The menu now draws through the shared `akacross` runtime instead of this
  script's private copies. `handleWindowDragging`, `pushStyle`/`popStyle`,
  `drawHeaderCard`, `drawSectionHeading`, `vec4` and `abgr` are gone; the
  window registry (`akacross.window`), theme (`akacross.style`) and UI scale
  (`akacross.scale`) own them now, alongside the `akacross.cursor` this script
  already used.
- Net effect is 279 lines removed against 226 added: the same menu, drawn by
  code that is fixed once for every mod rather than once per mod. Escape
  closing the menu rather than opening GTA's pause screen is one of the
  behaviours that came with the registry.
- The archive now carries `lib/akacross/{deps,imgui_funcs,scale,style,window}.lua`.
  They are hard requirements of 0.5.0 - without them the script refuses to
  start rather than coming up without a menu.

## 0.4.0

- **Entry boost**: the frame cap is lifted while entering a vehicle, so the
  get-in animation does not run at the on-foot cap. It triggers on animation
  `09DE` rather than on the mode flip, which is what makes it fire at the
  start of the animation instead of after it.
- The vehicle get-in animation is capped as its own mode, separate from ON
  FOOT and from VEHICLES.
- The mode list is folded into two groups, **ON FOOT** and **VEHICLES**,
  rather than one flat list of six.
- The settings window sizes itself to its content instead of carrying a fixed
  height.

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
