#!/usr/bin/env python3
"""Generates the sounds of the demo (snd/*.wav). Needs numpy.

22050Hz as that is what the engine mixes at; other rates cost more time.
"""
import os
import wave
import numpy as np

OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "snd")
RATE = 22050
rng = np.random.RandomState(1)


def t(d):
    return np.arange(int(d * RATE)) / RATE


def low(x, k):
    """Moving average of k samples"""
    return np.convolve(x, np.ones(k) / k, "same")


def hiss(d):
    return rng.uniform(-1, 1, int(d * RATE))


def save(name, x, gain=0.8):
    x = x / np.max(np.abs(x)) * gain
    n = min(len(x), 200)
    x[-n:] *= np.linspace(1, 0, n)
    with wave.open(os.path.join(OUT, name), "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(RATE)
        f.writeframes((x * 32767).astype("<i2").tobytes())


a = t(0.13)
save("step1.wav", low(hiss(0.13), 14) * np.exp(-a * 38) + 0.25 * np.sin(2 * np.pi * 75 * a) * np.exp(-a * 30), 0.35)
save("step2.wav", low(hiss(0.13), 20) * np.exp(-a * 32) + 0.25 * np.sin(2 * np.pi * 62 * a) * np.exp(-a * 30), 0.35)
a = t(1.0)
creak = np.sign(np.sin(2 * np.pi * np.cumsum(38 + 22 * np.sin(a * 5) + 9 * low(hiss(1.0), 400) * 20) / RATE))
save("door.wav", (low(creak, 9) * 0.5 + low(hiss(1.0), 30) * 1.2) * np.minimum(a * 12, 1) * np.exp(-a * 1.6), 0.6)
a = t(0.5)
save("splash.wav", low(hiss(0.5), 6) * np.exp(-a * 8) * (1 + 0.6 * np.sin(2 * np.pi * 21 * a)), 0.6)
a = t(0.55)
bell = sum(np.sin(2 * np.pi * f * a) * np.exp(-a * k) for f, k in ((880, 7), (1318.5, 8), (1760, 11)))
save("take.wav", bell, 0.45)
a = t(0.3)
save("drip.wav", np.sin(2 * np.pi * (900 * a + 1500 * a * a)) * np.exp(-a * 24), 0.5)
a = t(0.22)
save("hit.wav", low(hiss(0.22), 8) * np.exp(-a * 26) + 0.7 * np.sin(2 * np.pi * (170 * a - 260 * a * a)) * np.exp(-a * 15), 0.7)
a = t(0.18)
save("swing.wav", low(hiss(0.18), 5) * np.sin(np.pi * a / 0.18) ** 2, 0.3)
a = t(0.5)
save("growl.wav", low(np.sign(np.sin(2 * np.pi * (70 * a + 7 * np.sin(2 * np.pi * 9 * a)))), 12) * np.sin(np.pi * a / 0.5), 0.5)
a = t(0.12)
save("click.wav", (low(hiss(0.12), 3) * np.exp(-a * 90) + np.sin(2 * np.pi * 210 * a) * np.exp(-a * 50)), 0.6)
