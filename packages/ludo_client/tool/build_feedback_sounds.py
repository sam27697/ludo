#!/usr/bin/env python3
"""Builds the feedback service's cue clips, and the quick-chat bites, from
pinned CC0 packs and deterministic standard-library synthesis.

C-468 D1-D3: the original clips are cut from the Kenney Casino Audio, Impact
Sounds and Music Jingles archives and, since C-665, the OpenGameArt Ogazuhl
sound effects (all CC0), downloaded once into a cache outside the repository
and checked against a pinned size and sha256. Two more OpenGameArt CC0 packs
(100 CC0 SFX and boing) are pinned the same way, and modern playful table
clips (darbuka, claps, snaps, kalimba plucks, sweeps, trills, fire sizzle)
are synthesized deterministically with math and fixed-seed random. Each source
is decoded or synthesized as mono 16-bit 44.1 kHz, stripped of leading
silence, cut, faded, mixed, loudness-normalised (D3 step 4, as amended in
run 112) and written to android/app/src/main/res/raw/fb_<id>.wav or
qc_<name>.wav.

Nothing is random across runs and every step is plain arithmetic on the
samples, so two runs on one machine write byte-identical files.

Standard library plus the ffmpeg binary on PATH. The cache directory is
$LUDO_SOUND_CACHE, default ~/.cache/ludo-sounds.
"""

from __future__ import annotations

import array
from collections.abc import Callable
import hashlib
import io
import math
import os
import random
import subprocess
import sys
import tempfile
import urllib.request
import wave
import zipfile

SAMPLE_RATE = 44100

_HERE = os.path.dirname(os.path.abspath(__file__))
OUT_DIR = os.path.join(
    os.path.dirname(_HERE), "android", "app", "src", "main", "res", "raw"
)

# C-468 D1: pack key -> (zip file name, url, bytes, sha256, page). C-665 L2:
# both hosts answer a bare request with a redirect to an HTML page, so every
# fetch sends a browser User-Agent and the pack's own page as the Referer.
FETCH_USER_AGENT = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36"
)
PACKS = {
    "casino": (
        "kenney_casino-audio.zip",
        "https://kenney.nl/media/pages/assets/casino-audio/"
        "2472606a04-1721639069/kenney_casino-audio.zip",
        876839,
        "f36250766ac5bc378c13708ddf12a23a8e54a3251f8d482c7536e51b5dbafa18",
        "https://kenney.nl/assets/casino-audio",
    ),
    "impact": (
        "kenney_impact-sounds.zip",
        "https://kenney.nl/media/pages/assets/impact-sounds/"
        "87b4ddecda-1677589768/kenney_impact-sounds.zip",
        800850,
        "029d734af1582474edf3a694d1b0cebc97c1c152f2f39fa34d4c2bafc5de77f8",
        "https://kenney.nl/assets/impact-sounds",
    ),
    "jingles": (
        "kenney_music-jingles.zip",
        "https://kenney.nl/media/pages/assets/music-jingles/"
        "f37e530b9e-1677590399/kenney_music-jingles.zip",
        1239525,
        "b729ba57959bd58793d2c5cafa348aaf2655d354f3da35ec4729e03ec77197b8",
        "https://kenney.nl/assets/music-jingles",
    ),
    # C-665 L1: the gloat laugh.
    "ogazuhl": (
        "ogazuhl_sndfx_0.zip",
        "https://opengameart.org/sites/default/files/ogazuhl_sndfx_0.zip",
        1136773,
        "fffc38a60edee2541962a9ead3b2bcb90a3c167c71724b22264d6996d155b3f8",
        "https://opengameart.org/content/ogazuhl-sound-effects",
    ),
    # OpenGameArt 100 CC0 SFX (rubberduck, CC0 1.0).
    "oga100": (
        "100-CC0-SFX_0.zip",
        "https://opengameart.org/sites/default/files/100-CC0-SFX_0.zip",
        2921904,
        "a5c135878c132f1c59cca54e60061c296cd0ac27ad031ca2c41b8cd5cab3c706",
        "https://opengameart.org/content/100-cc0-sfx",
    ),
    # OpenGameArt boing (CC0 1.0, standalone ogg file).
    "boing": (
        "boing.ogg",
        "https://opengameart.org/sites/default/files/boing.ogg",
        71835,
        "b8e00cd266e48ab75fd00564bc743a7427fdd927126ca07624b913e4327ea496",
        "https://opengameart.org/content/boing",
    ),
}

# C-468 D3 step 3 and 4.
ONSET_DBFS = -40.0
ONSET_LEAD_MS = 2
# C-468 D3 step 4 as amended (runs 112, amendments 1 to 3): loudness is the
# largest RMS over any 50 ms window, set to REFERENCE_DBFS plus the clip's
# trim, with the peak held at -1.0 dBFS by a limiter that never takes more
# than 9 dB. REFERENCE_DBFS is the one level for the whole set: -19.0, or
# the first 0.5 dB step below it at which all twelve clips reach target.
REFERENCE_DBFS = -19.0
CEILING_DBFS = -1.0
WINDOW = 2205
WINDOW_STEP = 551
LIMIT_LOOKAHEAD_MS = 2
LIMIT_RELEASE_MS = 50
LIMIT_MAX_REDUCTION_DB = 9.0
# How far the final loudness may sit from the target (amendment 3), the
# step of the pre-limiter gain search and how far it may go.
LOUDNESS_TOLERANCE_DB = 0.5
SEARCH_STEP_DB = 0.1
SEARCH_STEPS = 200
# D3 asks for at least 10 ms; 15 ms keeps the last 2 ms well under 0.2 of
# the peak (D3 acceptance) with margin for the window rounding.
TAIL_FADE_MS = 15


class Source:
    """One source file: pack key and path inside the zip (empty for a single-file pack)."""

    def __init__(self, pack: str, path: str) -> None:
        self.pack = pack
        self.path = path


class Clip:
    """One clip row: a pack source or a synth function, an optional cut and
    closing fade, a trim and a duration ceiling. no_move is a mixed clip."""

    def __init__(
        self,
        cue_id: str,
        source: Source | None,
        trim_db: float,
        max_s: float,
        cut_ms: int | None = None,
        fade_ms: int | None = None,
        synth: Callable[[], list[float]] | None = None,
    ) -> None:
        self.cue_id = cue_id
        self.source = source
        self.trim_db = trim_db
        self.max_s = max_s
        self.cut_ms = cut_ms
        self.fade_ms = fade_ms
        self.synth = synth


# --- Deterministic standard-library synthesis helpers ------------------------


def _buf(ms: float) -> list[float]:
    return [0.0] * _ms(ms)


def _mix_into(
    dst: list[float], src: list[float], offset_ms: float, amp: float = 1.0
) -> None:
    start = _ms(offset_ms)
    limit_n = min(len(src), len(dst) - start)
    for i in range(limit_n):
        dst[start + i] += src[i] * amp


