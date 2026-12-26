#!/usr/bin/env python3
"""Packs LoveDOS, CWSDPMI and the two demos into dist/lovedos.zip, which only
has to be unpacked on a DOS computer. Run build.py first.

usage: DPMI=/path/to/CWSDPMI.EXE python3 dist.py

EXE selects the LoveDOS executable (default: bin/love.exe).
"""
import os, re, sys, zipfile

ROOT = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(ROOT, "dist", "lovedos.zip")
TOP = "LOVEDOS/"

# What a player doesn't need: the README links to files which aren't included
SKIP = ("abyss/tools/", "abyss/README.md")

README = """\
LoveDOS
=======
A framework for making DOS games in Lua, in 2D and textured 3D, with an API
based on LOVE (https://love2d.org). This package has everything needed to try
it: unpack it with its directories, go to the directory LOVEDOS and type

  DEMO            a tour of what LoveDOS can do
  ABYSS           "The Drowned Vault", a small 3D dungeon
  ABYSS --tour    a flight through the dungeon


What you need
-------------
* A 386 or better with a math coprocessor; the dungeon is meant for a fast 486
* VGA
* 4 MB of memory; 8 MB are recommended
* For sound a Sound Blaster 16 and the variable BLASTER, for example
  SET BLASTER=A220 I7 D1 H5 T6
* A mouse driver if you want to use the mouse

It also runs in DOSBox. Loading the dungeon takes some seconds on a 486 and
about half a minute on a 386.


Controls of the demo
--------------------
Left, right       Previous and next page
Escape            Quit
The other keys are shown at the bottom of each page.


Controls of the dungeon
-----------------------
W, A, S, D        Move
Arrow keys        Move forward and back, turn
Mouse             Look around
Page up, down     Look up and down; Home looks straight ahead
E, Enter, button  Use, take or hit what is in the middle
Space             Jump
Left shift        Walk slowly
Tab, M            Map
F                 View in full size
T                 Torch on and off
I                 Invert the mouse's vertical direction
1                 Detail: auto, low or high (low is faster)
2                 Smooth or square texture pixels
3                 Show the frame rate
Escape            Close the map, quit


Your own games
--------------
Put a file MAIN.LUA into a directory, for example MYGAME, and type

  LOVE MYGAME

The source code and the documentation are at
https://github.com/SiENcE/lovedos


Licenses
--------
See LICENSE.TXT for LoveDOS and the libraries it contains.

CWSDPMI.EXE is Copyright (C) 1995-2010 Charles W Sandmann and comes with
ABSOLUTELY NO WARRANTY; see CWSDPMI.DOC. It isn't modified. You have the right
to receive its source code and updates, which are available at
https://www.delorie.com/pub/djgpp/current/v2misc/ (csdpmi7s.zip is the source,
csdpmi7b.zip the program).
"""


def read(*path):
  with open(os.path.join(*path), "rb") as f:
    return f.read()


def text(data):
  # DOS editors need CRLF
  if not isinstance(data, bytes):
    data = data.encode("ascii")
  return data.replace(b"\r\n", b"\n").replace(b"\n", b"\r\n")


def licenses():
  lua = read(ROOT, "src/lib/lua/lua.h").decode("latin1").replace("\r\n", "\n")
  lua = re.search(r"\* (Copyright \(C\) 1994.*?)\n\*{10}", lua, re.S).group(1)
  lua = re.sub(r"^\* ?", "", lua, flags=re.M)
  parts = [
    ("LoveDOS, and cmixer, microtar and dmt by rxi", read(ROOT, "LICENSE").decode()),
    ("Lua", lua),
    ("IBXM", read(ROOT, "src/lib/ibxm/LICENSE").decode()),
    ("stb_image, stb_image_write and stb_truetype",
     "By Sean Barrett and others, public domain: http://nothings.org/stb"),
  ]
  return "\n\n".join("%s\n%s\n%s" % (name, "=" * len(name),
    body.replace("\r\n", "\n").strip()) for name, body in parts) + "\n"


def main():
  dpmi = os.environ.get("DPMI")
  exe = os.environ.get("EXE", os.path.join(ROOT, "bin", "love.exe"))
  if not dpmi:
    sys.exit("set DPMI to the path of CWSDPMI.EXE")

  files = {
    "LOVE.EXE": read(exe),
    "CWSDPMI.EXE": read(dpmi),
    "CWSDPMI.DOC": text(read(os.path.dirname(dpmi), "cwsdpmi.doc")),
    "README.TXT": text(README),
    "LICENSE.TXT": text(licenses()),
    "DEMO.BAT": text("@echo off\nlove demo %1 %2 %3\n"),
    "ABYSS.BAT": text("@echo off\nlove abyss %1 %2 %3\n"),
  }
  for game in ("demo", "abyss"):
    for path, _, names in os.walk(os.path.join(ROOT, game)):
      for name in names:
        full = os.path.join(path, name)
        rel = os.path.relpath(full, ROOT).replace(os.sep, "/")
        if not rel.startswith(SKIP):
          data = read(full)
          files[rel.upper()] = text(data) if name.endswith(".lua") else data

  os.makedirs(os.path.dirname(OUT), exist_ok=True)
  with zipfile.ZipFile(OUT, "w", zipfile.ZIP_DEFLATED) as z:
    for name in sorted(files):
      for part in name.split("/"):
        if not re.match(r"[A-Z0-9_-]{1,8}(\.[A-Z0-9]{1,3})?$", part):
          sys.exit("not a DOS file name: " + name)
      z.writestr(TOP + name, files[name], zipfile.ZIP_DEFLATED)
  print("%s: %d files, %d KB" % (OUT, len(files), os.path.getsize(OUT) // 1024))


if __name__ == "__main__":
  main()
