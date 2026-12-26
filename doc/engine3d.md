# The 3D engine

`love.graphics3d` is a software renderer for worlds in the style of Ultima
Underworld (Blue Sky Productions, 1992). This describes what the original
engine did, what this one does differently and how it works. The functions are
listed in [api.md](api.md#lovegraphics3d).


## The original

Ultima Underworld came out before Wolfenstein 3D and did much more: slopes,
different heights, looking up and down, swimming and jumping. What is known
about its renderer:

* The map has 64x64 tiles: solid, open, 4 diagonals and 4 slopes, with 16
  floor heights and a fixed ceiling height. A level uses up to 48 wall and 10
  floor textures. [[1]]
* A grid around the player is searched for visible tiles, starting at the eye
  and limited by two edges moving outwards. Objects are sorted within their
  tile. [[2]]
* The 3D view has 172x112 of the screen's 320x200 pixels. [[3]]
* Textures are mapped affinely, ie. without considering the depth, which
  distorts them visibly. Chris Green, who wrote the texture mapper, said he
  "effectively threw away the Z coordinate". [[4]]
* Light is a table with 16 levels, chosen by the distance to the player. Further
  away, smaller copies of the textures and then single colors are used. [[1]]
  [[2]]

Later engines of the same developers improved on this. Thief used portals and
corrected the perspective every 8 pixels. [[5]]


## What is different here

Ultima Underworld                          | love.graphics3d
-------------------------------------------|--------------------------------------
Affine textures, which swim and bend       | Perspective correct; approximated only where the error is below 3/4 of a texel
172x112 pixels                             | Any size up to 320x200, with an optional half resolution
Textures become flat colors in the distance | 4 sizes of each texture (mipmaps) at any distance
A limited view distance                    | Everything visible is drawn; fog is optional
Light by distance only                     | Baked lights with shadows, 8 moving lights, a torch and fog, interpolated and dithered to 32 levels
A wall's texture belongs to the tile in front of it | Each wall and step of each cell has its own texture; pictures and switches can be put anywhere
Fixed ceiling height, 16 floor heights     | Any height for each corner of floors and ceilings
Objects are sometimes visible through walls | Objects are cut exactly at the walls, without a depth buffer
Large pixels close to walls                | Texture coordinates are dithered, similar to bilinear filtering

The left column is based on [[1]], [[2]], [[3]] and [[4]].

Not everything is better: there are no floors above each other (bridges are
models), the camera doesn't roll, and textures always have 64 pixels per unit
on the map. It is also made for a faster computer than the original: see below.


## How it works

The code is in [render3d.c](../src/render3d.c) (drawing) and
[world3d.c](../src/world3d.c) (map, light, movement, rays).

**Visibility.** Starting at the camera's cell, cells are visited through the
openings between them, in the order of their Manhattan distance. A line of
sight gets one step further away with every cell it enters, so this order is
always front to back and nothing has to be sorted. Each cell has a window, the
part of the screen in which it can be visible: the opening's bounds within the
window of the cell before. Closed doors end the search, so rooms behind them
cost nothing.

**No overdraw.** For each row of the screen there is a list of spans which are
still empty. A polygon only draws into these and removes what it covered. Every
pixel of the map is calculated once, and once no spans are left the search is
over.

**Objects, water and see-through doors.** When their cell is reached, the spans
still open are exactly the pixels at which nothing is in front of them. These
are saved, and used to draw the objects from back to front after the map. This
replaces a depth buffer, which would cost time for every pixel.

**Perspective.** The depth is the same along a row for floors, ceilings and
sprites, as the camera doesn't roll: one division per row is exact. For walls
and slopes the bend of the texture within the span is estimated with a single
division in its middle. Below 3/4 of a texel the span is drawn linearly,
otherwise the exact position is calculated every 16, 32 or 64 pixels.

**The inner loop** is written in assembly for the 386 and takes 11 to 12
instructions per pixel including light. Texture rows are 256 bytes apart, so
that the position of a texel is made by moving bytes instead of multiplying.
Texture coordinates, light and both dither patterns are added in two
instructions: dithering in x is done by alternating between two step sizes, and
in y by the start value, so it is free.

**Light.** `bakeLights()` calculates the light at each corner of floors and
ceilings, with rays to the lights for shadows. Moving lights are spread through
open cells in each frame. The light is interpolated over a surface and used as
row of a table which has the closest palette color for each color and level.
Level 24 of 32 is the original color, so there is room for overbright light.


## Speed

Measured with `love abyss --bench`, which draws 24 pictures from a tour
through the demo, in DOSBox 0.74-3 with the same settings as in the
[README](../README.md#performance). The results are in `save/abyss/abyss.txt`:

View                          | 386DX-30 | 486DX2-66 | 486DX2-66, slowest picture
------------------------------|----------|-----------|-----------
320x200                       | 440ms    | 92ms      | 158ms
320x160 (the demo's default)  | 378ms    | 79ms      | 134ms
172x112 (Ultima Underworld's) | 221ms    | 46ms      | 81ms
320x160, `"low"` detail       | 206ms    | 43ms      | 71ms

Loading the demo takes 30 seconds with the 386 settings and 6 seconds with those of
the 486, mostly for images, smaller textures, color tables and light.

DOSBox counts one cycle for every instruction. Real computers take longer for
multiplications, divisions, floating point maths (particularly the 387) and
memory which isn't in the cache, so these numbers are only good for comparisons.
The engine hasn't been run on real hardware yet.

Tips:
* Build maps with corners and doors. What costs time is how much of the map can
  be seen at once; the size of the map doesn't matter.
* Slopes and walls seen at an angle cost more than flat floors, and rooms with
  the same light everywhere less than others.
* Use a smaller view or low detail while the camera moves. The demo's "auto"
  detail does this if a picture takes longer than 0.11 seconds.


## Sources

1. [Underworld Adventures: file formats][1]
2. [Underworld Exhumed: notes on the disassembled 3D code][2]
3. [Technical Differences in Ultima Underworld on the PSX][3], The Codex of
   Ultima Wisdom
4. [Life Off the Grid, Part 1: Making Ultima Underworld][4], The Digital
   Antiquarian
5. [The 'Dark Engine' rendering of Thief][5], Sean Barrett

[1]: https://raw.githubusercontent.com/vividos/UnderworldAdventures/refs/heads/main/uwadv/docs/uw-formats.txt
[2]: https://raw.githubusercontent.com/abedegno/underworld-exhumed/main/uw1/docs/subsystems/3d.md
[3]: https://wiki.ultimacodex.com/wiki/Technical_Differences_in_Ultima_Underworld_on_the_PSX
[4]: https://www.filfre.net/2019/01/life-off-the-grid-part-1-making-ultima-underworld/
[5]: https://nothings.org/gamedev/thief_rendering.html
