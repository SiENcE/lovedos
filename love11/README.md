# love11

Runs games made for LoveDOS on Windows with [LÖVE](https://love2d.org) 11.5.
The games aren't changed: everything LoveDOS has and LÖVE hasn't is rebuilt in
Lua, including the 256 color software renderer and `love.graphics3d`.

```
love love11 demo
love love11 abyss
love love11 --aspect abyss --tour
```

or `love11\run.bat demo`, which finds LÖVE by itself. `run-demo-love.bat` and
`run-abyss-love.bat` in the main directory start the two demos. `--aspect` shows the
picture in 4:3 like a VGA monitor, on which pixels are 1.2 times as high as
wide. Alt+Enter switches to the full screen. Files are saved in
`%APPDATA%\LOVE\<identity>`.

The directory uses the files in `src/embed`, so it has to stay next to `src`.

## How it works

LoveDOS draws into a buffer of 320x200 palette indices. So does love11, in Lua
with LuaJIT's FFI; LÖVE only shows the finished picture. This gives the same
pixels, and blend modes such as `and` and `or` work, which GPUs don't have.

File                    | Ported from
------------------------|--------------------------------------------
`lovedos/palette.lua`   | `src/palette.c`
`lovedos/blit.lua`      | `src/image.c`
`lovedos/font.lua`      | `src/font.c`
`lovedos/graphics.lua`  | `src/modules/l_graphics.c` and its objects
`lovedos/world3d.lua`   | `src/world3d.c`
`lovedos/render3d.lua`, `lovedos/textures3d.lua` | `src/render3d.c`
`lovedos/graphics3d.lua`| `src/modules/l_graphics3d.c`
`lovedos/modules.lua`   | mouse, keyboard, events, audio and the rest

Changes to these C files have to be made here, too.

## Differences

- Sound, tracker music, files, threads and random numbers are LÖVE's own.
  Music is played by another library than in LoveDOS and sounds a bit
  different. Not available are `Decoder:tell()` and mounting `.tar` files.
- `love.math.noise()` with two arguments gives LoveDOS' values. LÖVE 11.5's
  are further from 0.5 by a factor of 45.23 / 40.
- VSync is on unless the game's `conf.lua` turns it off.
- Lua is LuaJIT (5.1) instead of 5.2. `bit32`, `table.pack()` and
  `table.unpack()` are added.

## Comparing it with LoveDOS

`compare/run.sh` plays the same scenes of the demo and the abyss in DOSBox and
with love11, and compares the pictures. It runs in WSL and needs Python with
Pillow, see the top of the file. The demo has to be the same in every pixel. In
the 3D view up to 0.5% may differ, as the 387 calculates with 80 bits: a ray of
light which exactly touches a corner may pass on one side and not on the other.
