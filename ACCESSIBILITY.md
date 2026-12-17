# Accessibility

Ludo should be playable by everyone in a private room with friends, including
players who use a screen reader, larger text, or a right-to-left language.

## Commitment

Accessibility problems are treated as bugs. A screen that a player cannot reach
or operate with assistive technology is a defect, and is fixed with the same
priority as a gameplay bug of the same impact.

## Supported environments

- Android 7.0 (API 24) and newer.
- TalkBack, Android's screen reader. Game events such as turns, rolls and moves
  are announced, and status banners are live regions announced once.
- System font size and display size settings.
- English (left to right) and Arabic, with a mirrored right-to-left layout.

## Sounds and vibration

Each game event is played as a sound, a vibration or both, so the game can be
followed without looking at the screen. No two events share a sound file or a
vibration pattern. Every event has its own sound and vibration.

Sound and vibration are kept as two separate in-app settings, and the speaker
switch on the home, lobby and game screens turns both off and on together. The
system volume and vibration settings of the phone apply as well.

| id | event | sound | vibration |
|---|---|---|---|
| `your_turn` | It becomes your turn. | Dice being picked up | One soft tick |
| `can_move` | Your roll has at least one legal move. | Dice thrown, a clear click | Two light taps |
| `no_move` | Your roll has no legal move. | Dice thrown, then a low soft thud | One long firm buzz |
| `step` | One of your tokens lands on a square while it travels. | Short light wooden tick | One very short tick, at most one every 60 ms |
| `captured_other` | You capture another player's token. | Heavy wooden knock | Two sharp taps at full strength |
| `captured_me` | Another player captures your token. | Dull plank thud | One long buzz, then a short one |
| `home` | One of your tokens reaches home. | Stacked chips | Three taps, rising in strength |
| `win` | You win the game. | Rising plucked fanfare | Four pulses, rising in strength, the last one long |
| `game_over` | The game ends and you did not win. | Soft plucked closing phrase | One gentle pulse |
| `invalid_tap` | You tap something that cannot be used now; it shakes. | none | One very light tick |
| `tap` | A button or control accepts your tap. | none | One light tick |
| `die_land` | Another player's die lands, or your own roll lands and owes another throw. | Single die rolling to rest, softer | none |
| `gloat` | Your token was captured and the capturing player's taunt appears. | Short giggle | none |
| `capture_seen` | Two other players capture each other's tokens. | Distant muffled wooden knock, played at half volume | none |
| `friend_joined` | A friend sits down in the room you are waiting in. | Two plucked notes, rising | One medium tick |
| `voice_ask` | Another player asks you to hear their voice. | Two soft low knocks | Three even short taps |
| `voice_accepted` | A listener accepted your voice. | Two round tones, the second higher | One short light tap, then one longer firm tap |
| `voice_declined` | A listener declined your voice. | none | One medium buzz, then one very short light tap |
| `voice_on` | Your microphone opens. | A quick rising blip | One medium tick |
| `voice_off` | Your microphone closes. | A quick falling blip | Two very short light taps |
| `enter` | One of your tokens leaves its yard onto the first square. | Springy wooden pop into a bright tone | Two taps, the second firmer |
| `six` | Your die lands on a six. | Two rising marimba notes, an octave apart | Two taps, the second the strongest |
| `timer_low` | Your turn clock reaches 10 seconds, then 3, 2 and 1. | Quick double wooden tick | Two short taps of medium strength |
| `knock` | A friend knocks at the door of your room (host only). | Three quick knuckle raps on wood, the third softer | Two firm taps |
| `start_asked` | A guest asks the host to start the game. | A light rising three-note chime | Two short taps, then a longer one |
| `chat_refused` | A typed chat message is blocked, or you are muted. | A short muted falling pair of notes | Two even firm taps |

## How it is tested

- Widget and integration tests run on every change in CI.
- A device matrix workflow runs the app on several Android versions and screen
  sizes.
- A TalkBack probe workflow builds TalkBack from source and checks what a
  player hears.

## Known limitations

- The board is visual. Piece positions are announced, but planning a whole
  turn by ear is slower than by sight.
- Colour is a main cue for whose pieces are whose. Seat labels are also shown
  and announced, but colour vision deficiency has not been tested
  systematically yet.
- Only English and Arabic are available.

## Reporting a barrier

Open an issue with the **Accessibility barrier** template. Tell us the screen,
the assistive technology and its version, your Android version, and what you
could not do. If you cannot use GitHub, contact the maintainer through the
contact on the maintainer's GitHub profile.
