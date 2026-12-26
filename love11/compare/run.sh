#!/bin/bash
# Plays the same scenes of the demo and the abyss in DOSBox and with love11 on
# Windows, and compares the pictures pixel by pixel. Runs in WSL.
#
# usage: love11/compare/run.sh [scene ...]
#        (demo tour1 tour2 tour3 walk; default: all, at the same time)
#
# DPMI is the path of CWSDPMI.EXE, LOVE the one of LÖVE 11.5's love.exe, EXE
# the one of LoveDOS and LOVE11 the love11 directory as Windows path (default:
# this one). Pictures which differ are saved in $OUT, DOS on the left.
set -u
cd "$(dirname "$0")/../.."
REPO=$(pwd)
export REPO EXE=${EXE:-$REPO/bin/love.exe} DOSBOX=${DOSBOX:-dosbox}
export DPMI=${DPMI:?set DPMI to the path of CWSDPMI.EXE}
export LOVE=${LOVE:-/mnt/c/Program Files/love-11.5-win64/love.exe}
export LOVE11=${LOVE11:-$(wslpath -w "$REPO/love11")}
export OUT=${OUT:-/tmp/lovedos-compare}
WINTEMP=$(wslpath "$(cd /mnt/c && cmd.exe /c 'echo %TEMP%' 2>/dev/null | tr -d '\r')")
export TMP=$(mktemp -d) WTMP=$(mktemp -d "$WINTEMP/lovedos.XXXXXX")
trap 'rm -rf "$TMP" "$WTMP"' EXIT
rm -rf "$OUT"

prepare() { # directory game scene
  mkdir -p "$1"
  cp -r "$REPO/$2" "$1/GAME"
  mv "$1/GAME/main.lua" "$1/GAME/game.lua"
  cp "$REPO/love11/compare/driver.lua" "$1/GAME/main.lua"
  # Files are written to its own directory for each scene
  sed -i "s/t.identity = .*/t.identity = \"cmp$3\"/" "$1/GAME/conf.lua"
}

dos() { # scene game
  local d="$TMP/$1"
  prepare "$d/c" "$2" "$1"
  cp "$EXE" "$d/c/LOVE.EXE"
  cp "$DPMI" "$d/c/CWSDPMI.EXE"
  cat > "$d/dosbox.conf" <<CONF
[dosbox]
machine=svga_s3
memsize=32
[cpu]
core=dynamic
cycles=max
[sblaster]
sbtype=sb16
[autoexec]
mount c "$d/c"
c:
set BLASTER=A220 I7 D1 H5 T6
LOVE.EXE GAME $1 > OUT.TXT
exit
CONF
  SDL_VIDEODRIVER=dummy SDL_AUDIODRIVER=dummy timeout 70 "$DOSBOX" \
    -conf "$d/dosbox.conf" -noconsole -exit > "$d/dosbox.log" 2>&1
  local save
  save=$(find "$d/c" -type d -iname "cmp$1" | head -1)
  [ -n "$save" ] && mv "$save" "$d/dos"
  [ -s "$d/c/OUT.TXT" ] && head -20 "$d/c/OUT.TXT"
}

windows() { # scene game
  local d="$WTMP/$1"
  prepare "$d" "$2" "$1"
  # The save directory is moved here, too
  (cd "$d" && APPDATA=$(wslpath -w "$d") WSLENV=APPDATA timeout 70 \
    "$LOVE" "$LOVE11" GAME "$1" > out.txt 2>&1)
  grep -A8 "^Error" "$d/out.txt"
  local save
  save=$(find "$d" -type d -iname "cmp$1" | head -1)
  [ -n "$save" ] && mv "$save" "$TMP/$1.love"
}

scene() {
  # The 3D engine uses floating point: rays and spans which end exactly at a
  # corner or between two pixels are rounded differently by the 387
  local game=abyss limit=0.5
  [ "$1" = demo ] && game=demo limit=0
  dos "$1" $game > "$TMP/$1.doslog" &
  windows "$1" $game > "$TMP/$1.winlog"
  wait
  { echo "$1:"
    cat "$TMP/$1.doslog" "$TMP/$1.winlog"
    if [ -d "$TMP/$1/dos" ] && [ -d "$TMP/$1.love" ]; then
      python3 "$REPO/love11/compare/compare.py" "$TMP/$1/dos" "$TMP/$1.love" "$OUT/$1" $limit
    else
      echo "  no pictures from: $([ -d "$TMP/$1/dos" ] || echo DOSBox) $([ -d "$TMP/$1.love" ] || echo love11)"
      false
    fi
  } > "$TMP/$1.txt" 2>&1
  local result=$?
  cat "$TMP/$1.txt"
  return $result
}

export -f prepare dos windows scene
[ $# -eq 0 ] && set -- demo tour1 tour2 tour3 walk
printf '%s\n' "$@" | xargs -P4 -I{} bash -c 'scene {}'
