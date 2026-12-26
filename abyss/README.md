# The Drowned Vault
A small dungeon in the style of Ultima Underworld, which shows what
[love.graphics3d](../doc/api.md#lovegraphics3d) can do. How the engine works is
described in [doc/engine3d.md](../doc/engine3d.md).

```
love abyss            play
love abyss --tour     fly through the level
love abyss --bench    measure the speed; writes save/abyss/abyss.txt and exits
```


## Controls

Key                      | Function
-------------------------|------------------------------------------
W, A, S, D               | Move
Arrow keys               | Move forward and back, turn
Mouse                    | Look around
Page up, page down, Home | Look up, down and straight ahead
Mouse button, E, Enter   | Use, take or hit what is in the middle
Space                    | Jump
Left shift               | Walk slowly
Tab, M                   | Map
F                        | View in full size, without the panel
T                        | Torch on and off
I                        | Invert the mouse's vertical direction
1                        | Detail: auto, low or high
2                        | Smooth or square texture pixels
3                        | Show the frame rate
F12                      | Save a screenshot
Escape                   | Close the map, quit

With "auto" detail a slow computer draws a coarser picture while the view moves.


## Running it on Windows
The easiest way is [LÖVE](https://love2d.org) 11.5: `run-abyss-love.bat` in the
main directory starts the demo with it, and `run-abyss-love --tour` the flight
through the level. See [love11/README.md](../love11/README.md).

`run-abyss.bat` starts the DOS version in a DOSBox installed in WSL. It expects
the WSL distribution and directories named at its top.

Click into the window to capture the mouse, and press Ctrl+F10 or switch to
another window to release it. WSLg, which shows the windows of WSL, can't
[lock the mouse](https://github.com/microsoft/wslg/issues/376), so the script
[tools/wslmouse.ps1](../tools/wslmouse.ps1) does this. It is started
automatically and needs Python 3 and the library libXtst (package `libxtst6` on
Ubuntu) in WSL.

With DOSBox installed on Windows neither is needed: its option `autolock=true`
is enough.


## Files
* `main.lua`: player, goblins, panel, map, tour and benchmark
* `level.lua`: the map with its lights and objects
* `assets.lua`: loads textures, meshes and sounds
* `tools/`: the Python scripts which made the images and sounds in `gfx/` and
  `snd/`
