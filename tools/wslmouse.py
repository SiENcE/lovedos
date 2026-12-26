# The part of wslmouse.ps1 which runs in WSL: passes the mouse on to the X server
# as if one was connected to it. Each line it reads is either a movement
# ("m dx dy") or a button ("b number pressed").

import ctypes
import sys
import time

x11 = ctypes.CDLL("libX11.so.6")
xtst = ctypes.CDLL("libXtst.so.6")
x11.XOpenDisplay.restype = ctypes.c_void_p
x11.XFlush.argtypes = [ctypes.c_void_p]
xtst.XTestFakeRelativeMotionEvent.argtypes = [
    ctypes.c_void_p, ctypes.c_int, ctypes.c_int, ctypes.c_ulong]
xtst.XTestFakeButtonEvent.argtypes = [
    ctypes.c_void_p, ctypes.c_uint, ctypes.c_int, ctypes.c_ulong]

# WSLg may still be starting
for i in range(60):
    display = x11.XOpenDisplay(None)
    if display:
        break
    time.sleep(0.5)
else:
    sys.exit("could not connect to the X server")

for line in iter(sys.stdin.buffer.readline, b""):
    # .NET may start with a byte order mark
    kind, a, b = line.replace(b"\xef\xbb\xbf", b"").split()
    if kind == b"m":
        xtst.XTestFakeRelativeMotionEvent(display, int(a), int(b), 0)
    else:
        xtst.XTestFakeButtonEvent(display, int(a), int(b), 0)
    x11.XFlush(display)
