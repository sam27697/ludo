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
