# LoveDOS
A framework for making DOS games in Lua, in 2D and textured 3D. LoveDOS provides
an API based on a subset of the [LÖVE](https://love2d.org/) API.

![The feature demo](demo.gif) ![The Drowned Vault, a textured 3D dungeon](abyss.gif)

## Getting started
Download `lovedos.zip` from the
[releases page](https://github.com/SiENcE/lovedos/releases) and unpack it with
its directories on a DOS computer. It contains `love.exe`, `CWSDPMI.EXE` and the
two demos: type `DEMO` or `ABYSS` in the directory `LOVEDOS` to start them. To
build `love.exe` from source instead see [doc/building.md](doc/building.md).

`love.exe` needs a DPMI host. If you built it yourself, place `CWSDPMI.EXE` (from
[csdpmi7b.zip](https://www.delorie.com/pub/djgpp/current/v2misc/csdpmi7b.zip))
in the same directory. If you're not using DOS as your operating system then
[DOSBox](http://www.dosbox.com/) can be used to emulate a DOS computer.

When you run `love.exe` it will expect its first argument to be your game's
directory. The file `main.lua` will then be searched for and executed. If, for
example, your project was in a directory named `mygame` you would run the
following:
```batch
love mygame
```

A small example program which displays white text on a black background and
exits when the `escape` key is pressed is as follows:

```lua
function love.draw()
  love.graphics.print('Hello World!', 20, 20)
end

function love.keypressed(key)
  if key == "escape" then
    love.event.quit()
  end
end
```

The [demo](demo/main.lua) directory contains a tour of what LoveDOS can do --
shapes, images, text, audio, input, maths and files -- which can be run with
`love demo`. The [abyss](abyss/main.lua) directory contains a small dungeon in
the style of Ultima Underworld, which shows the 3D engine `love.graphics3d`: run
it with `love abyss`, or `love abyss --tour` for a flight through it. The
controls are listed in [abyss/README.md](abyss/README.md), and
[doc/engine3d.md](doc/engine3d.md) describes how the engine works.

The [doc/api.md](doc/api.md) file provides a reference and overview of all of
the built-in LoveDOS modules, functions and callbacks.

The [doc/packaging.md](doc/packaging.md) file provides instructions for
packaging your game for distribution.


### On Windows
Games made for LoveDOS, including the demos, can also be run with LÖVE 11.5 on
Windows, eg. `love love11 demo`; `run-demo-love.bat` and `run-abyss-love.bat`
start the two demos. See [love11/README.md](love11/README.md).


## System requirements
* A 386 or better with a math coprocessor (a 387, or the one built into the
  486DX and later): Lua uses floating point for all numbers and LoveDOS doesn't
  start without one. DJGPP's emulator `emu387.dxe` didn't help when tested in
  DOSBox-X and hasn't been tried on real hardware
* A DPMI host such as `CWSDPMI.EXE`
* VGA
* A Sound Blaster 16 (or compatible) for sound; LoveDOS runs without one
* Enough RAM for your game's assets: all memory is locked as the audio
  interrupt handler accesses it, so DPMI virtual memory (swapping) is not used


## Performance
The [bench](bench/main.lua) directory contains a benchmark which can be run
with `love bench`. Measured in DOSBox (`cycles=fixed 5500` with `cputype=386`
approximating a 386DX-30, `cycles=fixed 26000` with `cputype=486_slow`
approximating a 486DX2-66) it gives the following; real hardware with a slow
ISA VGA card will take longer for `present`, and a real 386 takes longer for
multiplications and floating point maths than DOSBox assumes.

Operation                               | 386DX-30 | 486DX2-66
----------------------------------------|----------|----------
Audio mixing, 1 source (22kHz)          | 17% CPU  | 3.6% CPU
Audio mixing, 4 sources (22kHz)         | 41% CPU  | 8.7% CPU
Audio mixing, 4 sources (44kHz stereo or pitched) | 81-88% CPU | 17-19% CPU
Audio mixing, 3 sources (44kHz mono)    | 77% CPU  | 16% CPU
Audio mixing, 4 sources (44kHz mono)    | overloaded | 21% CPU
Tracker music, 4 channel MOD (render + mix) | 60% CPU | 14% CPU
Tracker music, 8 channel MOD (render + mix) | 95% CPU | 22% CPU
`love.graphics.clear()`                 | 3.0ms    | 0.63ms
`love.graphics.present()`               | 3.0ms    | 0.63ms
`draw()` 16x16 image                    | 0.41ms   | 0.09ms
`draw()` 16x16 image, scaled x2         | 2.9ms    | 0.61ms
`draw()` 16x16 image, rotated           | 2.4ms    | 0.50ms
`draw()` 100 16x16 images, one by one   | 55ms     | 12ms
SpriteBatch of 100 16x16 sprites        | 27ms     | 5.7ms
`print()` 43 characters                 | 4.1ms    | 0.87ms
Text object, 43 characters              | 1.5ms    | 0.32ms
`printf()` 176 characters, wrapped      | 17ms     | 3.6ms
`Source:setPosition()`                  | 0.22ms   | 0.05ms
3D view of the abyss demo, 320x160      | 378ms    | 79ms
3D view of the abyss demo, 320x160, low detail | 206ms | 43ms

Some tips for keeping games fast on slow machines:
* Use 22050Hz sound files and avoid `Source:setPitch()` where possible: sources
  with any other sample rate (including lower ones such as 11025Hz) or a pitch
  need interpolation, which roughly doubles their mixing cost. When no source
  is playing mixing costs almost nothing (about 1% on a 386).
* Positional audio is calculated when a source or the listener changes, not
  while mixing, so positioned sources cost no more to play than others with a
  changed volume. Sources at full volume without a position are the cheapest
  (4 sources take 40% instead of 48% CPU on a 386).
* Rotated and scaled drawing maps every pixel individually and is 6-7 times
  slower than normal drawing; mirroring with a scale of `-1` is fast.
* Text is expensive: use `love.graphics.newText()` for text which doesn't
  change every frame; drawing a Text object is 2.5 times faster than printing.
* Draw tile maps and many sprites of the same image with a SpriteBatch, which
  halves the time compared to separate `draw()` calls on a 386.
* Use 22050Hz audio and `"stream"` sources for long music: files of 256KB or
  more are streamed from disk instead of being loaded into memory.
* Tracker music (`.mod`, `.s3m`, `.xm`) is small but rendered while it plays,
  which costs CPU time for every channel of the module: on a 486 it is
  cheap, on a 386 keep to 4 channel MODs and simple scenes. A short module
  can instead be rendered in advance with `love.sound.newSoundData()`
  (about 5MB per minute), which makes it as cheap to play as a sound.
* Draw many pixels with a single `love.graphics.points()` call rather than
  many `love.graphics.point()` calls.
* The 3D engine is meant for a fast 486 or better. See
  [doc/engine3d.md](doc/engine3d.md#speed) for what makes it slow.
* `love.graphics.setScissor()` makes clipped drawing cheaper, not more
  expensive.


## Building
Instructions for building the project from source can be found in the
[doc/building.md](doc/building.md) file.


## License
This library is free software; you can redistribute it and/or modify it under
the terms of the MIT license. See [LICENSE](LICENSE) for details.

LoveDOS includes Lua (MIT license). The full license for Lua can be found at
the bottom of the [src/lib/lua/lua.h](src/lib/lua/lua.h) file.

LoveDOS includes IBXM by Martin Cameron (BSD 3-clause license) to play
tracker music. Its license can be found in the
[src/lib/ibxm/LICENSE](src/lib/ibxm/LICENSE) file.
