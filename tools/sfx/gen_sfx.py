#!/usr/bin/env python3
"""Deterministic retro SFX generator for Derelict (#20).

sfxr-style synthesis using only the standard library: a tone (square / saw /
sine / noise) with an exponential frequency slide, optional vibrato and
arpeggio steps, a punchy attack/sustain/decay envelope and a one-pole low-pass.
Each sound mixes one or more such voices at time offsets. Every voice has a
fixed noise seed, so running this twice writes byte-identical files.

Writes 16-bit mono 44.1 kHz WAVs to assets/sfx/ (relative to the repo root).
Run: python3 tools/sfx/gen_sfx.py
"""

import math
import os
import random
import struct
import wave

RATE = 44100
OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "assets", "sfx")


def voice(wave_type, f0, f1=None, attack=0.0, sustain=0.05, decay=0.1, punch=0.0, duty=0.5,
          vib_depth=0.0, vib_freq=0.0, arp=None, lpf=1.0, vol=1.0, seed=1):
    """One sfxr-style voice. f1 is the end frequency (exponential slide).
    arp: list of (time_s, freq_multiplier) steps applied on top of the slide.
    lpf: one-pole low-pass coefficient in (0, 1]; 1 = off."""
    if f1 is None:
        f1 = f0
    n = int((attack + sustain + decay) * RATE)
    rng = random.Random(seed)
    out = [0.0] * n
    phase = 0.0
    noise_val = rng.uniform(-1.0, 1.0)
    lp = 0.0
    arp = sorted(arp or [])
    for i in range(n):
        t = i / RATE
        frac = i / max(n - 1, 1)
        f = f0 * (f1 / f0) ** frac
        mult = 1.0
        for at, m in arp:
            if t >= at:
                mult = m
        f *= mult
        if vib_depth > 0.0:
            f *= 1.0 + vib_depth * math.sin(2.0 * math.pi * vib_freq * t)
        prev = phase
        phase = (phase + f / RATE) % 1.0
        if wave_type == "square":
            s = 1.0 if phase < duty else -1.0
        elif wave_type == "saw":
            s = 2.0 * phase - 1.0
        elif wave_type == "sine":
            s = math.sin(2.0 * math.pi * phase)
        else:  # noise: sample-and-hold, a new value every half period
            if (phase < prev) or (prev < 0.5 <= phase):
                noise_val = rng.uniform(-1.0, 1.0)
            s = noise_val
        # envelope
        if t < attack:
            env = t / attack
        elif t < attack + sustain:
            env = 1.0 + punch * (1.0 - (t - attack) / sustain)
        else:
            env = 1.0 - (t - attack - sustain) / decay
        lp += lpf * (s - lp)
        out[i] = lp * max(env, 0.0) * vol
    return out


def mix(parts, peak=0.8):
    """parts: list of (offset_s, samples). Normalises to `peak` and fades the last 3 ms."""
    length = max(int(off * RATE) + len(s) for off, s in parts)
    buf = [0.0] * length
    for off, s in parts:
        o = int(off * RATE)
        for i, v in enumerate(s):
            buf[o + i] += v
    m = max(abs(v) for v in buf) or 1.0
    g = peak / m
    fade = min(int(0.003 * RATE), length)
    for i in range(length):
        buf[i] *= g
        k = length - 1 - i
        if k < fade:
            buf[i] *= k / fade
    return buf


