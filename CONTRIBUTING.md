# Contributing

Ludo is source-available, not open source. The code is public so anyone can
read it and confirm that games are fair. The `LICENSE` file allows viewing,
local verification and short quotes only.

## What is welcome from anyone

- **Fairness reports.** If you find a way the dice, the commit and reveal
  scheme, or the server rules could be biased, predicted or manipulated, we
  want to hear it. See `docs/FAIRNESS.md` and `docs/VERIFY.md` for how
  verification works.
- **Bug reports.** Open an issue with the bug report template.
- **Accessibility reports.** Open an issue with the accessibility template, or
  see `ACCESSIBILITY.md`.
- **Feature ideas.** Open an issue with the feature request template.

Security problems, including fairness flaws that someone could exploit in a
live game, go through private reporting as `SECURITY.md` describes, never a
public issue.

## Code contributions are by invitation only

Pull requests from outside contributors are not accepted unless the maintainer
has invited them first. An unsolicited pull request will be closed without
review, and its contents will not be used.

If you are invited to contribute code:

1. You sign a written contributor agreement before your first change is
   reviewed. Under it you assign the copyright in your contribution to the
   copyright holder named in `LICENSE`, and confirm that the work is your own
   and that you have the right to assign it.
2. You work on a branch the maintainer agrees to, and open a pull request using
   the template.
3. Every check in CI must pass, including `bin/ludo-verify.sh`.
4. Read `docs/DEVELOPMENT.md` first: the rules every change keeps, the
   toolchain, and how to check your work.

Taking part in issues or discussions does not give anyone a licence to the
code beyond what `LICENSE` grants.

## Reporting well

A good report has:

- the app version (Settings, About) and Android version;
- the room code or game id, when the report is about a specific game;
- what you expected, and what happened instead;
- steps to reproduce, screenshots or logs.

By taking part you agree to follow `CODE_OF_CONDUCT.md`.
