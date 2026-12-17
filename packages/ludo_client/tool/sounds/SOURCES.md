# Feedback sound sources

Every clip in `android/app/src/main/res/raw/fb_*.wav` is produced by
`tool/build_feedback_sounds.py` (C-468 D1-D3, C-665, X-A11Y-1), either cut
from pinned CC0 packs or synthesized deterministically with the Python
standard library. The packs are downloaded into `$LUDO_SOUND_CACHE` (default
`~/.cache/ludo-sounds`), never committed, and checked against a pinned sha256:

| Pack | Archive / file | sha256 | Licence | Checked |
|---|---|---|---|---|
| Casino Audio 1.1 | `kenney_casino-audio.zip`, 876839 bytes | `f36250766ac5bc378c13708ddf12a23a8e54a3251f8d482c7536e51b5dbafa18` | CC0 1.0 | 2026-10-20 |
| Impact Sounds | `kenney_impact-sounds.zip`, 800850 bytes | `029d734af1582474edf3a694d1b0cebc97c1c152f2f39fa34d4c2bafc5de77f8` | CC0 1.0 | 2026-10-20 |
| Music Jingles | `kenney_music-jingles.zip`, 1239525 bytes | `b729ba57959bd58793d2c5cafa348aaf2655d354f3da35ec4729e03ec77197b8` | CC0 1.0 | 2026-10-20 |
| Ogazuhl sound effects (OpenGameArt, by "yd") | `ogazuhl_sndfx_0.zip`, 1136773 bytes | `fffc38a60edee2541962a9ead3b2bcb90a3c167c71724b22264d6996d155b3f8` | CC0 1.0 | 2026-11-17 |
| 100 CC0 SFX (OpenGameArt, by "rubberduck") | `100-CC0-SFX_0.zip`, 2921904 bytes | `a5c135878c132f1c59cca54e60061c296cd0ac27ad031ca2c41b8cd5cab3c706` | CC0 1.0 | 2026-12-13 |
| boing (OpenGameArt) | `boing.ogg`, 71835 bytes | `b8e00cd266e48ab75fd00564bc743a7427fdd927126ca07624b913e4327ea496` | CC0 1.0 | 2026-12-13 |

Pack pages, sent as the `Referer` of each download together with a browser
`User-Agent` (both hosts answer a bare request with a redirect to an HTML
page, C-665 L2): `https://kenney.nl/assets/casino-audio`,
`https://kenney.nl/assets/impact-sounds`,
`https://kenney.nl/assets/music-jingles`,
`https://opengameart.org/content/ogazuhl-sound-effects`,
`https://opengameart.org/content/100-cc0-sfx`,
`https://opengameart.org/content/boing`.

Licence of every pack: CC0 1.0,
`https://creativecommons.org/publicdomain/zero/1.0/`. The Kenney packs' own
`License.txt` files are in `LICENSE-kenney.txt`. The Ogazuhl archive has no
licence file; its licence is the page's statement, read on 2026-11-17: the
page lists `License(s): CC0` and the uploader line reads "All CC0 -
Uploader: yd". The two OpenGameArt packs added on 2026-12-13 (`100-CC0-SFX_0.zip`
and `boing.ogg`) list `CC0 1.0` on their OpenGameArt pages, checked on
2026-12-13. Original synthesized clips in `tool/build_feedback_sounds.py` are
original project work under the repository LICENSE.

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
| `capture_seen` | Synthesis | `_synth_capture_seen` | distant muffled table wood-knock (220 to 118 Hz body + damped box resonance + low-passed thump, 0.32 s) | 0 dB (played at half volume, C-588 D1) | Original (repo LICENSE) |
| `enter` | Synthesis | `_synth_enter` | woody spring-pop launch (330 to 640 Hz) into a bright E5 kalimba tone (0.28 s) | -2 dB | Original (repo LICENSE) |
| `six` | Synthesis | `_synth_six` | two-note rising octave marimba chime (D5 to D6 with subtle vibrato, 0.38 s) | -1 dB | Original (repo LICENSE) |
| `timer_low` | Synthesis | `_synth_timer_low` | crisp double wooden watch tick (1280 to 920 Hz then 1480 to 1080 Hz, 0.18 s) | -6 dB | Original (repo LICENSE) |
| `voice_ask` | Synthesis | `_synth_voice_ask` | soft two-knock "may I talk": two low rounded knocks (300 to 210 Hz, then 270 to 175 Hz) with a muffled thump, 0.52 s | -4 dB | Original (repo LICENSE) |
| `voice_accepted` | Synthesis | `_synth_voice_accepted` | short rising pair of round tones (A4 then E5, 0.42 s) | -4 dB | Original (repo LICENSE) |
| `voice_on` | Synthesis | `_synth_voice_on` | rising blip (500 to 1000 Hz, 0.19 s) | -6 dB | Original (repo LICENSE) |
| `voice_off` | Synthesis | `_synth_voice_off` | falling blip (1000 to 500 Hz, 0.19 s), the mirror of `voice_on` | -6 dB | Original (repo LICENSE) |
| `knock` | Synthesis | `_synth_knock` | three quick knuckle raps on a wooden door, the third softer (0.52 s) | -4 dB | Original (repo LICENSE) |
| `start_asked` | Synthesis | `_synth_start_asked` | light rising three-note chime (C5, E5, G5, 0.52 s) | -4 dB | Original (repo LICENSE) |
| `chat_refused` | Synthesis | `_synth_chat_refused` | short muted falling pair (G4 then D4, 0.30 s) | -6 dB | Original (repo LICENSE) |

