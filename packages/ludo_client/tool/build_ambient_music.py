#!/usr/bin/env python3
"""Builds the ambient background track (X301) from deterministic synthesis.

Nothing is downloaded and nothing is sampled: every sound is made here from
sine and triangle waves, a fixed-seed pattern and plain arithmetic, so the
track carries no third-party rights at all. The result is one seamless loop
written to android/app/src/main/res/raw/music_ambient.ogg (Ogg Vorbis, mono,
22.05 kHz), which AmbientMusic.kt plays on repeat at low volume.

The loop is seamless by construction: every note is mixed into a circular
buffer, so a pad or a pluck that rings past the end of the loop continues
from its start, and the last sample leads into the first with no click.

The music: 16 bars at 80 beats a minute in D minor (D Dorian colour), a
soft pad of slow chords (Dm9, Bbmaj7, Gm9, Asus4, Dm9, Fmaj7, Cadd9,
Asus4), a quiet sine bass on each root, sparse kalimba-like plucks on the D
minor pentatonic, and a very soft frame-drum low tone once every two bars.
It is meant to sit under the game, never in front of it.

Standard library plus the ffmpeg binary (with libvorbis) on PATH. Two runs
on one machine write the same samples; the encoder may stamp its own
version into the file.

Usage: python3 tool/build_ambient_music.py
"""

from __future__ import annotations

import array
import math
import os
import random
import subprocess
import sys
import tempfile
import wave

SAMPLE_RATE = 22050
BPM = 80.0
BEATS_PER_BAR = 4
BARS = 16
BEAT_S = 60.0 / BPM
LOOP_S = BARS * BEATS_PER_BAR * BEAT_S
N = int(round(LOOP_S * SAMPLE_RATE))

# The master's peak, in full scale. The player adds its own low volume on
# top (AmbientMusic.kt), so the file itself only has to leave headroom.
TARGET_PEAK = 0.5

_HERE = os.path.dirname(os.path.abspath(__file__))
OUT_PATH = os.path.join(
    os.path.dirname(_HERE),
    "android",
    "app",
    "src",
    "main",
    "res",
    "raw",
    "music_ambient.ogg",
)


def midi_hz(note: float) -> float:
    return 440.0 * 2.0 ** ((note - 69.0) / 12.0)


def tri(phase: float) -> float:
    """Triangle wave, phase in cycles."""
    x = phase - math.floor(phase)
    return 4.0 * x - 1.0 if x < 0.5 else 3.0 - 4.0 * x


def mix_circular(buf: list[float], start: int, samples: list[float]) -> None:
    """Adds [samples] into [buf] from [start], wrapping past the end."""
    n = len(buf)
    for i, v in enumerate(samples):
        buf[(start + i) % n] += v


def lowpass(x: list[float], cutoff_hz: float) -> list[float]:
    """One-pole low-pass: enough to round off a pluck's top."""
    a = math.exp(-2.0 * math.pi * cutoff_hz / SAMPLE_RATE)
    out = []
    y = 0.0
    for v in x:
        y = (1.0 - a) * v + a * y
        out.append(y)
    return out


def pad_note(note: float, dur_s: float, attack_s: float, release_s: float,
             gain: float, seed: int) -> list[float]:
    """A soft pad voice: two slightly detuned triangles and a sine octave,
    with a slow swell and a long tail."""
    rng = random.Random(seed)
    f = midi_hz(note)
    detune = 1.0 + rng.uniform(0.0015, 0.003)
    p1 = rng.random()
    p2 = rng.random()
    total = int((dur_s + release_s) * SAMPLE_RATE)
    hold = int(dur_s * SAMPLE_RATE)
    att = int(attack_s * SAMPLE_RATE)
    rel = int(release_s * SAMPLE_RATE)
    out = [0.0] * total
    for i in range(total):
        t = i / SAMPLE_RATE
        if i < att:
            env = 0.5 - 0.5 * math.cos(math.pi * i / att)
        elif i < hold:
            env = 1.0
        else:
            env = 0.5 + 0.5 * math.cos(math.pi * min(1.0, (i - hold) / rel))
        # A slow breathing movement, never faster than one cycle in 6 s.
        lfo = 1.0 + 0.08 * math.sin(2.0 * math.pi * (t / 6.5 + p1))
        v = (
            0.45 * tri(f * t + p1)
            + 0.45 * tri(f * detune * t + p2)
            + 0.25 * math.sin(2.0 * math.pi * 2.0 * f * t)
        )
        out[i] = gain * env * lfo * v
    return lowpass(out, 1400.0)


def bass_note(note: float, dur_s: float, gain: float) -> list[float]:
    f = midi_hz(note)
    total = int((dur_s + 1.5) * SAMPLE_RATE)
    hold = int(dur_s * SAMPLE_RATE)
    att = int(0.25 * SAMPLE_RATE)
    out = [0.0] * total
    for i in range(total):
        t = i / SAMPLE_RATE
        if i < att:
            env = i / att
        elif i < hold:
            env = 1.0 - 0.25 * (i - att) / max(1, hold - att)
        else:
            env = 0.75 * math.exp(-(i - hold) / (0.35 * SAMPLE_RATE))
        out[i] = gain * env * (
            math.sin(2.0 * math.pi * f * t)
            + 0.15 * math.sin(2.0 * math.pi * 2.0 * f * t)
        )
    return out


