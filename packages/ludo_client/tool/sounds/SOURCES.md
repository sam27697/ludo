# Feedback sound sources

Every clip in `android/app/src/main/res/raw/fb_*.wav` is cut from three
Kenney packs and one OpenGameArt pack by `tool/build_feedback_sounds.py`
(C-468 D1-D3, C-665). The packs are downloaded into `$LUDO_SOUND_CACHE` (default `~/.cache/ludo-sounds`),
never committed, and checked against a pinned sha256:

| Pack | Archive | sha256 |
|---|---|---|
| Casino Audio 1.1 | `kenney_casino-audio.zip` | `f36250766ac5bc378c13708ddf12a23a8e54a3251f8d482c7536e51b5dbafa18` |
| Impact Sounds | `kenney_impact-sounds.zip` | `029d734af1582474edf3a694d1b0cebc97c1c152f2f39fa34d4c2bafc5de77f8` |
| Music Jingles | `kenney_music-jingles.zip` | `b729ba57959bd58793d2c5cafa348aaf2655d354f3da35ec4729e03ec77197b8` |
| Ogazuhl sound effects (OpenGameArt, by "yd") | `ogazuhl_sndfx_0.zip`, 1136773 bytes | `fffc38a60edee2541962a9ead3b2bcb90a3c167c71724b22264d6996d155b3f8` |

Pack pages, sent as the `Referer` of each download together with a browser
`User-Agent` (both hosts answer a bare request with a redirect to an HTML
page, C-665 L2): `https://kenney.nl/assets/casino-audio`,
`https://kenney.nl/assets/impact-sounds`,
`https://kenney.nl/assets/music-jingles`,
`https://opengameart.org/content/ogazuhl-sound-effects`.

Licence of every pack: CC0 1.0,
`https://creativecommons.org/publicdomain/zero/1.0/`. The Kenney packs' own
`License.txt` files are in `LICENSE-kenney.txt`. The Ogazuhl archive has no
licence file; its licence is the page's statement, read on 2026-11-17: the
page lists `License(s): CC0` and the uploader line reads "All CC0 -
Uploader: yd".

## Operations common to every clip

1. Decode to mono, 16-bit, 44100 Hz PCM.
2. Drop the samples before the first one at or above -40 dBFS, keeping
   2 ms before it.
3. The cuts, fades and mixes in the table.
4. A clip with no named closing fade gets a 15 ms linear fade-out to zero.
5. Normalise by loudness, not peak (C-468 D3 step 4, amendments 1 to 3).
   Loudness is the largest RMS over any 50 ms window (2205 samples,
   windows stepped by 551, the last partial window ignored). The target is
   the reference level R plus the clip's trim, with R = -19.0 dBFS (the
   `REFERENCE_DBFS` constant in the script, printed on every run). The
   pre-limiter gain starts at the target scaling and rises in 0.1 dB
   steps until the output is within 0.5 dB of the target. Where the peak
   would pass -1.0 dBFS, a deterministic limiter holds it there: 2 ms
   look-ahead, instant attack, 50 ms exponential release, at most 9 dB of
   gain reduction. Step 2 is applied again at the output level so the
   written file starts within 15 ms of its first sound.

## Clips