## Quick-chat bites (X251, Group C refresh)

Every quick-chat line has its own dedicated clip in
`android/app/src/main/res/raw/qc_*.wav`, with no clip shared between ids. No
pizzicato strings, bells, or casino chips are used in the `qc_` set. Every
built bite is at most 1.2 s, normalized through the common steps above at
-4 dB under R so chat never covers the game's own cues. `lib/src/phrase_sounds.dart`
maps each quick-chat id to its dedicated clip.

| Sound id | Source | How it is made | Planned length | Licence |
|---|---|---|---|---|
| `qc_hi` | Synthesis | `_synth_qc_hi`: warm bubble pop (330 to 523 Hz) + bright E5 kalimba pluck | 0.42 s | Original (repo LICENSE) |
| `qc_good_luck` | Synthesis | `_synth_qc_good_luck`: 4-note ascending C-major pentatonic shimmer (C5, E5, G5, C6) | 0.58 s | Original (repo LICENSE) |
| `qc_your_move` | Synthesis | `_synth_qc_your_move`: playful Levantine darbuka tek-tek-ka triple table knock | 0.48 s | Original (repo LICENSE) |
| `qc_nice` | Synthesis | `_synth_qc_nice`: double hand-clap (3 micro-staggered bursts each) + D5 to A5 marimba pop | 0.56 s | Original (repo LICENSE) |
| `qc_lucky` | Synthesis | `_synth_qc_lucky`: 5-note rising sparkle + playful rubbery FM wink-pop | 0.68 s | Original (repo LICENSE) |
| `qc_oops` | Synthesis | `_synth_qc_oops`: cute two-note descending bubble-slip bloop with a tiny bounce | 0.48 s | Original (repo LICENSE) |
| `qc_ha_ha` | Synthesis | `_synth_qc_ha_ha`: bouncy 4-beat formant-filtered cartoon chuckle (F1 760 Hz, F2 1360 Hz) | 0.68 s | Original (repo LICENSE) |
| `qc_revenge` | Synthesis | `_synth_qc_revenge`: mock-dramatic Hijaz 3-note bass pluck (A3, Bb3, E3+E4) + darbuka doum | 0.76 s | Original (repo LICENSE) |
| `qc_coming` | Synthesis | `_synth_qc_coming`: 4 ascending scramble footsteps into a Doppler swept bandpass whoosh | 0.65 s | Original (repo LICENSE) |
| `qc_back_home` | Synthesis | `_synth_qc_back_home`: cartoon downward slide-whistle (1240 to 320 Hz) + hollow wooden door double-bonk | 0.66 s | Original (repo LICENSE) |
| `qc_no_way` | Synthesis | `_synth_qc_no_way`: vinyl-record halt FM scratch-zip + surprised tritone chime-stab (F#5 + C6) | 0.64 s | Original (repo LICENSE) |
| `qc_good_game` | Synthesis | `_synth_qc_good_game`: warm 4-string oud/marimba major-9th resolve strum over a soft palm doum | 0.82 s | Original (repo LICENSE) |
| `qc_qalo` | Synthesis | `_synth_qc_qalo`: two sly muted tiptoe plucks (B3, C#4) + crisp finger snap + cheeky whistle glide | 0.74 s | Original (repo LICENSE) |
| `qc_whose_are_you` | OpenGameArt `boing` | `boing.ogg`, cut to first 780 ms with 80 ms fade-out | <= 0.78 s | CC0 1.0 |

`qc_race_me`, `qc_sparrow` and `qc_sakhnoo` are the exception to the
paragraph above. They are original voice recordings made for Ludo RNG by its
owner, with pitch and formants altered. All rights are reserved under the
repository LICENSE; they are not CC0. They are not produced by
`tool/build_feedback_sounds.py`, which leaves them untouched: each file
`android/app/src/main/res/raw/qc_<name>.wav` is the altered recording (mono,
16-bit, 44100 Hz PCM) with its header reduced to the canonical 44 bytes.

| Clip | Duration |
|---|---|
| `qc_race_me` | 2.91 s |
| `qc_sparrow` | 2.41 s |
| `qc_sakhnoo` | 2.60 s |

`invalid_tap` and `tap` have no clip. The 8-bit (`NES`) jingles are not
used.
