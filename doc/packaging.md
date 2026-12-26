# Packaging
LoveDOS provides a built-in mechanism for packaging your game into an exe for
distribution. Simply pass `--pack` as the first argument to LoveDOS followed by
your game's directory and the name of the output exe file.

For example, to package the game in the directory `mygame` to an exe file named
`mygame.exe`, you would run the following:
```batch
love --pack mygame mygame.exe
```

This would result in the file `mygame.exe` -- *Make sure to include the `.exe`
at the end of the name so LoveDOS knows to pack the project into an executable.*

With any other extension only a tar archive of the game is written, eg.
`love --pack mygame mygame.tar`, which can be run with `love mygame.tar`.

You should also include `cwsdpmi.exe` with your game when distributing.


## A package with the demos
`dist.py` packs LoveDOS, `CWSDPMI.EXE` and the two demos into
`dist/lovedos.zip`, which only has to be unpacked on a DOS computer. Run it after
[building](building.md) LoveDOS:
```
DPMI=/path/to/CWSDPMI.EXE python3 dist.py
```
`cwsdpmi.doc` has to be in the same directory as `CWSDPMI.EXE`. Its license
requires telling users where to get the source code, which the package's
`README.TXT` does.
