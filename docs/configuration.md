# Configuration

Settings live in `moonloader/config/autofps.json`. You do not have to touch it -
everything in it is editable from `/afps` - but it is plain JSON if you would
rather.

## When it is written

- when the settings window closes (including via the titlebar X or Escape)
- when the script unloads or the game quits
- when you press **Reset**

It is deliberately *not* written on every slider drag, and it is never written
before the file has been read once. Unloading before startup got that far would
otherwise stamp defaults over a good file on disk.

## Shape

```json
{
  "settings": {
    "enable": true,
    "maxFPS": 500,
    "lowCpu": true
  },
  "window": {
    "pos": { "x": 640, "y": 400 }
  },
  "limits": {
    "ped":       100,
    "pedint":    120,
    "veh":        70,
    "boat":       60,
    "moto":       60,
    "bike":       60,
    "swim":       25,
    "heli":      100,
    "plane":     100,
    "snipergun":  94,
    "spraygun":   30
  }
}
```

### `settings`

| Key | Type | Default | Meaning |
| --- | --- | --- | --- |
| `enable` | bool | `true` | Master switch. `false` means no cap is ever applied. |
| `maxFPS` | int | `500` | The **Uncapped above** threshold. Any limit above it means "no limit", and it is the top of every slider. Clamped to 5..800. |
| `lowCpu` | bool | `true` | `true` sleeps most of each capped frame; `false` busy-waits the whole interval. |

### `window.pos`

Where the window sits, as the centre point (the window's pivot is 0.5, 0.5).
Clamped to the *current* screen resolution on load - a config written at
2560x1440 used to park the window off-screen at 1280x720 with no way to drag it
back.

### `limits`

One cap per mode, in FPS. Clamped to 5..`maxFPS + 1`; the extra `+1` is the
"no limit" position the sliders use.

| Key | Mode | When it applies |
| --- | --- | --- |
| `ped` | Exterior | on foot, `getActiveInterior() == 0` |
| `pedint` | Interior | on foot, in any interior |
| `snipergun` | Sniper scope | on foot, current weapon is 34 |
| `spraygun` | Spray can | on foot, current weapon is 41 |
| `veh` | Car | in any car |
| `moto` | Motorcycle | on a bike whose model is in the moto list |
| `bike` | Bicycle | on a bike whose model is in the bicycle list |
| `heli` | Helicopter | in any heli |
| `plane` | Plane | in any plane |
| `boat` | Boat | in any boat |
| `swim` | Swimming | swimming |

Detection runs in that order, cheapest disqualifying test first, on a 100 ms
tick. Two-wheelers in neither model list (Pizzaboy, Quad) fall through to `veh`.

Model lists:

- moto: `461 462 463 468 521 522 523 581 586`
- bicycle: `481 509 510`

## When the mode cannot be read

The pause menu, no player ped, or an unrecognised state all hold the **last
known** mode rather than yanking the cap away mid-game. Every `isChar*`/`getCar*`
opcode takes a handle, and feeding one an invalid handle is a game crash rather
than a Lua error, so the ped is validated (`isPlayerPlaying`, `doesCharExist`)
before any of them run.

## When the file is broken

Every failure is reported once in chat and on the console, and the script starts
from defaults rather than dying:

| Condition | Reported as |
| --- | --- |
| file missing | `could not open file` |
| file empty or whitespace | `file is empty` |
| not valid JSON | `invalid JSON: <reason>` |
| JSON root is not an object | `JSON root is not an object` |
| object has no keys | `JSON object is empty` |

A file that parses but has the wrong shape is not rejected - it is *sanitised*.
Every key is validated independently against the defaults, so a config with one
bad value keeps the rest of your settings:

- a missing or non-table `settings` / `limits` / `window` falls back wholesale
- a non-numeric or out-of-range number falls back to that key's default, clamped
- `enable` / `lowCpu` are coerced to real booleans
- unknown keys are dropped on the next write

## Resetting

**Reset** in the window restores every cap and setting to its default and saves
immediately. The window keeps its position on purpose: `SetNextWindowPos` only
re-asserts while dragging, so resetting the stored position would leave the
config and the window you are looking at disagreeing until the next drag.

To start completely fresh, close the game and delete
`moonloader/config/autofps.json`.
