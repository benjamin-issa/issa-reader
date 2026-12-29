---
name: ui-sweep
description: The full UI sweep of Issa Reader. Draws the app's screens at every iPhone size, on iPad, Apple Watch and Android, and lays them out on contact sheets for a person to read by eye. Occasional and slow, and no part of a release. Use only when the maintainer asks for a UI sweep, a layout sweep or the contact sheets by name.
---

# The UI sweep

Run it when the maintainer asks, and not otherwise. A release does not wait for
one, and nothing here is a reason to start one. If a change looks as if it needs
a sweep, say so and let the maintainer decide.

It finds what the release's tests cannot. Those run every UI test once, on one
iPhone (`.agents/skills/release/rule.md`, item 4). The sweep runs the screen
tests again at the other sizes, and draws each screen side by side for a person
to look at. A control whose inner padding drifted has no frame for a test to
measure: the sheets are the only thing that shows it.

It earns its time after:

- a change to the tokens, the type, the margins or a component many screens use;
- a redesign of several screens;
- a new iPhone, iPad or Watch size, or a new major version of a system.

One changed screen does not need it. Run that screen's class at two widths:
`scripts/layout-sweep.sh --only LayoutSweepTests/testAskSheet 375,440`.

## Running it

| Where | Command | Time |
| --- | --- | --- |
| iPhone, on a Mac | `scripts/layout-sweep.sh`: 375, 402, 440 and iPhone Duo's outer display | about 1 h 45 min |
| iPhone and iPad, on a Mac | `scripts/layout-sweep.sh --all`: every width and the iPad | about 3.5 h |
| iPhone and iPad, on Xcode Cloud | the "UI sweep" workflow, below | about 2.2 of the month's hours |
| Apple Watch | `scripts/watch-ui-check.sh` | about 1 h 15 min |
| Android | `scripts/android-layout-sweep.sh`: six widths, no device needed | minutes |

The Watch's sheets come with every release's Watch check, so read those before
drawing new ones. Each script needs a `python3` with Pillow for its sheets.

### On Xcode Cloud

The workflow is named "UI sweep". It starts only by hand, archives nothing and
uploads nothing. `scripts/ci-release-checks.sh` does the work and knows the
workflow by that name, so renaming it breaks it.

1. Say what it will cost and what is left of the month's hours, and get a yes.
2. Start the maintainer's test server. The run sends its sheets there and stops
   at once if it does not answer. Its address and sign-in are three secrets of
   the workflow, the same as in "Checks": `ISSA_LIVE_HOST`, `ISSA_LIVE_USER` and
   `ISSA_LIVE_PASSWORD`. How to start it is kept outside this repository.
3. Start the workflow on the branch, in App Store Connect or with
   `scripts/asc-api.py post /v1/ciBuildRuns`. It takes a build number, as every
   run does, so the next archive's number moves up by one.
4. Two machines share the sizes. Unpack both of their archives, from
   `results/<run>/` on the test server, over one checkout, then draw the whole
   sheets: `python3 Tools/scripts/make-contact-sheet.py docs/screenshots/sweep`.
5. Stop the test server. Do not delete it.

## Reading the sheets

- iPhone and iPad: `docs/screenshots/sweep/_sheets`, one per screen, every size
  side by side.
- Watch: `docs/screenshots/watch/_sheets`, one per size. The 42 mm sheet is where
  a word is cut short.
- Android: `docs/screenshots/android-sweep/_sheets`, light, dark and E-Ink. Read
  them beside the iPhone's.

Look at every changed sheet, panel by panel, for:

- text or a control that crosses the hairline, which is one
  `Metrics.screenMargin` from each edge, or stops short of it on one side;
- a word cut short, or two things that overlap;
- a size that looks unlike its neighbours;
- a screen that is missing, blank or still loading.

`git diff --stat docs/screenshots` names the sheets that changed. Commit the new
ones once they have been read.

## What a failure means

`.build/layout-sweep/summary.txt` has a PASS or FAIL per size. Read the picture a
failed test left, in `.build/layout-sweep/failures/`, before calling it a bug or
a flaky test. Report what was found and fix only what the maintainer asks for.

Two tests failed in the last sweep, on 1.14.0 with iOS 27.3. Both are faults of
the test and older than that version:

- `testWithoutStorytellerScreens` on iPhone Duo: it taps the catalog's address
  while the page is still settling after the keyboard closes.
- `testHighlightMenuColours` on the iPad: it presses a third of the way down,
  where the iPad's page is blank.

Take a line out when its test is fixed.
