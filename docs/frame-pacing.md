# Frame pacing: what Auto FPS patches, and why

A frame limiter cannot pace anything the game is already pacing. Three separate
throttles sit between you and a frame, in two different binaries, and Auto FPS
has to deal with all three before its own limiter means anything.

All offsets below are from `0.3.DL R1` (`samp.dll` md5 `449e4f98…`). The
relative offsets inside the frame limiter function are byte-identical on
`0.3.7 R1`, `0.3.7 R3-1` and `0.3.7 R5`; the function's own address is not, and
is resolved by signature at runtime.

---

## 1. SA-MP's frame limiter (`samp.dll+0xA1A30`)

SA-MP calls this once per frame. It has two arms, chosen on whether its "last
recalculation" static is still zero:

```
+0x00  51 56 57 8B F9      push ecx/esi/edi; mov edi, ecx
+0x05  E8 <rel32>          call GetTickCount            ; esi = now
+0x0C  A1 <lastRecalc>     mov eax, ds:lastRecalcTick
+0x11  85 C0               test eax, eax
+0x13  75 2C               jne +0x41                    ; -> measure arm

  -- init arm: stock code reaches this once, on the first call --
+0x15  B8 00 00 80 3F      mov eax, 1.0f
+0x1A  A3 5C CB B7 00      mov ds:0xB7CB5C, eax         ; CTimer::ms_fTimeStep
+0x1F  A3 58 CB B7 00      mov ds:0xB7CB58, eax         ; ms_fTimeStepNonClipped
+0x24  C7 05 <samp>, 3.0f
+0x2E  ... stamp the tick statics, ret                  ; returns WITHOUT sleeping

  -- measure arm --
+0x41  frame counter++; every 250 ms:
         fps = frames * 4 - 4
         fdivr 50.0f                                    ; timestep = 50 / fps
         fstp ds:0xB7CB5C                               ; overwrites GTA's timestep
         fst  ds:0xB7CB58
       then one of three throttles:
+0x120   menu / idle arm     Sleep(21 - elapsed)        ; ~47 fps floor
+0x15D   fpslimit arm        Sleep(1000/fpslimit - elapsed - 1)
+0x182   default arm         Sleep(10 - elapsed)        ; the ~100 fps cap
```

### Why "NOP the three sleeps" is the wrong patch

That is what every circulated FPS-unlock snippet does, and it works in the sense
that the frame rate goes up. But the measure arm keeps running, and it keeps
writing `50 / fps` over `CTimer::ms_fTimeStep` every 250 ms.

That value is derived from `frames * 4 - 4` over a window SA-MP no longer
controls, and it is then held constant across the whole next window while the
real frame times are unbounded. Uncapped frame rate *plus* SA-MP's own timestep
laid on top of GTA's is what makes strafing run at the wrong speed at high FPS.

This is not a new observation. The hook in `crashes.asi` that does it properly
is literally named `FPSStrafeHook`.

There is a second reason it is wrong here specifically: Auto FPS decides the
frame rate. Letting SA-MP keep deriving a timestep from a frame count it does
not own is exactly backwards.

### What Auto FPS does instead

A 1:1 port of `crashes.asi` (`crashes/quickload.cpp`, `disableFPSLock` +
`FPSStrafeHook`). Four writes:

**1. A 7-byte jmp at `+0x0C`** into a hand-assembled dispatch stub in a fresh
RWX page:

```
80 3D 94 67 BA 00 00    cmp byte ptr ds:0xBA6794, 0     ; the in-game Frame Limiter option
75 05                   jne +5
E9 <rel32>              jmp <fn+0x15>                   ; option OFF -> init arm, uncapped
E9 <rel32>              jmp <fn+0x11>                   ; option ON  -> stock measure arm
```

With the option off, the init arm runs *every* frame: no frame counting, no FPS
measurement, no timestep write, and it returns before reaching any of the three
sleeps. With the option on, SA-MP behaves exactly as it always did.

There is a subtlety worth knowing before touching this. The 7-byte jmp is
`E9 <rel32>` plus two NOPs, so it covers `+0x0C..+0x12` - and `+0x11` is
`85 C0`, the very `test eax, eax` being jumped back to. It is NOPs by the time
anything lands there. What actually drives the `jne` at `+0x13` is the flags
left by the stub's own `cmp`: the "on" path is only taken when the setting byte
is non-zero, so ZF is clear, so the jne is taken and control reaches the measure
arm. `crashes.asi` works the same way (its `popad` does not restore EFLAGS
either). **The stub's compare is load-bearing.**

**2. NOP the `ms_fTimeStep` store at `+0x1A`**, so even the init arm leaves
GTA's own per-frame timestep alone. `ms_fTimeStepNonClipped` at `+0x1F` is left
writing `1.0f`, which is what `crashes.asi` leaves too.

