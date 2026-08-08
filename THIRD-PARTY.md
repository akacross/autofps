# Bundled third-party components

This repository ships its dependencies so the release is a drop-in overlay of
your `moonloader/` folder. Auto FPS itself is GPL-3.0 (see [LICENSE](LICENSE));
the components below keep their own licenses and copyright holders.

| Path | Component | Upstream | License |
| --- | --- | --- | --- |
| `lib/mimgui/` | mimgui (Dear ImGui binding for MoonLoader), including `cimguidx9.dll` | [THE-FYP/mimgui](https://github.com/THE-FYP/mimgui) | MIT, (c) 2018 FYP |
| `lib/fAwesome5.lua` | Font Awesome 5 Free glyph-name table for Lua | [Font Awesome](https://fontawesome.com/) | MIT (the code) |
| `resource/fonts/fa-solid-900.ttf` | Font Awesome 5 Free Solid | [Font Awesome](https://fontawesome.com/) | SIL OFL 1.1 (font), CC BY 4.0 (icons) |
| `lib/akacross/cursor.lua` | Shared cursor / input / player-lock owner for akacross mimgui scripts | this author | GPL-3.0 |

`mimgui` in turn embeds [Dear ImGui](https://github.com/ocornut/imgui) (MIT,
(c) 2014-2024 Omar Cornut) inside `cimguidx9.dll`.

## Not bundled

These ship with MoonLoader itself and are deliberately left alone, because
overwriting them with a copy from one machine could downgrade or break an
otherwise working install:

- `lib/moonloader.lua` (the `VK_*` constants)
- `lib/encoding.lua`
- `lib/windows/message.lua`
- `memory`, `ffi`, `bit`

## If you already have mimgui

You almost certainly do. Skip `lib/mimgui/` when you extract, or extract it and
keep whichever copy is newer - Auto FPS uses nothing version-specific beyond
`PushStyleVarFloat` / `PushStyleVarVec2` and the standard `ImGuiCol_` /
`ImGuiStyleVar_` enums, all of which have been present since the binding's early
releases.