def _to_pcm_scale(x: list[float], target_peak: float = 16000.0) -> list[float]:
    p = peak(x)
    if p == 0.0:
        raise BuildError("synth produced silence")
    scale = target_peak / p
    return [v * scale for v in x]


def _tri(phase: float) -> float:
    t = (phase / (2.0 * math.pi)) % 1.0
    return 1.0 - 4.0 * abs(((t + 0.25) % 1.0) - 0.5)


def _saw(phase: float) -> float:
    t = (phase / (2.0 * math.pi)) % 1.0
    return 2.0 * t - 1.0


def _env(i: int, n: int, attack_ms: float, decay_ms: float) -> float:
    a = max(1, _ms(attack_ms))
    d = max(1.0, decay_ms * SAMPLE_RATE / 1000.0)
    if i < a:
        e = i / a
    else:
        e = math.exp(-(i - a) / d)
    end_taper = min(_ms(5.0), n // 4)
    if end_taper > 1 and i >= n - end_taper:
        e *= (n - 1 - i) / (end_taper - 1)
    return e


def _noise(ms: float, seed: int) -> list[float]:
    rng = random.Random(seed)
    return [rng.uniform(-1.0, 1.0) for _ in range(_ms(ms))]


def _biquad(
    x: list[float],
    b0: float,
    b1: float,
    b2: float,
    a1: float,
    a2: float,
) -> list[float]:
    out = [0.0] * len(x)
    x1 = x2 = y1 = y2 = 0.0
    for i, v in enumerate(x):
        y = b0 * v + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        out[i] = y
        x2, x1 = x1, v
        y2, y1 = y1, y
    return out


def _bandpass(x: list[float], center_hz: float, q: float) -> list[float]:
    w0 = 2.0 * math.pi * center_hz / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    return _biquad(
        x,
        alpha / a0,
        0.0,
        -alpha / a0,
        (-2.0 * cos_w0) / a0,
        (1.0 - alpha) / a0,
    )


def _lowpass(x: list[float], cutoff_hz: float, q: float = 0.707) -> list[float]:
    w0 = 2.0 * math.pi * cutoff_hz / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    b0 = (1.0 - cos_w0) / (2.0 * a0)
    return _biquad(
        x,
        b0,
        (1.0 - cos_w0) / a0,
        b0,
        (-2.0 * cos_w0) / a0,
        (1.0 - alpha) / a0,
    )


def _highpass(x: list[float], cutoff_hz: float, q: float = 0.707) -> list[float]:
    w0 = 2.0 * math.pi * cutoff_hz / SAMPLE_RATE
    cos_w0 = math.cos(w0)
    alpha = math.sin(w0) / (2.0 * q)
    a0 = 1.0 + alpha
    b0 = (1.0 + cos_w0) / (2.0 * a0)
    return _biquad(
        x,
        b0,
        -(1.0 + cos_w0) / a0,
        b0,
        (-2.0 * cos_w0) / a0,
        (1.0 - alpha) / a0,
    )


def _sine_sweep(
    ms: float,
    f0: float,
    f1: float,
    attack_ms: float,
    decay_ms: float,
    *,
    sweep_ms: float | None = None,
    tri_mix: float = 0.0,
    vib_hz: float = 0.0,
    vib_depth: float = 0.0,
) -> list[float]:
    n = _ms(ms)
    s_n = max(1, _ms(sweep_ms if sweep_ms is not None else ms))
    out = [0.0] * n
    phase = 0.0
    ratio = f1 / f0
    for i in range(n):
        u = min(1.0, i / s_n)
        freq = f0 * (ratio ** u)
        if vib_hz > 0.0:
            freq += vib_depth * math.sin(2.0 * math.pi * vib_hz * i / SAMPLE_RATE)
        phase += 2.0 * math.pi * freq / SAMPLE_RATE
        val = (1.0 - tri_mix) * math.sin(phase) + tri_mix * _tri(phase)
        out[i] = val * _env(i, n, attack_ms, decay_ms)
    return out


def _kalimba_pluck(
    ms: float,
    freq: float,
    decay_ms: float,
    *,
    seed: int = 1,
    click: float = 0.16,
    vib_hz: float = 0.0,
    vib_depth: float = 0.0,
) -> list[float]:
    n = _ms(ms)
    out = [0.0] * n
    phase = 0.0
    a = max(1, _ms(2.5))
    d1 = max(1.0, decay_ms * SAMPLE_RATE / 1000.0)
    d2 = d1 * 0.52
    d3 = d1 * 0.28
    end_taper = min(_ms(8.0), n // 4)
    for i in range(n):
        f = freq
        if vib_hz > 0.0:
            f += vib_depth * math.sin(2.0 * math.pi * vib_hz * i / SAMPLE_RATE)
        phase += 2.0 * math.pi * f / SAMPLE_RATE
        if i < a:
            e1 = e2 = e3 = i / a
        else:
            dt = i - a
            e1 = math.exp(-dt / d1)
            e2 = math.exp(-dt / d2)
            e3 = math.exp(-dt / d3)
        val = (
            math.sin(phase) * e1
            + 0.30 * math.sin(2.0 * phase) * e2
            + 0.12 * math.sin(3.0 * phase) * e3
        )
        if end_taper > 1 and i >= n - end_taper:
            val *= (n - 1 - i) / (end_taper - 1)
        out[i] = val
    if click > 0.0:
        n_click = _highpass(_noise(14.0, seed), 2400.0)
        for i, v in enumerate(n_click):
            if i < n:
                out[i] += v * click * math.exp(-i / max(1.0, _ms(4.0)))
    return out


def _darbuka_doum(
    ms: float = 240.0,
    f0: float = 148.0,
    f1: float = 72.0,
    seed: int = 10,
) -> list[float]:
    n = _ms(ms)
    out = _buf(ms)
    body = _sine_sweep(ms, f0, f1, 2.0, 95.0, sweep_ms=85.0)
    harm = _sine_sweep(ms, f0 * 2.0, f1 * 2.0, 2.0, 62.0, sweep_ms=70.0)
    slap = _lowpass(_noise(28.0, seed), 850.0)
    for i in range(n):
        out[i] = body[i] + 0.55 * harm[i]
    for i, v in enumerate(slap):
        if i < n:
            out[i] += v * 0.35 * math.exp(-i / max(1.0, _ms(7.0)))
    return out


def _darbuka_tek(
    ms: float = 110.0,
    f0: float = 820.0,
    f1: float = 490.0,
    seed: int = 20,
) -> list[float]:
    n = _ms(ms)
    out = _sine_sweep(ms, f0, f1, 1.5, 42.0, sweep_ms=32.0, tri_mix=0.2)
    ring = _sine_sweep(ms, f0 * 1.52, f1 * 1.48, 1.5, 24.0, sweep_ms=26.0)
    snap = _bandpass(_noise(24.0, seed), 2300.0, 1.8)
    for i in range(n):
        out[i] += 0.35 * ring[i]
    for i, v in enumerate(snap):
        if i < n:
            out[i] += v * 0.55 * math.exp(-i / max(1.0, _ms(6.5)))
    return out


def _hand_clap(seed: int) -> list[float]:
    out = _buf(125.0)
    for idx, off in enumerate((0.0, 9.0, 18.0)):
        raw = _bandpass(_noise(48.0, seed + idx * 17), 1550.0 + idx * 120.0, 1.5)
        n = len(raw)
        shaped = [raw[i] * _env(i, n, 1.0, 15.0) for i in range(n)]
        _mix_into(out, shaped, off, 0.85 if idx < 2 else 1.0)
    tail = _bandpass(_noise(105.0, seed + 99), 1300.0, 1.1)
    tn = len(tail)
    shaped_tail = [tail[i] * _env(i, tn, 8.0, 36.0) for i in range(tn)]
    _mix_into(out, shaped_tail, 14.0, 0.38)
    return out


def _finger_snap(seed: int) -> list[float]:
    out = _buf(85.0)
    burst = _bandpass(_noise(32.0, seed), 2250.0, 2.2)
    bn = len(burst)
    shaped = [burst[i] * _env(i, bn, 1.0, 9.0) for i in range(bn)]
    _mix_into(out, shaped, 4.0, 0.9)
    pop = _sine_sweep(45.0, 720.0, 410.0, 1.5, 14.0, sweep_ms=24.0)
    _mix_into(out, pop, 0.0, 0.7)
    return out


# --- Game event cue synthesisers (X-A11Y-1) ----------------------------------


def _synth_capture_seen() -> list[float]:
    """Distant muffled table wood-knock for a capture between two other seats."""
    out = _buf(320.0)
    body = _sine_sweep(300.0, 220.0, 118.0, 2.0, 78.0, sweep_ms=55.0)
    box = _sine_sweep(210.0, 410.0, 290.0, 2.0, 46.0, sweep_ms=40.0, tri_mix=0.2)
    thump = _lowpass(_noise(34.0, 301), 720.0)
    tn = len(thump)
    shaped = [thump[i] * _env(i, tn, 1.5, 10.0) for i in range(tn)]
    _mix_into(out, body, 0.0, 0.95)
    _mix_into(out, box, 0.0, 0.40)
    _mix_into(out, shaped, 0.0, 0.45)
    return _to_pcm_scale(out)


def _synth_enter() -> list[float]:
    """Upbeat woody spring-pop when my token leaves its yard onto square 0."""
    out = _buf(280.0)
    pop = _sine_sweep(120.0, 330.0, 640.0, 3.0, 42.0, sweep_ms=72.0)
    chime = _kalimba_pluck(210.0, 659.25, 78.0, seed=401, click=0.14)
    _mix_into(out, pop, 0.0, 0.85)
    _mix_into(out, chime, 55.0, 0.95)
    return _to_pcm_scale(out)


def _synth_six() -> list[float]:
    """Sparkling two-note rising octave marimba chime when my die lands on 6."""
    out = _buf(380.0)
    low = _kalimba_pluck(210.0, 587.33, 75.0, seed=501, click=0.14)
    high = _kalimba_pluck(
        290.0, 1174.66, 105.0, seed=502, click=0.10, vib_hz=6.0, vib_depth=4.0
    )
    _mix_into(out, low, 0.0, 0.80)
    _mix_into(out, high, 82.0, 1.00)
    return _to_pcm_scale(out)


def _synth_timer_low() -> list[float]:
    """Crisp double wooden watch tick when my turn countdown runs low."""
    out = _buf(180.0)
    tick1 = _sine_sweep(68.0, 1280.0, 920.0, 1.5, 22.0, sweep_ms=26.0, tri_mix=0.25)
    tick2 = _sine_sweep(88.0, 1480.0, 1080.0, 1.5, 28.0, sweep_ms=30.0, tri_mix=0.25)
    c1 = _bandpass(_noise(12.0, 601), 2800.0, 2.0)
    c2 = _bandpass(_noise(12.0, 602), 3100.0, 2.0)
    _mix_into(out, tick1, 0.0, 0.85)
    _mix_into(out, c1, 0.0, 0.25)
    _mix_into(out, tick2, 78.0, 1.00)
    _mix_into(out, c2, 78.0, 0.30)
    return _to_pcm_scale(out)


def _synth_voice_ask() -> list[float]:
    """Soft two-knock "may I talk": two low rounded knocks, the second lower."""
    out = _buf(520.0)
    k1 = _sine_sweep(210.0, 300.0, 210.0, 7.0, 62.0, sweep_ms=70.0, tri_mix=0.12)
    k2 = _sine_sweep(260.0, 270.0, 175.0, 7.0, 78.0, sweep_ms=80.0, tri_mix=0.12)
    pad = _lowpass(_noise(30.0, 701), 520.0)
    pn = len(pad)
    soft = [pad[i] * _env(i, pn, 3.0, 9.0) for i in range(pn)]
    _mix_into(out, k1, 0.0, 0.90)
    _mix_into(out, soft, 0.0, 0.30)
    _mix_into(out, k2, 215.0, 1.00)
    _mix_into(out, soft, 215.0, 0.30)
    return _to_pcm_scale(out)


def _synth_voice_accepted() -> list[float]:
    """Short rising pair of round tones (A4 then E5), a settled yes."""
    out = _buf(420.0)
    low = _sine_sweep(210.0, 440.0, 440.0, 8.0, 85.0, tri_mix=0.15)
    high = _sine_sweep(300.0, 659.25, 659.25, 8.0, 115.0, tri_mix=0.15)
    _mix_into(out, low, 0.0, 0.85)
    _mix_into(out, high, 130.0, 1.00)
    return _to_pcm_scale(out)


def _synth_voice_on() -> list[float]:
    """Quick rising blip (500 to 1000 Hz): the microphone is open."""
    out = _buf(190.0)
    blip = _sine_sweep(190.0, 500.0, 1000.0, 4.0, 55.0, sweep_ms=85.0, tri_mix=0.1)
    _mix_into(out, blip, 0.0, 1.0)
    return _to_pcm_scale(out)


def _synth_voice_off() -> list[float]:
    """Quick falling blip (1000 to 500 Hz), the mirror of voice_on."""
    out = _buf(190.0)
    blip = _sine_sweep(190.0, 1000.0, 500.0, 4.0, 55.0, sweep_ms=85.0, tri_mix=0.1)
    _mix_into(out, blip, 0.0, 1.0)
    return _to_pcm_scale(out)


def _synth_knock() -> list[float]:
    """Three quick knuckle raps on a wooden door, the third a little softer."""
    out = _buf(520.0)
    raps = (
        (0.0, 190.0, 801, 1.00),
        (150.0, 180.0, 802, 0.92),
        (300.0, 170.0, 803, 0.62),
    )
    for at, f0, seed, amp in raps:
        body = _sine_sweep(110.0, f0 * 1.5, f0, 1.5, 24.0, sweep_ms=30.0, tri_mix=0.2)
        click = _bandpass(_noise(14.0, seed), 1900.0, 1.6)
        cn = len(click)
        snap = [click[i] * _env(i, cn, 0.5, 3.0) for i in range(cn)]
        _mix_into(out, body, at, 0.9 * amp)
        _mix_into(out, snap, at, 0.45 * amp)
    return _to_pcm_scale(out)


def _synth_start_asked() -> list[float]:
    """Light rising three-note "ready?" chime (C5, E5, G5)."""
    out = _buf(520.0)
    notes = ((0.0, 523.25, 0.80), (120.0, 659.25, 0.90), (240.0, 783.99, 1.00))
    for at, freq, amp in notes:
        tone = _sine_sweep(270.0, freq, freq, 4.0, 70.0, tri_mix=0.1)
        _mix_into(out, tone, at, amp)
    return _to_pcm_scale(out)


def _synth_chat_refused() -> list[float]:
    """Short muted falling pair (G4 then D4), soft, a quiet "nope"."""
    out = _buf(300.0)
    hi = _sine_sweep(150.0, 392.0, 380.0, 6.0, 40.0, tri_mix=0.1)
    lo = _sine_sweep(180.0, 293.66, 280.0, 6.0, 50.0, tri_mix=0.1)
    _mix_into(out, _lowpass(hi, 900.0), 0.0, 1.0)
    _mix_into(out, _lowpass(lo, 900.0), 110.0, 0.90)
    return _to_pcm_scale(out)


# --- Quick-chat bite synthesisers (Group C: Levantine table feel) ------------


def _synth_qc_hi() -> list[float]:
    """Warm bubble pop into a bright E5 kalimba greeting pluck."""
    out = _buf(420.0)
    pop = _sine_sweep(130.0, 330.0, 523.25, 4.0, 48.0, sweep_ms=85.0)
    pluck = _kalimba_pluck(300.0, 659.25, 95.0, seed=101, click=0.18)
    _mix_into(out, pop, 0.0, 0.85)
    _mix_into(out, pluck, 105.0, 1.0)
    return _to_pcm_scale(out)


def _synth_qc_good_luck() -> list[float]:
    """Sparkling 4-note ascending C-major pentatonic shimmer."""
    out = _buf(580.0)
    notes = (
        (0.0, 523.25, 0.0, 0.0),
        (80.0, 659.25, 0.0, 0.0),
        (160.0, 783.99, 0.0, 0.0),
        (240.0, 1046.50, 6.0, 4.0),
    )
    for idx, (off, freq, vh, vd) in enumerate(notes):
        tone = _kalimba_pluck(
            320.0, freq, 88.0, seed=110 + idx, click=0.10, vib_hz=vh, vib_depth=vd
        )
        _mix_into(out, tone, off, 0.82 if idx < 3 else 1.0)
    return _to_pcm_scale(out)


def _synth_qc_your_move() -> list[float]:
    """Playful Levantine darbuka tek-tek-ka table-knock nudge."""
    out = _buf(480.0)
    t1 = _darbuka_tek(115.0, 640.0, 420.0, seed=121)
    t2 = _darbuka_tek(115.0, 680.0, 450.0, seed=122)
    t3 = _darbuka_tek(175.0, 780.0, 540.0, seed=123)
    _mix_into(out, t1, 0.0, 0.90)
    _mix_into(out, t2, 160.0, 1.00)
    _mix_into(out, t3, 285.0, 0.78)
    return _to_pcm_scale(out)


def _synth_qc_nice() -> list[float]:
    """Crisp double hand-clap into a warm D5-to-A5 marimba approval pop."""
    out = _buf(560.0)
    _mix_into(out, _hand_clap(131), 0.0, 0.90)
    _mix_into(out, _hand_clap(132), 155.0, 1.00)
    m1 = _kalimba_pluck(160.0, 587.33, 60.0, seed=133, click=0.08)
    m2 = _kalimba_pluck(280.0, 880.00, 95.0, seed=134, click=0.08)
    _mix_into(out, m1, 185.0, 0.65)
    _mix_into(out, m2, 260.0, 0.85)
    return _to_pcm_scale(out)


def _synth_qc_lucky() -> list[float]:
    """Cheeky 5-note rising sparkle plus a playful rubbery FM wink-pop."""
    out = _buf(680.0)
    sparkle = (523.25, 587.33, 659.25, 783.99, 987.77)
    for idx, freq in enumerate(sparkle):
        tone = _kalimba_pluck(120.0, freq, 45.0, seed=140 + idx, click=0.08)
        _mix_into(out, tone, idx * 54.0, 0.72)
    n_wink = _ms(310.0)
    wink = [0.0] * n_wink
    phase = 0.0
    mod_phase = 0.0
    for i in range(n_wink):
        u = i / max(1, n_wink - 1)
        base_f = 280.0 + 360.0 * math.sin(math.pi * min(1.0, u * 1.15))
        mod_phase += 2.0 * math.pi * 18.0 / SAMPLE_RATE
        phase += 2.0 * math.pi * base_f / SAMPLE_RATE
        val = math.sin(phase + 1.1 * math.sin(mod_phase))
        wink[i] = val * _env(i, n_wink, 6.0, 105.0)
    _mix_into(out, wink, 335.0, 0.95)
    return _to_pcm_scale(out)


def _synth_qc_oops() -> list[float]:
    """Cute two-note descending bubble-slip bloop with a tiny bounce."""
    out = _buf(480.0)
    b1 = _sine_sweep(155.0, 540.0, 390.0, 4.0, 52.0, sweep_ms=115.0)
    n2 = _ms(290.0)
    b2 = [0.0] * n2
    phase = 0.0
    for i in range(n2):
        u = i / max(1, n2 - 1)
        if u < 0.72:
            f = 380.0 * ((195.0 / 380.0) ** (u / 0.72))
        else:
            f = 195.0 * ((238.0 / 195.0) ** ((u - 0.72) / 0.28))
        phase += 2.0 * math.pi * f / SAMPLE_RATE
        b2[i] = (0.75 * math.sin(phase) + 0.25 * _tri(phase)) * _env(
            i, n2, 4.0, 95.0
        )
    _mix_into(out, b1, 0.0, 0.85)
    _mix_into(out, b2, 165.0, 1.00)
    return _to_pcm_scale(out)


def _synth_qc_ha_ha() -> list[float]:
    """Bouncy 4-beat formant-filtered cartoon chuckle."""
    out = _buf(680.0)
    beats = (
        (0.0, 480.0, 0.90),
        (155.0, 445.0, 1.00),
        (310.0, 410.0, 0.95),
        (470.0, 360.0, 0.85),
    )
    for idx, (off, freq, amp) in enumerate(beats):
        n = _ms(185.0)
        raw = [0.0] * n
        phase = 0.0
        for i in range(n):
            u = min(1.0, i / max(1, _ms(28.0)))
            f = freq + 65.0 * (1.0 - u)
            phase += 2.0 * math.pi * f / SAMPLE_RATE
            raw[i] = (0.4 * math.sin(phase) + 0.6 * _tri(phase)) * _env(
                i, n, 7.0, 56.0
            )
        f1 = _bandpass(raw, 760.0, 3.5)
        f2 = _bandpass(raw, 1360.0, 4.0)
        breath = _bandpass(_noise(55.0, 160 + idx), 2100.0, 1.8)
        bn = len(breath)
        pulse = [0.75 * f1[i] + 0.55 * f2[i] + 0.20 * raw[i] for i in range(n)]
        for i in range(bn):
            pulse[i] += breath[i] * 0.12 * _env(i, bn, 4.0, 18.0)
        _mix_into(out, pulse, off, amp)
    return _to_pcm_scale(out)


def _synth_qc_revenge() -> list[float]:
    """Mock-dramatic Hijaz 3-note bass pluck landing on a darbuka doum."""
    out = _buf(760.0)

    def _hijaz_pluck(ms: float, freq: float, octave: bool = False) -> list[float]:
        n = _ms(ms)
        raw = [0.0] * n
        p1 = p2 = 0.0
        for i in range(n):
            p1 += 2.0 * math.pi * freq / SAMPLE_RATE
            p2 += 2.0 * math.pi * (freq * 2.0) / SAMPLE_RATE
            val = _saw(p1) + (0.45 * _saw(p2) if octave else 0.0)
            raw[i] = val * _env(i, n, 3.0, ms * 0.36)
        return _lowpass(raw, 980.0, 0.9)

    _mix_into(out, _hijaz_pluck(170.0, 220.00), 0.0, 0.85)
    _mix_into(out, _hijaz_pluck(175.0, 233.08), 180.0, 0.92)
    _mix_into(out, _hijaz_pluck(360.0, 164.81, octave=True), 370.0, 0.95)
    _mix_into(out, _darbuka_doum(280.0, 138.0, 68.0, seed=171), 370.0, 0.85)
    return _to_pcm_scale(out)


def _synth_qc_coming() -> list[float]:
    """Four rapid ascending scramble footsteps into a zippy Doppler whoosh."""
    out = _buf(650.0)
    steps = ((0.0, 260.0), (70.0, 315.0), (135.0, 380.0), (190.0, 450.0))
    for off, freq in steps:
        tap = _sine_sweep(65.0, freq * 1.15, freq * 0.78, 2.0, 22.0, sweep_ms=35.0)
        _mix_into(out, tap, off, 0.75)
    n_w = _ms(420.0)
    raw_n = _noise(420.0, 181)
    whoosh = [0.0] * n_w
    x1 = x2 = y1 = y2 = 0.0
    for i, v in enumerate(raw_n):
        u = i / max(1, n_w - 1)
        if u < 0.45:
            fc = 450.0 + (2450.0 - 450.0) * (u / 0.45)
        else:
            fc = 2450.0 - (2450.0 - 850.0) * ((u - 0.45) / 0.55)
        w0 = 2.0 * math.pi * fc / SAMPLE_RATE
        cos_w0 = math.cos(w0)
        alpha = math.sin(w0) / (2.0 * 2.2)
        a0 = 1.0 + alpha
        b0 = alpha / a0
        b2 = -b0
        a1 = (-2.0 * cos_w0) / a0
        a2 = (1.0 - alpha) / a0
        y = b0 * v + b2 * x2 - a1 * y1 - a2 * y2
        x2, x1 = x1, v
        y2, y1 = y1, y
        whoosh[i] = y * _env(i, n_w, 55.0, 130.0)
    slide = _sine_sweep(390.0, 320.0, 960.0, 45.0, 120.0, sweep_ms=340.0)
    _mix_into(out, whoosh, 210.0, 1.0)
    _mix_into(out, slide, 215.0, 0.36)
    return _to_pcm_scale(out)


def _synth_qc_back_home() -> list[float]:
    """Cheeky cartoon downward slide-whistle into a hollow wooden door-bonk."""
    out = _buf(660.0)
    whistle = _sine_sweep(410.0, 1240.0, 320.0, 14.0, 185.0, sweep_ms=390.0)
    breath = _bandpass(_noise(380.0, 191), 2400.0, 2.0)
    bn = len(breath)
    b_shaped = [breath[i] * _env(i, bn, 20.0, 140.0) for i in range(bn)]
    bonk1 = _sine_sweep(110.0, 270.0, 155.0, 2.0, 34.0, sweep_ms=55.0, tri_mix=0.2)
    bonk2 = _sine_sweep(130.0, 215.0, 138.0, 2.0, 44.0, sweep_ms=65.0, tri_mix=0.2)
    _mix_into(out, whistle, 0.0, 0.90)
    _mix_into(out, b_shaped, 0.0, 0.14)
    _mix_into(out, bonk1, 420.0, 1.00)
    _mix_into(out, bonk2, 505.0, 0.72)
    return _to_pcm_scale(out)


def _synth_qc_no_way() -> list[float]:
    """Playful vinyl-record halt scratch-zip into a surprised tritone pop."""
    out = _buf(640.0)
    n_s = _ms(215.0)
    scratch = [0.0] * n_s
    phase = 0.0
    mod_p = 0.0
    for i in range(n_s):
        u = i / max(1, n_s - 1)
        if u < 0.45:
            cf = 420.0 + (1120.0 - 420.0) * (u / 0.45)
        else:
            cf = 1120.0 - (1120.0 - 250.0) * ((u - 0.45) / 0.55)
        mod_idx = 2.0 * (1.0 - 0.75 * u)
        mod_p += 2.0 * math.pi * 105.0 / SAMPLE_RATE
        phase += 2.0 * math.pi * cf / SAMPLE_RATE
        scratch[i] = math.sin(phase + mod_idx * math.sin(mod_p)) * _env(
            i, n_s, 6.0, 80.0
        )
    scratch = _bandpass(scratch, 1350.0, 0.9)
    stab1 = _kalimba_pluck(360.0, 739.99, 105.0, seed=201, click=0.14)
    stab2 = _kalimba_pluck(360.0, 1046.50, 105.0, seed=202, click=0.10)
    _mix_into(out, scratch, 0.0, 0.88)
    _mix_into(out, stab1, 245.0, 0.85)
    _mix_into(out, stab2, 252.0, 0.80)
    return _to_pcm_scale(out)


def _synth_qc_good_game() -> list[float]:
    """Warm 4-string oud/marimba major-9th resolve over a soft palm pat."""
    out = _buf(820.0)
    _mix_into(out, _darbuka_doum(180.0, 125.0, 68.0, seed=211), 0.0, 0.48)
    chord = ((0.0, 293.66), (55.0, 440.00), (110.0, 554.37), (165.0, 659.25))
    for idx, (off, freq) in enumerate(chord):
        tone = _kalimba_pluck(620.0, freq, 195.0, seed=212 + idx, click=0.10)
        _mix_into(out, tone, off, 0.78 if idx < 3 else 0.92)
    return _to_pcm_scale(out)


def _synth_qc_qalo() -> list[float]:
    """Two sly tiptoe bass plucks, a finger snap, and a cheeky whistle glide."""
    out = _buf(740.0)
    p1 = _kalimba_pluck(140.0, 246.94, 48.0, seed=241, click=0.10)
    p2 = _kalimba_pluck(140.0, 277.18, 48.0, seed=242, click=0.10)
    _mix_into(out, p1, 0.0, 0.82)
    _mix_into(out, p2, 155.0, 0.88)
    _mix_into(out, _finger_snap(243), 310.0, 0.95)
    n_w = _ms(395.0)
    whistle = [0.0] * n_w
    phase = 0.0
    for i in range(n_w):
        u = i / max(1, n_w - 1)
        if u < 0.60:
            cf = 620.0 + (940.0 - 620.0) * (u / 0.60)
        else:
            cf = 940.0 - (940.0 - 815.0) * ((u - 0.60) / 0.40)
        cf += 7.0 * math.sin(2.0 * math.pi * 10.0 * i / SAMPLE_RATE)
        phase += 2.0 * math.pi * cf / SAMPLE_RATE
        whistle[i] = math.sin(phase) * _env(i, n_w, 22.0, 130.0)
    _mix_into(out, whistle, 325.0, 0.85)
    return _to_pcm_scale(out)


# C-468 D2, in table order. no_move is built by _build_no_move.
CLIPS = [
    Clip("your_turn", Source("casino", "Audio/dice-grab-1.ogg"), -4.0, 0.80),
    Clip("can_move", Source("casino", "Audio/die-throw-2.ogg"), 0.0, 0.80),
    Clip("no_move", Source("casino", "Audio/die-throw-4.ogg"), 0.0, 1.00),
    Clip(
        "step",
        Source("impact", "Audio/impactWood_light_002.ogg"),
        -8.0,
        0.16,
        cut_ms=150,
        fade_ms=20,
    ),
    Clip(
        "captured_other",
        Source("impact", "Audio/impactWood_heavy_000.ogg"),
        0.0,
        0.60,
    ),
    Clip(
        "captured_me",
        Source("impact", "Audio/impactPlank_medium_000.ogg"),
        -2.0,
        0.70,
        cut_ms=650,
        fade_ms=60,
    ),
    Clip("home", Source("casino", "Audio/chips-stack-1.ogg"), 0.0, 0.60),
    Clip(
        "win",
        Source("jingles", "Audio/Pizzicato jingles/jingles_PIZZI02.ogg"),
        0.0,
        1.50,
    ),
    Clip(
        "game_over",
        Source("jingles", "Audio/Pizzicato jingles/jingles_PIZZI13.ogg"),
        -3.0,
        1.20,
    ),
    Clip("die_land", Source("casino", "Audio/die-throw-1.ogg"), -6.0, 0.80),
    Clip(
        "gloat",
        Source("ogazuhl", "ogazuhl_sndfx/goblin_giggle.wav"),
        -3.0,
        1.00,
    ),
    # C-599 D2: a friend sitting down, the two-note pizzicato figure.
    Clip(
        "friend_joined",
        Source("jingles", "Audio/Pizzicato jingles/jingles_PIZZI00.ogg"),
        -3.0,
        0.80,
    ),
    # X-A11Y-1: distinct sound file per FeedbackCue (no two cues share a clip).
    # capture_seen is cut at the reference level; MainActivity.kt plays it at
    # half volume (C-588 D1).
    Clip("capture_seen", None, 0.0, 0.50, synth=_synth_capture_seen),
    Clip("enter", None, -2.0, 0.40, synth=_synth_enter),
    Clip("six", None, -1.0, 0.50, synth=_synth_six),
    Clip("timer_low", None, -6.0, 0.30, synth=_synth_timer_low),
    # X-A11Y-1 part 1 (order 776): the voice cues stop borrowing other clips.
    Clip("voice_ask", None, -4.0, 0.80, synth=_synth_voice_ask),
    Clip("voice_accepted", None, -4.0, 0.60, synth=_synth_voice_accepted),
    Clip("voice_on", None, -6.0, 0.35, synth=_synth_voice_on),
    Clip("voice_off", None, -6.0, 0.35, synth=_synth_voice_off),
    # X-A11Y-1 part 1b (order 777): the lobby and chat cues stop borrowing
    # your_turn and no_move.
    Clip("knock", None, -4.0, 0.70, synth=_synth_knock),
    Clip("start_asked", None, -4.0, 0.60, synth=_synth_start_asked),
    Clip("chat_refused", None, -6.0, 0.40, synth=_synth_chat_refused),
]

# Quick-chat bites: one dedicated clip per chat id (qc_race_me.wav,
# qc_sparrow.wav and qc_sakhnoo.wav are the owner's own voice recordings and
# are kept in res/raw untouched). No pizzicato,
# no bells, and no casino chips anywhere in the qc_ set. Every built bite is
# at most 1.2 s and sits 4 dB under the reference level so a chat line never
# drowns the turn cue.
QC_MIN_S = 0.2
QC_MAX_S = 1.2
QC_CLIPS = [
    Clip("qc_hi", None, -4.0, 0.50, synth=_synth_qc_hi),
    Clip("qc_good_luck", None, -4.0, 0.70, synth=_synth_qc_good_luck),
    Clip("qc_your_move", None, -4.0, 0.60, synth=_synth_qc_your_move),
    Clip("qc_nice", None, -4.0, 0.70, synth=_synth_qc_nice),
    Clip("qc_lucky", None, -4.0, 0.80, synth=_synth_qc_lucky),
    Clip("qc_oops", None, -4.0, 0.60, synth=_synth_qc_oops),
    Clip("qc_ha_ha", None, -4.0, 0.90, synth=_synth_qc_ha_ha),
    Clip("qc_revenge", None, -4.0, 0.90, synth=_synth_qc_revenge),
    Clip("qc_coming", None, -4.0, 0.80, synth=_synth_qc_coming),
    Clip("qc_back_home", None, -4.0, 0.80, synth=_synth_qc_back_home),
    Clip("qc_no_way", None, -4.0, 0.80, synth=_synth_qc_no_way),
    Clip("qc_good_game", None, -4.0, 0.95, synth=_synth_qc_good_game),
    Clip("qc_qalo", None, -4.0, 0.90, synth=_synth_qc_qalo),
    Clip(
        "qc_whose_are_you",
        Source("boing", ""),
        -4.0,
        0.90,
        cut_ms=780,
        fade_ms=80,
    ),
]

# C-468 D2 no_move: the throw, 40 ms of silence, then this impact.
NO_MOVE_IMPACT = Source("impact", "Audio/impactSoft_heavy_000.ogg")
NO_MOVE_GAP_MS = 40
NO_MOVE_IMPACT_CUT_MS = 350
NO_MOVE_IMPACT_FADE_MS = 30
NO_MOVE_IMPACT_DB = -6.0


class BuildError(Exception):
    pass


class LoudnessShortfall(BuildError):
    """A clip cannot reach its loudness target (amendment 3: lower
    REFERENCE_DBFS for the whole set, in 0.5 dB steps)."""


def _ms(ms: float) -> int:
    return int(round(ms * SAMPLE_RATE / 1000.0))


def _sha256(path: str) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def cache_dir() -> str:
    return os.environ.get("LUDO_SOUND_CACHE") or os.path.join(
        os.path.expanduser("~"), ".cache", "ludo-sounds"
    )


def fetch_pack(key: str) -> str:
    """Path of the pinned zip in the cache, downloading it when absent or
    when the cached file does not carry the pinned hash (D3 step 1)."""
    name, url, size, want, page = PACKS[key]
    directory = cache_dir()
    os.makedirs(directory, exist_ok=True)
    dest = os.path.join(directory, name)
    if os.path.isfile(dest) and _sha256(dest) == want:
        return dest
    print(f"downloading {name}")
    request = urllib.request.Request(
        url, headers={"User-Agent": FETCH_USER_AGENT, "Referer": page}
    )
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=name + ".part-")
    try:
        with os.fdopen(fd, "wb") as out, urllib.request.urlopen(
            request, timeout=120
        ) as resp:
            while True:
                block = resp.read(1 << 20)
                if not block:
                    break
                out.write(block)
        got = _sha256(tmp)
        if got != want:
            raise BuildError(
                f"sha256 mismatch for {name}: expected {want}, got {got}"
            )
        os.replace(tmp, dest)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)
    return dest