| Cue id | Pack | File in the zip | Operations | Trim (on R) | Licence |
|---|---|---|---|---|---|
| `your_turn` | Casino Audio | `Audio/dice-grab-1.ogg` | none beyond the common steps | -4 dB | CC0 1.0 |
| `can_move` | Casino Audio | `Audio/die-throw-2.ogg` | none beyond the common steps | 0 dB | CC0 1.0 |
| `no_move` | Casino Audio, Impact Sounds | `Audio/die-throw-4.ogg`, then `Audio/impactSoft_heavy_000.ogg` | the throw, 40 ms of silence, then the impact cut to its first 350 ms with a 30 ms fade-out, its peak 6 dB under the throw's peak, mixed in | 0 dB | CC0 1.0 |
| `step` | Impact Sounds | `Audio/impactWood_light_002.ogg` | first 150 ms, 20 ms fade-out | -8 dB | CC0 1.0 |
| `captured_other` | Impact Sounds | `Audio/impactWood_heavy_000.ogg` | none beyond the common steps | 0 dB | CC0 1.0 |
| `captured_me` | Impact Sounds | `Audio/impactPlank_medium_000.ogg` | first 650 ms, 60 ms fade-out | -2 dB | CC0 1.0 |
| `home` | Casino Audio | `Audio/chips-stack-1.ogg` | none beyond the common steps | 0 dB | CC0 1.0 |
| `win` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI02.ogg` | none beyond the common steps | 0 dB | CC0 1.0 |
| `game_over` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI13.ogg` | none beyond the common steps | -3 dB | CC0 1.0 |
| `die_land` | Casino Audio | `Audio/die-throw-1.ogg` | none beyond the common steps | -6 dB | CC0 1.0 |
| `gloat` | Ogazuhl sound effects | `ogazuhl_sndfx/goblin_giggle.wav` | none beyond the common steps (a WAV member, decoded the same way; 0.561 s) | -3 dB | CC0 (page statement) |
| `friend_joined` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI00.ogg` | none beyond the common steps | -3 dB | CC0 1.0 |

## Quick-chat bites (X251)

Every clip in `android/app/src/main/res/raw/qc_*.wav` is cut by the same
script from the Kenney packs only, with the common steps above. Each bite is
trimmed 4 dB under R, the three chip clips 8 dB under R. No clip is cut from a
video and none carries a voice. `lib/src/phrase_sounds.dart` maps each
quick-chat line to a pool of these ids.

| Sound id | Pack | File in the zip | Cuts | Licence |
|---|---|---|---|---|
| `qc_hello` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI04.ogg` | none | CC0 1.0 |
| `qc_hello2` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI05.ogg` | none | CC0 1.0 |
| `qc_cheer` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI10.ogg` | none | CC0 1.0 |
| `qc_cheer2` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI11.ogg` | none | CC0 1.0 |
| `qc_cheer3` | Music Jingles | `Audio/Hit jingles/jingles_HIT01.ogg` | none | CC0 1.0 |
| `qc_ding` | Impact Sounds | `Audio/impactBell_heavy_002.ogg` | first 500 ms, 80 ms fade-out | CC0 1.0 |
| `qc_ding2` | Impact Sounds | `Audio/impactBell_heavy_003.ogg` | first 500 ms, 80 ms fade-out | CC0 1.0 |
| `qc_tease` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI06.ogg` | none | CC0 1.0 |
| `qc_tease2` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI16.ogg` | none | CC0 1.0 |
| `qc_tease3` | Music Jingles | `Audio/Hit jingles/jingles_HIT03.ogg` | none | CC0 1.0 |
| `qc_aww` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI14.ogg` | none | CC0 1.0 |
| `qc_aww2` | Music Jingles | `Audio/Pizzicato jingles/jingles_PIZZI15.ogg` | none | CC0 1.0 |
| `qc_pop` | Casino Audio | `Audio/chips-handle-1.ogg` | none | CC0 1.0 |
| `qc_pop2` | Casino Audio | `Audio/chips-handle-6.ogg` | none | CC0 1.0 |
| `qc_whoosh` | Casino Audio | `Audio/chips-handle-4.ogg` | none | CC0 1.0 |

`qc_race_me` is the one exception to the paragraph above. It is an original
voice recording made for Ludo RNG, with its pitch altered. All rights are
reserved under the repository LICENSE; it is not CC0. It is not produced by
`tool/build_feedback_sounds.py`: the file
`android/app/src/main/res/raw/qc_race_me.wav` is the altered recording (mono,
16-bit, 44100 Hz PCM, 2.84 s) with its header reduced to the canonical 44
bytes.

`invalid_tap` and `tap` have no clip. The 8-bit (`NES`) jingles are not
used.