def write(name, samples):
    path = os.path.join(OUT_DIR, name + ".wav")
    frames = b"".join(struct.pack("<h", int(round(max(-1.0, min(1.0, v)) * 32767))) for v in samples)
    with wave.open(path, "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(RATE)
        w.writeframes(frames)


def notes(freqs, step, wave_type="square", decay=0.06, vol=1.0, duty=0.5, seed=1):
    return [(i * step, voice(wave_type, f, sustain=step * 0.7, decay=decay, duty=duty, vol=vol, seed=seed + i))
            for i, f in enumerate(freqs)]


def drone_loop():
    """4 s seamless loop: low partials at whole cycles per loop plus a slow 0.25 Hz swell. No fade, so it loops cleanly."""
    dur = 4
    n = RATE * dur
    parts = [(55.0, 1.0), (58.25, 0.7), (82.5, 0.45), (110.0, 0.25), (27.5, 0.6)]
    out = []
    for i in range(n):
        t = i / RATE
        v = sum(a * math.sin(2.0 * math.pi * f * t) for f, a in parts)
        v *= 0.75 + 0.25 * math.sin(2.0 * math.pi * 0.25 * t)
        out.append(v)
    m = max(abs(v) for v in out)
    return [v * 0.6 / m for v in out]


def stalker_breath_loop():
    """4 s seamless loop for the stalker's dread cue (#141): a sub-bass drone (every partial a whole number of
    cycles per loop) under two slow, wet breaths (low-passed noise swelling with sin^2, zero at the seam)."""
    dur = 4
    n = RATE * dur
    parts = [(36.75, 1.0), (41.25, 0.6), (73.5, 0.3), (18.5, 0.5)]
    rng = random.Random(381)
    lp = 0.0
    lp2 = 0.0
    out = []
    for i in range(n):
        t = i / RATE
        drone = sum(a * math.sin(2.0 * math.pi * f * t) for f, a in parts)
        drone *= 0.8 + 0.2 * math.sin(2.0 * math.pi * 0.5 * t)
        breath_env = math.sin(math.pi * t / 2.0) ** 2  # two breaths per loop, silent at 0, 2 and 4 s
        inhale = (t % 2.0) < 0.9  # the in-breath is brighter than the out-breath
        lp += (0.05 if inhale else 0.02) * (rng.uniform(-1.0, 1.0) - lp)
        lp2 += 0.3 * (lp - lp2)
        out.append(drone * 0.55 + lp2 * breath_env * 9.0)
    m = max(abs(v) for v in out)
    return [v * 0.7 / m for v in out]


def space_pad_loop():
    """8 s seamless loop for the space map (#330): a soft A minor add9 pad of detuned sine and triangle voices.
    Every partial has a whole number of cycles per loop (frequencies are multiples of 1/8 Hz) and the 0.125 Hz swell is
    one cycle per loop, so the first and last samples meet with no click. Fully deterministic (no random numbers)."""
    dur = 8
    n = RATE * dur
    # (frequency Hz, amplitude, triangle share): a root, fifth, octave, minor third and ninth, each with a detuned twin
    voices = [(110.0, 1.0, 0.0), (110.25, 0.7, 0.3), (165.0, 0.55, 0.0), (164.75, 0.4, 0.3),
              (220.0, 0.5, 0.5), (220.375, 0.35, 0.5), (262.0, 0.3, 0.6), (261.75, 0.2, 0.6), (330.0, 0.25, 0.4),
              (494.0, 0.12, 0.0)]
    out = []
    for i in range(n):
        t = i / RATE
        v = 0.0
        for f, a, tri in voices:
            ph = 2.0 * math.pi * f * t
            v += a * ((1.0 - tri) * math.sin(ph) + tri * (2.0 / math.pi) * math.asin(math.sin(ph)))
        v *= 0.7 + 0.3 * (0.5 - 0.5 * math.cos(2.0 * math.pi * t / dur))  # slow swell, equal at 0 and 8 s
        out.append(v)
    m = max(abs(v) for v in out)
    return [v * 0.6 / m for v in out]


def boss_theme_loop():
    """16 s seamless loop for the captain fight (#331): A minor, a low pulse (one 55 Hz thump per half second) under a
    cold A minor bed and a slow rising line of eight held notes (A C D E F A B C). Every frequency is a multiple of
    1/16 Hz (whole cycles per loop), each thump and note starts and ends at zero amplitude, so the seam is clean.
    No random numbers: byte-identical on every run."""
    dur = 16
    n = RATE * dur
    beat = 0.5
    line = [220.0, 261.5, 293.5, 330.0, 349.25, 440.0, 494.0, 523.25]  # 2 s each
    bed = [(110.0, 0.5), (130.5, 0.35), (165.0, 0.3)]
    out = []
    for i in range(n):
        t = i / RATE
        bt = t % beat  # time since the last pulse
        thump = math.sin(2.0 * math.pi * 55.0 * t) * (1.0 - math.exp(-bt / 0.008)) * math.exp(-bt / 0.16)
        v = thump * 1.0
        swell = 0.5 - 0.5 * math.cos(2.0 * math.pi * t / dur)  # the tension builds to mid loop and falls back
        v += swell * 0.25 * sum(a * math.sin(2.0 * math.pi * f * t) for f, a in bed)
        k = int(t // 2.0)
        nt = t - k * 2.0
        env = math.sin(math.pi * nt / 2.0) ** 2  # each held note swells and fades, zero at both ends
        f = line[k]
        v += 0.3 * env * (0.6 + 0.4 * swell) * (math.sin(2.0 * math.pi * f * t) + 0.3 * math.sin(2.0 * math.pi * 2.0 * f * t))
        out.append(v)
    m = max(abs(v) for v in out)
    return [v * 0.6 / m for v in out]


SOUNDS = {
    # --- player gun ---
    "shot": lambda: mix([
        (0.0, voice("noise", 1800, 300, sustain=0.02, decay=0.13, punch=0.6, vol=1.0, seed=11)),
        (0.0, voice("square", 520, 110, sustain=0.01, decay=0.09, punch=0.5, duty=0.3, vol=0.5, seed=12)),
    ], 0.85),
    "empty_click": lambda: mix([
        (0.0, voice("square", 2200, 1800, sustain=0.004, decay=0.02, duty=0.2, seed=21)),
        (0.0, voice("noise", 6000, 4000, sustain=0.002, decay=0.015, vol=0.5, seed=22)),
    ], 0.6),
    "reload_start": lambda: mix([
        (0.0, voice("noise", 3000, 1500, sustain=0.005, decay=0.03, seed=31)),
        (0.07, voice("square", 420, 300, sustain=0.01, decay=0.05, duty=0.25, vol=0.7, seed=32)),
    ], 0.6),
    "reload_finish": lambda: mix([
        (0.0, voice("square", 380, 520, sustain=0.01, decay=0.04, duty=0.25, vol=0.7, seed=41)),
        (0.08, voice("noise", 4200, 2500, sustain=0.006, decay=0.035, seed=42)),
        (0.08, voice("square", 900, 700, sustain=0.005, decay=0.03, duty=0.2, vol=0.5, seed=43)),
    ], 0.65),
    # --- meds (#32) ---
    "med_start": lambda: mix([
        (0.0, voice("noise", 2500, 1200, sustain=0.01, decay=0.05, vol=0.6, seed=141)),
        (0.05, voice("sine", 330, 440, sustain=0.03, decay=0.07, vol=0.7, seed=142)),
    ], 0.55),
    "med_done": lambda: mix([
        (0.0, voice("sine", 523, 523, sustain=0.05, decay=0.08, vol=0.8, seed=151)),
        (0.09, voice("sine", 659, 659, sustain=0.05, decay=0.08, vol=0.8, seed=152)),
        (0.18, voice("sine", 784, 784, sustain=0.06, decay=0.14, vol=0.8, seed=153)),
    ], 0.6),
    "med_cancel": lambda: mix([
        (0.0, voice("square", 400, 180, sustain=0.02, decay=0.1, duty=0.3, vol=0.6, seed=161)),
    ], 0.5),
    # --- grenades (#42) ---
    "explosion": lambda: mix([
        (0.0, voice("noise", 2200, 120, sustain=0.05, decay=0.45, punch=0.8, lpf=0.5, vol=1.0, seed=241)),
        (0.0, voice("saw", 90, 35, sustain=0.08, decay=0.4, lpf=0.25, vol=0.9, seed=242)),
        (0.0, voice("square", 400, 80, sustain=0.01, decay=0.1, punch=0.5, duty=0.3, vol=0.5, seed=243)),
    ], 0.95),
    # --- world impacts ---
    "impact_wall": lambda: mix([
        (0.0, voice("noise", 4500, 1200, sustain=0.006, decay=0.07, punch=0.4, seed=51)),
    ], 0.5),
    "hit_dummy": lambda: mix([
        (0.0, voice("square", 420, 140, sustain=0.01, decay=0.08, punch=0.5, duty=0.4, seed=61)),
        (0.0, voice("noise", 1200, 500, sustain=0.005, decay=0.05, vol=0.5, seed=62)),
    ], 0.7),
    "dummy_death": lambda: mix([
        (0.0, voice("noise", 900, 70, sustain=0.05, decay=0.42, punch=0.8, seed=71)),
        (0.0, voice("square", 260, 45, sustain=0.03, decay=0.35, duty=0.5, vol=0.5, seed=72)),
    ], 0.85),
    # --- player body ---
    "player_hurt": lambda: mix([
        (0.0, voice("saw", 520, 210, sustain=0.03, decay=0.14, punch=0.4, vib_depth=0.08, vib_freq=40, seed=81)),
        (0.0, voice("noise", 1500, 600, sustain=0.01, decay=0.05, vol=0.4, seed=82)),
    ], 0.75),
    "player_death": lambda: mix([
        (0.0, voice("saw", 440, 40, sustain=0.15, decay=0.75, punch=0.3, vib_depth=0.1, vib_freq=12, lpf=0.5, seed=91)),
        (0.0, voice("noise", 600, 60, sustain=0.05, decay=0.5, vol=0.4, seed=92)),
    ], 0.85),
    # --- low health (#776) ---
    # A heartbeat double thump, then a soft two-partial tone that still carries on small speakers.
    "low_health": lambda: mix([
        (0.0, voice("sine", 130, 55, attack=0.004, sustain=0.03, decay=0.11, punch=0.5, seed=391)),
        (0.19, voice("sine", 110, 48, attack=0.004, sustain=0.03, decay=0.13, punch=0.4, vol=0.8, seed=392)),
        (0.4, voice("sine", 660, attack=0.03, sustain=0.07, decay=0.2, vol=0.3, seed=393)),
        (0.4, voice("sine", 990, attack=0.03, sustain=0.07, decay=0.14, vol=0.1, seed=394)),
    ], 0.75),
    "jump": lambda: mix([
        (0.0, voice("square", 240, 620, sustain=0.03, decay=0.1, duty=0.25, seed=101)),
    ], 0.45),
    "land": lambda: mix([
        (0.0, voice("noise", 500, 90, sustain=0.01, decay=0.08, punch=0.5, seed=111)),
        (0.0, voice("square", 130, 60, sustain=0.005, decay=0.05, duty=0.5, vol=0.5, seed=112)),
    ], 0.6),
    "step": lambda: mix([
        (0.0, voice("noise", 800, 300, sustain=0.004, decay=0.03, lpf=0.6, seed=121)),
    ], 0.35),
    "ladder": lambda: mix([
        (0.0, voice("square", 1150, 950, sustain=0.004, decay=0.03, duty=0.15, vol=0.6, seed=131)),
        (0.0, voice("noise", 2500, 1800, sustain=0.003, decay=0.02, vol=0.5, seed=132)),
    ], 0.35),
    # --- inventory ---
    "inv_pickup": lambda: mix([
        (0.0, voice("square", 480, 920, sustain=0.015, decay=0.045, duty=0.3, seed=141)),
    ], 0.4),
    "inv_place": lambda: mix([
        (0.0, voice("square", 760, 360, sustain=0.012, decay=0.05, duty=0.3, seed=151)),
        (0.02, voice("noise", 900, 400, sustain=0.004, decay=0.03, vol=0.6, seed=152)),
    ], 0.45),
    # --- raid ---
    "timer_warning": lambda: mix(notes([880, 660, 880, 660], 0.12, duty=0.5, seed=161), 0.55),
    "timer_tick": lambda: mix([
        (0.0, voice("square", 1320, sustain=0.03, decay=0.03, duty=0.5, seed=171)),
    ], 0.45),
    "extract_tick": lambda: mix([
        (0.0, voice("sine", 660, 700, sustain=0.03, decay=0.06, seed=181)),
        (0.0, voice("square", 1320, sustain=0.01, decay=0.03, duty=0.25, vol=0.2, seed=182)),
    ], 0.45),
    "extract_success": lambda: mix(notes([523.25, 659.25, 783.99, 1046.5], 0.09, duty=0.5, decay=0.08, seed=191)
                                    + [(0.36, voice("square", 1046.5, sustain=0.12, decay=0.3, duty=0.5,
                                                    vib_depth=0.01, vib_freq=6, seed=195))], 0.7),
    "sting": lambda: mix(notes([392.0, 311.13, 261.63], 0.16, wave_type="saw", decay=0.1, seed=201)
                         + [(0.48, voice("saw", 261.63, 130.81, sustain=0.2, decay=0.45, lpf=0.4,
                                          vib_depth=0.02, vib_freq=5, seed=204)),
                            (0.48, voice("square", 130.81, 65.41, sustain=0.2, decay=0.45, duty=0.5,
                                          vol=0.6, seed=205))], 0.8),
    "power_switch": lambda: mix([
        (0.0, voice("noise", 3500, 1200, sustain=0.006, decay=0.04, punch=0.5, seed=211)),
        (0.0, voice("square", 300, 180, sustain=0.01, decay=0.04, duty=0.3, vol=0.6, seed=212)),
        (0.06, voice("saw", 55, 110, attack=0.05, sustain=0.15, decay=0.2, lpf=0.3, vol=0.8, seed=213)),
    ], 0.7),
    # --- loot ---
    # Container lid: a short creak and a thunk. Played lower-pitched for closing.
    "loot_open": lambda: mix([
        (0.0, voice("square", 220, 330, sustain=0.03, decay=0.06, duty=0.25, lpf=0.5, vol=0.6, seed=221)),
        (0.05, voice("noise", 1800, 600, sustain=0.008, decay=0.05, punch=0.3, seed=222)),
        (0.05, voice("square", 140, 90, sustain=0.01, decay=0.06, duty=0.5, vol=0.7, seed=223)),
    ], 0.55),
    # --- crawler (#43) ---
    # Skitter: a dry clatter of tiny chitin taps, played every 0.25 s while it moves.
    "crawler_skitter": lambda: mix([
        (0.0, voice("noise", 5200, 3800, sustain=0.003, decay=0.018, vol=0.7, seed=231)),
        (0.03, voice("noise", 4600, 3200, sustain=0.003, decay=0.018, vol=0.6, seed=232)),
        (0.055, voice("square", 1900, 1500, sustain=0.002, decay=0.015, duty=0.15, vol=0.4, seed=233)),
    ], 0.35),
    # Screech: a rising, warbling shriek when it notices you.
    "crawler_screech": lambda: mix([
        (0.0, voice("saw", 700, 1900, attack=0.02, sustain=0.12, decay=0.16, vib_depth=0.12, vib_freq=34, lpf=0.7, seed=241)),
        (0.0, voice("noise", 3000, 5000, attack=0.02, sustain=0.08, decay=0.12, vol=0.35, seed=242)),
    ], 0.7),
    # --- flashlight (#61) ---
    # Click: a tight plastic switch snap.
    "flashlight_click": lambda: mix([
        (0.0, voice("noise", 4200, 2600, sustain=0.003, decay=0.02, punch=0.4, seed=251)),
        (0.0, voice("square", 1400, 900, sustain=0.004, decay=0.02, duty=0.2, vol=0.5, seed=252)),
    ], 0.5),
    # --- melee (#136) ---
    # Slash: a short, soft knife swish (played quietly, at the movement-sound level).
    "melee_slash": lambda: mix([
        (0.0, voice("noise", 2400, 6200, attack=0.015, sustain=0.03, decay=0.07, lpf=0.45, seed=381)),
        (0.05, voice("noise", 1200, 600, sustain=0.008, decay=0.04, punch=0.3, lpf=0.5, vol=0.4, seed=382)),
    ], 0.5),
    # --- raid ambience (#54) ---
    # Drone: a 4 s seamless loop (every partial has a whole number of cycles in the loop, so no click at the seam).
    "ambient_drone": lambda: drone_loop(),
    # Eerie one-shots: cave-style, low and slow.
    "eerie_groan": lambda: mix([
        (0.0, voice("saw", 78, 46, attack=0.35, sustain=0.5, decay=0.9, vib_depth=0.04, vib_freq=3.5, lpf=0.06, seed=261)),
        (0.1, voice("sine", 39, 30, attack=0.3, sustain=0.5, decay=0.8, vol=0.8, seed=262)),
    ], 0.7),
    "eerie_creak": lambda: mix([
        (0.0, voice("square", 310, 150, attack=0.05, sustain=0.45, decay=0.35, duty=0.12, vib_depth=0.18, vib_freq=21, lpf=0.18, seed=271)),
        (0.0, voice("noise", 900, 400, attack=0.05, sustain=0.4, decay=0.3, vol=0.3, lpf=0.3, seed=272)),
    ], 0.55),
    "eerie_thud": lambda: mix([
        (0.0, voice("sine", 70, 28, sustain=0.03, decay=0.5, punch=0.5, seed=281)),
        (0.0, voice("noise", 600, 150, sustain=0.01, decay=0.2, lpf=0.15, vol=0.6, seed=282)),
    ], 0.75),
    "eerie_hiss": lambda: mix([
        (0.0, voice("noise", 7000, 4000, attack=0.45, sustain=0.5, decay=0.7, lpf=0.5, seed=291)),
        (0.2, voice("noise", 5000, 3000, attack=0.3, sustain=0.3, decay=0.5, lpf=0.35, vol=0.5, seed=292)),
    ], 0.4),
    "eerie_clank": lambda: mix([
        (0.0, voice("square", 820, 690, sustain=0.01, decay=0.25, duty=0.3, lpf=0.2, vol=0.7, seed=301)),
        (0.0, voice("noise", 2500, 900, sustain=0.005, decay=0.06, lpf=0.3, seed=302)),
        (0.45, voice("square", 640, 560, sustain=0.01, decay=0.3, duty=0.3, lpf=0.15, vol=0.4, seed=303)),
    ], 0.5),
    # Crackle: a failing light's sputter.
    "spark_crackle": lambda: mix([
        (0.0, voice("noise", 5000, 3000, sustain=0.004, decay=0.02, punch=0.5, seed=311)),
        (0.04, voice("noise", 4200, 2500, sustain=0.003, decay=0.015, vol=0.7, seed=312)),
        (0.075, voice("noise", 5600, 3500, sustain=0.002, decay=0.025, vol=0.5, seed=313)),
    ], 0.5),
    # --- doors (#45) ---
    # Open: a pneumatic hiss over a rising servo whine, then a clunk as it locks open.
    "door_open": lambda: mix([
        (0.0, voice("noise", 2400, 900, attack=0.01, sustain=0.12, decay=0.1, lpf=0.6, vol=0.5, seed=261)),
        (0.0, voice("saw", 90, 180, attack=0.02, sustain=0.16, decay=0.06, lpf=0.35, vol=0.8, seed=262)),
        (0.24, voice("square", 120, 70, sustain=0.01, decay=0.07, duty=0.5, vol=0.7, seed=263)),
    ], 0.6),
    # Close: the servo falling, then a heavy thud as it seals.
    "door_close": lambda: mix([
        (0.0, voice("saw", 180, 90, attack=0.02, sustain=0.16, decay=0.06, lpf=0.35, vol=0.8, seed=271)),
        (0.0, voice("noise", 1600, 700, attack=0.01, sustain=0.1, decay=0.08, lpf=0.5, vol=0.4, seed=272)),
        (0.24, voice("noise", 900, 200, sustain=0.01, decay=0.1, punch=0.5, lpf=0.5, seed=273)),
        (0.24, voice("square", 80, 45, sustain=0.02, decay=0.12, duty=0.5, vol=0.8, seed=274)),
    ], 0.65),
    # --- infested captain (#34), heard map-wide ---
    # Step: a heavy, wet thump of a big body on the deck plates.
    "boss_step": lambda: mix([
        (0.0, voice("sine", 62, 38, sustain=0.02, decay=0.16, punch=0.6, seed=321)),
        (0.0, voice("noise", 700, 220, sustain=0.01, decay=0.08, lpf=0.25, vol=0.5, seed=322)),
    ], 0.6),
    # Growl: a low, wavering throat rumble while it stalks.
    "boss_growl": lambda: mix([
        (0.0, voice("saw", 96, 70, attack=0.12, sustain=0.45, decay=0.4, vib_depth=0.08, vib_freq=9, lpf=0.1, seed=331)),
        (0.05, voice("noise", 500, 260, attack=0.1, sustain=0.4, decay=0.35, lpf=0.15, vol=0.45, seed=332)),
    ], 0.7),
    # Roar: phase changes and death, a long falling bellow.
    "boss_roar": lambda: mix([
        (0.0, voice("saw", 180, 60, attack=0.05, sustain=0.6, decay=0.6, vib_depth=0.1, vib_freq=14, lpf=0.18, seed=341)),
        (0.0, voice("square", 90, 40, attack=0.05, sustain=0.6, decay=0.6, duty=0.3, lpf=0.12, vol=0.6, seed=342)),
        (0.0, voice("noise", 1800, 500, attack=0.05, sustain=0.5, decay=0.5, lpf=0.3, vol=0.4, seed=343)),
    ], 0.8),
    # Swipe: a fast claw whoosh.
    "boss_swipe": lambda: mix([
        (0.0, voice("noise", 1800, 5200, attack=0.03, sustain=0.05, decay=0.1, lpf=0.5, seed=351)),
        (0.08, voice("noise", 900, 300, sustain=0.01, decay=0.06, punch=0.5, vol=0.6, seed=352)),
    ], 0.6),
    # Charge wind-up: a rising, building snarl over the 0.6 s telegraph.
    "boss_charge": lambda: mix([
        (0.0, voice("saw", 110, 420, attack=0.1, sustain=0.4, decay=0.15, vib_depth=0.06, vib_freq=18, lpf=0.25, seed=361)),
        (0.0, voice("noise", 600, 2400, attack=0.1, sustain=0.4, decay=0.15, lpf=0.3, vol=0.5, seed=362)),
    ], 0.75),
    # Spit: a wet hork and a bubbling lob.
    "boss_spit": lambda: mix([
        (0.0, voice("noise", 2600, 900, sustain=0.03, decay=0.08, lpf=0.5, vol=0.8, seed=371)),
        (0.03, voice("sine", 300, 700, sustain=0.05, decay=0.1, vib_depth=0.2, vib_freq=40, vol=0.6, seed=372)),
    ], 0.6),
    # --- stalker (#141) ---
    # Breath: a 4 s loop, a low drone and slow breathing; StalkerDread raises it as the stalker gets near.
    "stalker_breath": lambda: stalker_breath_loop(),
    # --- space map (#330) ---
    "space_pad": lambda: space_pad_loop(),
    # --- captain fight (#331) ---
    "boss_theme": lambda: boss_theme_loop(),
    # jet_thrust (#201) is not here: tools/sfx/gen_jet.gd writes it (no Python needed).
}


def main():
    os.makedirs(OUT_DIR, exist_ok=True)
    for name in sorted(SOUNDS):
        write(name, SOUNDS[name]())
        print("wrote assets/sfx/%s.wav" % name)


if __name__ == "__main__":
    main()