def decode(pack_path: str, member: str) -> list[float]:
    """The zip member or standalone file decoded to mono 16-bit 44.1 kHz
    samples (D3 step 2)."""
    if not pack_path.lower().endswith(".zip"):
        with open(pack_path, "rb") as f:
            data = f.read()
    else:
        with zipfile.ZipFile(pack_path) as z:
            data = z.read(member)
    proc = subprocess.run(
        [
            "ffmpeg", "-nostdin", "-v", "error", "-i", "pipe:0",
            "-ac", "1", "-ar", str(SAMPLE_RATE),
            "-f", "s16le", "-acodec", "pcm_s16le", "pipe:1",
        ],
        input=data,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if proc.returncode != 0:
        label = member or os.path.basename(pack_path)
        raise BuildError(
            f"ffmpeg failed on {label}: {proc.stderr.decode(errors='replace')}"
        )
    pcm = array.array("h")
    pcm.frombytes(proc.stdout)
    if sys.byteorder == "big":
        pcm.byteswap()
    return [float(v) for v in pcm]


def strip_leading_silence(x: list[float]) -> list[float]:
    """Drop samples before the first one at -40 dBFS or louder, keeping
    2 ms before it (D3 step 3)."""
    threshold = 32768.0 * 10.0 ** (ONSET_DBFS / 20.0)
    for i, v in enumerate(x):
        if abs(v) >= threshold:
            return x[max(0, i - _ms(ONSET_LEAD_MS)):]
    raise BuildError("source is silent")


def cut(x: list[float], ms: int) -> list[float]:
    return x[: _ms(ms)]


def fade_out(x: list[float], ms: float) -> list[float]:
    """Linear fade over the last `ms`, the final sample exactly 0."""
    n = min(_ms(ms), len(x))
    if n < 2:
        return x
    out = list(x)
    start = len(x) - n
    for k in range(n):
        out[start + k] = x[start + k] * (n - 1 - k) / (n - 1)
    return out


def gain(x: list[float], db: float) -> list[float]:
    g = 10.0 ** (db / 20.0)
    return [v * g for v in x]


def peak(x: list[float]) -> float:
    return max(abs(v) for v in x)


def loudness_db(x: list[float]) -> float:
    """The largest RMS over any 50 ms window, in dBFS. Windows step by 551
    samples and the last partial window is ignored (D3 step 4)."""
    best = 0.0
    for start in range(0, len(x) - WINDOW + 1, WINDOW_STEP):
        energy = math.fsum(v * v for v in x[start:start + WINDOW]) / WINDOW
        best = max(best, energy)
    if best == 0.0:
        raise BuildError("clip is silent")
    return 10.0 * math.log10(best / (32768.0 * 32768.0))


def _ceiling() -> float:
    # Whole sample units, rounded down, so int16 rounding cannot pass
    # -1.0 dBFS.
    return float(int(32768.0 * 10.0 ** (CEILING_DBFS / 20.0)))


def _under_ceiling(x: list[float]) -> bool:
    """True when the int16 rounding of every sample is within the ceiling
    (float noise of a few ulps above it is not an overshoot)."""
    return peak(x) < _ceiling() + 0.5


def limit(x: list[float]) -> tuple[list[float], float]:
    """Peak limiter at the ceiling: 2 ms look-ahead, instant attack, 50 ms
    exponential release, gain floor -9 dB. Returns the limited samples and
    the largest gain reduction in dB (a positive number). The caller checks
    the peak: a sample the floor leaves above the ceiling stays there."""
    ceiling = _ceiling()
    look = _ms(LIMIT_LOOKAHEAD_MS)
    keep = math.exp(-1.0 / (LIMIT_RELEASE_MS / 1000.0 * SAMPLE_RATE))
    floor = 10.0 ** (-LIMIT_MAX_REDUCTION_DB / 20.0)
    need = [min(1.0, ceiling / abs(v)) if v else 1.0 for v in x]
    out = []
    state = 1.0
    lowest = 1.0
    for i, v in enumerate(x):
        want = min(need[i:i + look + 1])
        state = min(want, 1.0 - (1.0 - state) * keep)
        state = max(state, floor)
        lowest = min(lowest, state)
        out.append(v * state)
    return out, -20.0 * math.log10(lowest)


def normalise_loudness(
    x: list[float], cue_id: str, target_db: float
) -> tuple[list[float], dict]:
    """Scale to `target_db` loudness under the peak ceiling. The pre-limiter
    gain starts at the target scaling and rises in 0.1 dB steps; the first
    step whose limited output has its peak under the ceiling, no more than
    9 dB of limiting and a loudness within 0.5 dB of the target wins
    (amendment 3). Returns the samples and a stats dict."""
    base = gain(x, target_db - loudness_db(x))
    best_seen = None
    for step in range(SEARCH_STEPS + 1):
        extra = step * SEARCH_STEP_DB
        # An attenuated source's -40 dBFS point moves later once scaled, so
        # step 3 is applied again at the output level (D3 acceptance: onset
        # within 15 ms of the written file).
        scaled = strip_leading_silence(gain(base, extra))
        if _under_ceiling(scaled):
            out, reduction = scaled, 0.0
        else:
            out, reduction = limit(scaled)
            if not _under_ceiling(out):
                break
        # Measure what will be written: the int16 rounding of the output.
        out = [float(max(-32768, min(32767, round(v)))) for v in out]
        got = loudness_db(out)
        if best_seen is None or got > best_seen:
            best_seen = got
        if abs(got - target_db) <= LOUDNESS_TOLERANCE_DB:
            return out, {
                "loudness": got,
                "target": target_db,
                "reduction": reduction,
                "pregain": extra,
            }
    raise LoudnessShortfall(
        f"{cue_id}: target {target_db:.2f} dBFS cannot be met under "
        f"{CEILING_DBFS} dBFS with at most {LIMIT_MAX_REDUCTION_DB:.0f} dB "
        f"of limiting; best is {best_seen:.2f} dBFS, short by "
        f"{target_db - best_seen:.2f} dB"
    )


def to_pcm16(x: list[float]) -> bytes:
    out = array.array("h")
    for v in x:
        out.append(max(-32768, min(32767, int(round(v)))))
    if sys.byteorder == "big":
        out.byteswap()
    return out.tobytes()


def wav_bytes(pcm: bytes) -> bytes:
    """RIFF/WAVE PCM mono 16-bit, a 44-byte header and no extra chunks."""
    buf = io.BytesIO()
    with wave.open(buf, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(SAMPLE_RATE)
        w.writeframes(pcm)
    return buf.getvalue()


def _build_no_move(clip: Clip, zips: dict[str, str]) -> list[float]:
    """The throw, 40 ms of silence, then the impact mixed 6 dB under the
    throw's own peak (C-468 D2)."""
    assert clip.source is not None
    throw = strip_leading_silence(decode(zips[clip.source.pack], clip.source.path))
    impact = strip_leading_silence(
        decode(zips[NO_MOVE_IMPACT.pack], NO_MOVE_IMPACT.path)
    )
    impact = fade_out(cut(impact, NO_MOVE_IMPACT_CUT_MS), NO_MOVE_IMPACT_FADE_MS)
    impact = gain(impact, NO_MOVE_IMPACT_DB - 20.0 * math.log10(peak(impact) / peak(throw)))
    offset = len(throw) + _ms(NO_MOVE_GAP_MS)
    mix = list(throw) + [0.0] * (offset + len(impact) - len(throw))
    for i, v in enumerate(impact):
        mix[offset + i] += v
    return mix


def build_clip(clip: Clip, zips: dict[str, str]) -> tuple[bytes, dict]:
    """The WAV bytes and a stats dict (loudness, target, limiter)."""
    if clip.cue_id == "no_move":
        x = _build_no_move(clip, zips)
        named_fade_ends = True
    elif clip.synth is not None:
        x = strip_leading_silence(clip.synth())
        named_fade_ends = False
        if clip.cut_ms is not None:
            x = cut(x, clip.cut_ms)
        if clip.fade_ms is not None:
            x = fade_out(x, clip.fade_ms)
            named_fade_ends = True
    else:
        assert clip.source is not None
        x = strip_leading_silence(decode(zips[clip.source.pack], clip.source.path))
        named_fade_ends = False
        if clip.cut_ms is not None:
            x = cut(x, clip.cut_ms)
        if clip.fade_ms is not None:
            x = fade_out(x, clip.fade_ms)
            named_fade_ends = True
    if not named_fade_ends:
        x = fade_out(x, TAIL_FADE_MS)
    seconds = len(x) / SAMPLE_RATE
    if seconds > clip.max_s:
        raise BuildError(
            f"{clip.cue_id}: {seconds:.3f} s exceeds its {clip.max_s:.2f} s maximum"
        )
    target = REFERENCE_DBFS + clip.trim_db
    x, stats = normalise_loudness(x, clip.cue_id, target)
    return wav_bytes(to_pcm16(x)), stats


def write_atomic(path: str, data: bytes) -> None:
    directory = os.path.dirname(path)
    fd, tmp = tempfile.mkstemp(dir=directory, prefix=".fb-", suffix=".part")
    try:
        with os.fdopen(fd, "wb") as f:
            f.write(data)
        os.chmod(tmp, 0o644)
        os.replace(tmp, path)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def main() -> int:
    try:
        zips = {key: fetch_pack(key) for key in PACKS}
    except (BuildError, OSError) as e:
        print(f"build_feedback_sounds: {e}", file=sys.stderr)
        return 1
    # Build every clip before writing any (D3 step 6), and report every
    # clip that fails, not just the first.
    built = []
    failures = []
    for c in CLIPS + QC_CLIPS:
        try:
            name = c.cue_id if c.cue_id.startswith("qc_") else "fb_" + c.cue_id
            data, st = build_clip(c, zips)
            if name.startswith("qc_"):
                with wave.open(io.BytesIO(data)) as w:
                    seconds = w.getnframes() / w.getframerate()
                if not QC_MIN_S <= seconds <= QC_MAX_S:
                    raise BuildError(
                        f"{name}: {seconds:.3f} s is outside "
                        f"{QC_MIN_S} to {QC_MAX_S} s"
                    )
            built.append((name, data, st))
        except BuildError as e:
            failures.append(str(e))
    if failures:
        for f in failures:
            print(f"build_feedback_sounds: {f}", file=sys.stderr)
        return 1
    os.makedirs(OUT_DIR, exist_ok=True)
    print(f"reference level {REFERENCE_DBFS:.1f} dBFS")
    for name, data, st in built:
        write_atomic(os.path.join(OUT_DIR, f"{name}.wav"), data)
        print(
            f"{name}.wav  {len(data)} bytes  loudness "
            f"{st['loudness']:.2f} dBFS (target {st['target']:.2f}), "
            f"pre-gain +{st['pregain']:.1f} dB, "
            f"limiter {st['reduction']:.2f} dB"
        )
    return 0


if __name__ == "__main__":
    sys.exit(main())
