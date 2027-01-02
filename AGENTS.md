# Working on Issa Reader

Issa Reader reads ebooks, audiobooks and read-alongs from a Storyteller server,
an OPDS catalog or the reader's own files. It runs on iPhone, iPad, Mac, Apple
TV, Apple Watch and CarPlay, and on Android phones and Android Auto. The Swift
packages are in `Packages/`, the Apple apps in `Apps/`, and the Kotlin port in
`Android/`. The README has the map ("Layout") and the setup.

## Check your change

    xcodegen generate                  # after a file in Apps/ or project.yml changes; commit the result
    swift test --filter IssaCoreTests  # one package's suite
    swift test                         # every package suite; needs no server
    cd Android && ./gradlew test       # every Android module; needs no device or server

Run one `swift` job at a time in a checkout: a second waits on the first. The
suite for the code in `Apps/` runs on a simulator:

    xcodebuild test -project IssaReader.xcodeproj -scheme IssaReader-iOS \
        -destination "platform=iOS Simulator,name=iPhone 17 Pro" \
        -only-testing:IssaSharedTests -collect-test-diagnostics never

A change to a screen is checked by looking at it. Run it in a simulator or an
emulator, in light and dark, on a small phone and a large one, and attach the
screenshots to the pull request. On iPhone, iPad and Mac the app opens a
DRM-free EPUB from Files with no server; the README sets up a local Storyteller
under "A local server to talk to".

## What this app holds to

These come from the maintainer. A change that breaks one will be sent back.

1. **The reader keeps their place.** Nothing overwrites a saved position with a
   worse one, and the page does not move when controls appear, the device turns
   or folds, or a setting changes.
2. **Book text and questions leave the device only when the reader turned that
   on.** A feature that runs wholly on the device may be on from the start.
   Anything that sends a question or book text elsewhere is off until the
   reader chooses it.
3. **Say what leaves, in plain words, and round up.** Write "the book up to
   your place", not which passages are chosen or how. No engineer's terms. If
   a change alters what is sent or to whom, the app's wording, `PRIVACY.md`
   and `PRIVACY-ANDROID.md` change in the same pull request. The rules and the
   checklist are in `.agents/skills/privacy-wording/SKILL.md`.
4. **Ask AI never spoils the book.** It reads only what the reader has read
   and answers only from the book. No request carries text past their place.
   How that is held is in `.agents/skills/ask-ai/SKILL.md`.
5. **Nothing is collected.** No analytics, no crash reporting, no advertising,
   no tracking, nothing sent to the developer. Ask in an issue before adding an
   SDK or a service the app would contact.
6. **The platform's standard control first.** Apple's guidelines on Apple
   platforms, Material on Android; depart only where reading needs it. Colours
   and type come from the app's tokens, never a literal. Words on screen are
   few and friendly. The tokens and the rules are in
   `.agents/skills/issa-reader-design/SKILL.md`.
7. **New behaviour comes with a switch.** What most readers want is on, with a
   way to turn it off in Settings. What few want is off and out of the way.
   Changing what happens for a reader who touches nothing is the maintainer's
   decision.
8. **Every platform it applies to.** Android is a port of the Swift app, module
   for module (`Android/PORTING.md`). Port your change, or say in the pull
   request what is left to port.
9. **Storyteller 3.0.0 is the standard:** build and test for it first. Every
   change also keeps working on Storyteller 2 (from 2.14.21) until at least
   2 April 2027, except where version 2 lacks the feature; there the control is
   left out. The 3.x betas from beta.40 keep working too. Detect what a server
   can do from its answers (`Session.probeCapabilities`), never from its
   version. Newly decoded fields are optional. Captured responses are added
   beside the old ones, never in their place.
10. **This repository is public.** No real server addresses, account details
    or personal library data. Every book, quotation and name in a fixture or a
    screenshot is in the public domain or invented.
11. **Everything shipped has a known origin and a licence that allows it.**
    Fonts, models, images and code alike. Store rules apply to every build
    configuration: no private APIs, Debug included. Anything the app downloads
    at run time comes from the store or this project's releases, never from a
    contributor's own host.

## Tests

- An action on one row of many is tested on a middle row and the last row, and
  the test asserts which item it reached. A test that presses only the first
  row passes when every row acts on the first; that shipped in 1.5.1.
- A bug fixed on one platform gets a test on every platform that shares the
  code.
- What the accessibility tree cannot show, colour above all, needs a pixel
  check or a contact sheet.
- A fix is finished when production code calls it. A tested function that
  nothing calls is not a fix.

## Pull requests

- Open against `main`.
- One feature or fix each. Say what you tested, on which platforms.
- Screenshots for anything a reader can see.
- Say whether an AI agent wrote or helped write it. That is welcome here. You
  are still the author, and are expected to have read and run what you submit.
- Leave `AGENTS.md`, `CLAUDE.md`, `.agents/` and `.claude/` out of a feature
  pull request. Propose changes to them on their own.

## Releases

A release is the maintainer's job. You do not need any of this to open a pull
request.

Every release (a TestFlight upload, an App Review submission, a Play upload) is
tested against both Storyteller generations, 2 and 3, on every platform being
shipped. If either server cannot be brought up, the release waits. The order
of work is in `.agents/skills/release/SKILL.md` and the whole rule in `rule.md`
beside it. Read both before any release work, each time. `docs/RELEASE.md`
covers signing and uploading.

The server that Apple's and Google's reviewers sign into stays on Storyteller 2
(`web-v2.14.21`). Do not upgrade it to 3.x, including after a release has been
verified against 3.x. Its address, credentials and tooling are kept outside
this repository and stay there.