def pluck(note: float, gain: float, seed: int) -> list[float]:
    """A kalimba-like pluck: a sine with an inharmonic overtone that dies
    fast, a short click-free attack and a 1.6 s decay."""
    rng = random.Random(seed)
    f = midi_hz(note)
    total = int(2.2 * SAMPLE_RATE)
    att = int(0.004 * SAMPLE_RATE)
    phase = rng.random()
    out = [0.0] * total
    for i in range(total):
        t = i / SAMPLE_RATE
        env = (i / att) if i < att else math.exp(-t / 0.55)
        over = math.exp(-t / 0.08)
        out[i] = gain * env * (
            math.sin(2.0 * math.pi * (f * t + phase))
            + 0.35 * over * math.sin(2.0 * math.pi * 5.4 * f * t)
        )
    return lowpass(out, 2600.0)


def drum_low(gain: float) -> list[float]:
    """A very soft frame-drum low tone: a falling sine with a quick decay."""
    total = int(0.9 * SAMPLE_RATE)
    out = [0.0] * total
    phase = 0.0
    for i in range(total):
        t = i / SAMPLE_RATE
        f = 62.0 + 48.0 * math.exp(-t / 0.05)
        phase += f / SAMPLE_RATE
        env = min(1.0, i / (0.003 * SAMPLE_RATE)) * math.exp(-t / 0.22)
        out[i] = gain * env * math.sin(2.0 * math.pi * phase)
    return lowpass(out, 500.0)


# Two bars per chord; MIDI notes for the pad voices and the bass root.
D, F, G, A, B_FLAT, C = 62, 65, 67, 69, 70, 72
CHORDS: list[tuple[list[int], int]] = [
    ([D - 12, F - 12, A - 12, C - 12, 64], 38),  # Dm9
    ([B_FLAT - 24, D - 12, F - 12, A - 12], 34),  # Bbmaj7
    ([G - 24, B_FLAT - 24, D - 12, F - 12, A - 12], 31),  # Gm9
    ([A - 24, D - 12, 64 - 12, A - 12], 33),  # Asus4
    ([D - 12, F - 12, A - 12, C - 12, 64], 38),  # Dm9
    ([F - 24, A - 24, C - 12, 64 - 12], 29),  # Fmaj7
    ([C - 24, 64 - 24, G - 24, D - 12], 36),  # Cadd9
    ([A - 24, D - 12, 64 - 12, A - 12], 33),  # Asus4
]

# D minor pentatonic over two octaves, for the plucks.
PENTA = [62, 65, 67, 69, 72, 74, 77, 79, 81]


def render() -> list[float]:
    buf = [0.0] * N
    bar = BEATS_PER_BAR * BEAT_S
    chord_s = 2 * bar
    for index, (voices, root) in enumerate(CHORDS):
        start = int(round(index * chord_s * SAMPLE_RATE))
        for v, note in enumerate(voices):
            mix_circular(
                buf,
                start,
                pad_note(note, chord_s, 1.6, 2.4, 0.09, seed=100 * index + v),
            )
        mix_circular(buf, start, bass_note(root + 12, chord_s - 0.3, 0.14))

    rng = random.Random(301)
    last = 3
    for beat in range(BARS * BEATS_PER_BAR):
        # Sparse: about one pluck in two beats, sometimes an off-beat echo.
        if rng.random() < 0.5:
            step = rng.choice([-2, -1, -1, 1, 1, 2])
            last = max(0, min(len(PENTA) - 1, last + step))
            start = int(round(beat * BEAT_S * SAMPLE_RATE))
            gain = 0.11 + 0.04 * rng.random()
            mix_circular(buf, start, pluck(PENTA[last], gain, seed=beat))
            if rng.random() < 0.25:
                echo = int(round((beat + 0.5) * BEAT_S * SAMPLE_RATE))
                mix_circular(
                    buf, echo, pluck(PENTA[last] + 12, gain * 0.45, seed=beat + 999)
                )

    for b in range(0, BARS, 2):
        start = int(round(b * bar * SAMPLE_RATE))
        mix_circular(buf, start, drum_low(0.12))

    peak = max(abs(v) for v in buf) or 1.0
    scale = TARGET_PEAK / peak
    return [v * scale for v in buf]


def write_wav(path: str, samples: list[float]) -> None:
    pcm = array.array("h", (max(-32767, min(32767, int(round(v * 32767))))
                            for v in samples))
    if sys.byteorder != "little":
        pcm.byteswap()
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(pcm.tobytes())


def main() -> int:
    samples = render()
    rms = math.sqrt(sum(v * v for v in samples) / len(samples))
    with tempfile.TemporaryDirectory() as tmp:
        wav_path = os.path.join(tmp, "music_ambient.wav")
        write_wav(wav_path, samples)
        subprocess.run(
            [
                "ffmpeg", "-hide_banner", "-loglevel", "error", "-y",
                "-i", wav_path,
                "-c:a", "libvorbis", "-q:a", "2",
                "-map_metadata", "-1",
                "-fflags", "+bitexact", "-flags:a", "+bitexact",
                OUT_PATH,
            ],
            check=True,
        )
    size = os.path.getsize(OUT_PATH)
    print(
        f"wrote {OUT_PATH}: {LOOP_S:.1f} s loop, {size} bytes, "
        f"peak {20 * math.log10(TARGET_PEAK):.1f} dBFS, "
        f"rms {20 * math.log10(rms):.1f} dBFS"
    )
    return 0


if __name__ == "__main__":
    sys.exit(main())
