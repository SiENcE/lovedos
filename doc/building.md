# Building LoveDOS
There are no precompiled binaries of this version yet; the
[releases page](https://github.com/rxi/lovedos/releases) of the original
project only provides version 0.2.1 from 2017.


## Requirements
LoveDOS depends on the following being installed before building:
* **[Python](https://www.python.org/)** 3 (or 2.7) is required by build.py, the
  build script
* **[DJGPP cross compiler](https://github.com/andrewwutw/build-djgpp)** 
  is required to compile the source files


## Building
To compile you should clone the git repository or
[download the .zip](https://github.com/SiENcE/lovedos/archive/master.zip) of it.

By default build.py runs DJGPP's gcc as `i586-pc-msdosdjgpp-gcc`, which has to
be in the `PATH`:
```
python3 build.py
```
If yours has another name or isn't in the `PATH`, set the environment variable
`DJGPP_CC` to the command:
```
DJGPP_CC=/path/to/i586-pc-msdosdjgpp-gcc python3 build.py
```
The script will output the following line when it starts:
```
compiling...
```
Within a minute the script should finish and display the following line:
```
done
```
There should now be a file named "love.exe" in the "bin/" directory.