**3. Disable the `+0x182` sleep.** `crashes.asi` writes `00` at `+0x182` and
`90` at `+0x184`, which does not decode to anything sane - it gets away with it
because that arm is only reachable when the Frame Limiter option is off, and the
hook has already returned by then. Auto FPS NOPs the whole
`push edx; call [Sleep]` pair instead: same effect, and nothing decodable left
behind if the hook is ever removed. `crashes.asi`'s exact bytes are still
recognised, so an install where it got there first is reported rather than
fought over.

**4. `push 1` -> `push 0`** in SA-MP's Sleep stub - see below.

---

## 2. SA-MP's Sleep stub inside GTA's limiter (`samp.dll+0xA2200`)

A fourth throttle, and one that sits roughly `0x7D8` bytes past the function
above, so nothing that scans that function was ever going to find it.

GTA's own frame limiter lives at `gta_sa.exe+0x53E920` and is a busy-wait:

```
0x53E930  E8 <rel32>   call 0x561A80    ; elapsed ms   <- SA-MP overwrites this call
          ...
0x53E94A  83 F8 0E     cmp eax, 0xE     ; 14 ms
0x53E94D  72 E1        jb  0x53E930     ; spin
          ...
0x53E963  A3 A8 2C B7  mov ds:0xB72CA8, eax
0x53E968  E8 <rel32>   call 0x561B10    ; CTimer::Update
```

SA-MP rewrites that `call` into a call to its own stub, which turns GTA's busy
wait into a sleeping one:

```
6A 01                   push 1
FF 15 <slot>            call ds:[Sleep]
BA 80 1A 56 00          mov edx, 0x561A80
FF E2                   jmp edx
```

Auto FPS writes `0` over the `push` operand, making it `Sleep(0)`.

---

## 3. GTA's 14 ms frame delay (`gta_sa.exe+0x53E94C`)

The `0E` operand of the `cmp eax, 0xE` above. Writing `0` makes it
`cmp eax, 0`, so the `jb` is never taken and the loop falls straight through to
`CTimer::Update`. MTA's comment for the same write is "Remove 14ms wait (Was
done every other frame for some reason)".

This is the *delay*, not the *option*. GTA's in-game Frame Limiter setting
(`0xBA6794`) is what the dispatch stub above reads, and it is untouched.

SilentPatch reworks this same area, so the bytes are checked rather than
assumed: if `0x53E94A` does not read `83 F8 0E` and `0x53E94D` does not read
`72 E1`, nothing is written and the reason is logged.

---

## Resolving the targets

Two symbols have to be found in `samp.dll` at runtime: the frame limiter
function and the Sleep stub. Auto FPS scans for them itself and falls back to a
per-build offset table.

| build | FrameLimiter | FrameSleepStub (imm8) |
| --- | --- | --- |
| `0.3.7 R1` | `0x9D170` | `0x9D8F1` |
| `0.3.7 R3-1` | `0xA14E0` | `0xA1CB1` |
| `0.3.7 R5` | `0xA1C10` | `0xA23E1` |
| `0.3.DL R1` | `0xA1A30` | `0xA2201` |

The signatures are deliberately **patch-tolerant**:

```
51 56 57 8B F9 E8 ?? ?? ?? ?? 8B F0 ?? x9 B8 00 00 80 3F ?? x5 A3 58 CB B7 00
6A ?? FF 15 ?? ?? ?? ?? BA 80 1A 56 00 FF E2
```

Every byte that any of the four writes touches is wildcarded. This matters
because `crashes.asi` patches before MoonLoader is even loaded: a signature that
covered `+0x0C..+0x14` or `+0x1A..+0x1E` would already be looking at NOPs and
would miss, silently falling through to the offset table. Both patterns match a
stock `samp.dll` and an already-patched one identically, and both are exactly
one match in `.text` on all four builds.

Scanning is restricted to `.text`. `0.3.7 R1` and `R2` ship packed and carry
three extra executable `.poopN` sections; only `.poop2` is
`IMAGE_SCN_MEM_DISCARDABLE`, so a "scan every non-discardable code section" rule
walks `.poop0` and `.poop1` too - about a megabyte of packer data that is
mutated code at runtime, and it produces a second, bogus match. Two matches is
treated as failure, not "take the first": an ambiguous signature means the
assumption the patterns rest on no longer holds, and the offset table is the
safer answer.

Cost is about 0.7 ms per symbol on the largest build, once, at startup.

---

## Coexistence

`crashes.asi` does all of the SA-MP half itself when `crashes.cfg` has
`fpslimit 1`, and it loads long before MoonLoader. Auto FPS checks for a `jmp`
already sitting at `+0x0C`; if one is there it reports the target and touches
nothing. Writing a second jmp over the first would send the existing stub into
orphaned bytes.

Either script produces the same result, so there is no need to turn one off.

## Reverting

Nothing here is written to disk - every patch is applied to the running
process's memory. Restarting the game undoes all of it.
