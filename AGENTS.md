# Working on Issa Reader

Issa Reader reads ebooks, audiobooks and read-alongs from a Storyteller server,
an OPDS catalog or the reader's own files. It runs on iPhone, iPad, Mac, Apple
TV, Apple Watch and CarPlay, and on Android phones and Android Auto. The Swift
packages are in `Packages/`, the Apple apps in `Apps/`, and the Kotlin port in
`Android/`. The README has the map ("Layout") and the setup.

## Check your change

    xcodegen generate                  # the Xcode project is generated, never committed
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
   your place", not which passages are chosen or how. No engineer's terms. The
   wording is in `AskAICopy.swift` and `AskAICopy.kt`, and `AskCopyRulesTests`
   and `AskCopyRulesTest` list the words that may not appear. If a change
   alters what is sent or to whom, the app's wording, `PRIVACY.md` and
   `PRIVACY-ANDROID.md` change in the same pull request.
4. **Ask AI never spoils the book.** It reads only what the reader has read
   and answers only from the book. No request carries text past their place.
5. **Nothing is collected.** No analytics, no crash reporting, no advertising,
   no tracking, nothing sent to the developer. Ask in an issue before adding an
   SDK or a service the app would contact.
6. **The platform's standard control first.** Apple's guidelines on Apple
   platforms, Material on Android; depart only where reading needs it. Colours
   and type come from the tokens in `Packages/IssaUI` and `Android/ui`. Words
   on screen are few and friendly.
7. **New behaviour comes with a switch.** What most readers want is on, with a
   way to turn it off in Settings. What few want is off and out of the way.
   Changing what happens for a reader who touches nothing is the maintainer's
   decision.
8. **Every platform it applies to.** Android is a port of the Swift app, module
   for module (`Android/PORTING.md`). Port your change, or say in the pull
   request what is left to port.
9. **Older servers keep working:** Storyteller 2.14.21 and every 3.x beta from
   beta.40. Detect what a server can do from its answers
   (`Session.probeCapabilities`), never from its version. Newly decoded fields
   are optional. Captured responses are added beside the old ones, never in
   their place.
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
- Leave `AGENTS.md`, `CLAUDE.md` and `.claude/` out of a feature pull request.
  Propose changes to them on their own.

## Releases

A release is the maintainer's job. You do not need any of this to open a pull
request.

Every release (a TestFlight upload, an App Review submission, a Play upload) is
tested against both Storyteller generations, 2 and 3, on every platform being
shipped. If either server cannot be brought up, the release waits. The whole
rule is in the three sections that end this file. Read all of it before any
release work, each time. `docs/RELEASE.md` covers signing and uploading.

The server that Apple's and Google's reviewers sign into stays on Storyteller 2
(`web-v2.14.21`). Do not upgrade it to 3.x, including after a release has been
verified against 3.x. Its address, credentials and tooling are kept outside
this repository and stay there.

## Before any release: test against Storyteller 2 and Storyteller 3

Every release — a TestFlight upload or an App Review submission — is tested
against **both** Storyteller generations, not one. The client supports both,
and each has shipped breakage the other could not show: 3.x answers the cover
route with a redirect that signed 1.2.0 out, and writes read-along entries 2.x
never did.

The servers are the ones pinned in `Tools/docker/compose.yaml`:

| Generation | Tag | Local address | Role |
| --- | --- | --- | --- |
| 2 | `web-v2.14.23` | `:8001` | release pin |
| 3 | `web-v3.0.0-beta.61` | `:8003` (`--profile v3`) | release pin |
| 2 | `web-v2.14.21` | `:8011` (`--profile legacy`) | compatibility smoke; required, because App Review runs it |
| 3 | `web-v3.0.0-beta.59` | `:8053` (`--profile legacy`) | compatibility smoke; recommended (the pin before beta.61) |
| 3 | `web-v3.0.0-beta.56` | `:8043` (`--profile legacy`) | compatibility smoke; recommended (the pin before beta.59) |
| 3 | `web-v3.0.0-beta.49` | `:8033` (`--profile legacy`) | compatibility smoke; recommended (the pin before beta.56) |
| 3 | `web-v3.0.0-beta.46` | `:8023` (`--profile legacy`) | compatibility smoke; recommended (the pin before beta.49) |
| 3 | `web-v3.0.0-beta.40` | `:8013` (`--profile legacy`) | compatibility smoke; recommended |

The two release pins are what "both servers" means below. Moving either pin —
a newer 3.x beta, or 3.0 going stable — means the whole run below again
against the new tag, and keeping the tag it replaced as a legacy row. How to
bring them up is in the README, under "A local server to talk to".

"All tests" means all of these, each against both servers where it talks to one:

1. **The package suites and the app suite**, every one, through
   `scripts/release-tests.sh`: `swift test --filter` each of `IssaCoreTests`,
   `IssaEPUBTests`, `IssaRenderTests`, `IssaPlaybackTests`, `IssaUITests`,
   `IssaAskTests` and `IssaWatchCoreTests`, one at a time, then
   `IssaSharedTests` through `xcodebuild test` on a simulator it creates and
   deletes. It sets `ISSA_RELEASE_RUN=1`,
   under which a suite whose input is absent records a failure instead of
   skipping, and it fails the run on any skipped test or any suite with no
   `Test run with` line; `.build/release-tests/summary.txt` is the record.
   The run includes the two real-model Ask suites (`RegressionQuestionsTests`,
   `SystemAnswerModelTests`), which need Apple Intelligence on and its model
   downloaded: a release run sees them run, and fails if they cannot. Only the
   opt-in Ask recorders and live asset suites are left out, by name:
   `AskScorecardTests` (`ISSA_ASK_SCORECARD`), `RethinkExperiments`
   (`ISSA_ASK_RETHINK`), `ProviderStudy` (`ISSA_PROVIDER_STUDY`, billed to a
   reader's own API keys), `GemmaTokenizerParityTests`
   (`ISSA_GEMMA_TOKENIZER_JSON`), and `CoreMLLiveTests`
   (`ISSA_COREML_LIVE_TEST`) in the package, and in the app suite the accuracy
   study `AskEvalRunner`
   (`ISSA_ASK_EVAL_CORPUS`) and `PrivateCloudSpikeTests`, which ask Apple's
   servers and need a build signed for them (`scripts/ask-eval.sh`). The
   suites carry captured responses and read-along books from every server
   generation above — in
   `Packages/IssaCore/Tests/Fixtures`, 2.14.21's at the top level, 2.14.23's
   in `v2-14-23/`, beta.40's in `v3/`, beta.46's in `v3/beta46/`,
   beta.49's in `v3/beta49/`, beta.56's in `v3/beta56/`, beta.59's in
   `v3/beta59/` and beta.61's in `v3/beta61/`, and the
   read-along books `readalong.epub` (2.x) and `readalong-v3.epub` (3.x) in
   the `Tests/Fixtures` of `IssaEPUB` and `IssaPlayback`. Two more sets of
   fixtures are held to the same "beside, never in place of" rule:
   - **The Watch's link.** Every message the iPhone and the Watch exchange is
     a property list in `Packages/IssaWatchCore/Tests/Fixtures/link-v1/`. A
     Watch app and an iPhone app of different builds can meet, so a changed
     message gets a new file and the old one keeps decoding.
   - **Catalogs.** The OPDS feeds in `Packages/IssaEPUB/Tests/Fixtures/opds/`
     and `Packages/IssaCore/Tests/Fixtures/opds/` are hand-written, with
     public-domain titles only. `Tools/opds-fixture-server.py` serves the same
     files (open, HTTP Basic and HTTP Digest, each on its own port) for a live
     pass of the catalog screens.
2. **The real-alignment suites, with their files present.**
   `RealAlignmentTests` reads a read-along the 2.x server aligned
   (`/tmp/pw2.epub`); `RealAlignmentV3Tests` reads the ones the 3.x servers
   aligned: beta.61's (`/tmp/pw3.epub`, `/tmp/pw3-loop.epub`), beta.59's
   (`/tmp/pw3-beta59.epub`, `/tmp/pw3-loop-beta59.epub`), beta.56's
   (`/tmp/pw3-beta56.epub`, `/tmp/pw3-loop-beta56.epub`), beta.49's
   (`/tmp/pw3-beta49.epub`, `/tmp/pw3-loop-beta49.epub`), beta.46's
   (`/tmp/pw3-beta46.epub`, `/tmp/pw3-loop-beta46.epub`) and beta.40's
   (`/tmp/pw3-beta40.epub`, `/tmp/pw3-loop-beta40.epub`), since upgrading a
   server does not re-align the books it already has. The thirteen files are
   kept in `Tools/docker/data/real-alignment/<tag>/` (gitignored) and copied
   into `/tmp` before the run. Outside a release run the suites skip when the
   files are absent; `scripts/release-tests.sh` turns that into a failure,
   so a release run has them in place and sees them run, not skip.
3. **Live checks, on every platform being shipped, against each server.** Sign
   in; the library and its covers load and the session survives them; Settings
   › Advanced shows the right server version; a book's status shows the
   server's label; reading a page saves a position (and, on 3.x, files a book
   that had no status); a read-along plays across the end of an audio file.
   Record which server each check ran against.

   On iPhone and iPad these run without the screen. `scripts/live-check.sh
   <server> <label>` installs the app fresh on a simulator (`--device` names
   one; the iPhone 17 Pro by default), pairs it by device code, drives every
   check above through `Apps/IssaLiveUITests`, then asks the server whether
   the position arrived, on 3.x whether the book was filed, and with
   `--audio` whether the read-along's position got past its first file. Its
   `.build/live-check/<label>/summary.txt` has a PASS or FAIL per check and
   is the record. Run it once per server per device, with `--audio` for the
   read-along (it plays through the speakers, so ask first) and `--fresh` to
   make the pairing a real one rather than a token the simulator kept.

   On iPhone Duo, `--device "iPhone Duo"` (iOS 27.1) runs the same checks on
   its outer display, against each server. The inner display and the folded
   poses cannot be reached headless (`simctl io … screenConfig` power-off
   wedges the simulator), so they are walked in Device Hub, with the screen:
   its pose buttons close the phone, half-fold it like a book and open it
   flat, and its rotate button turns a half-folded phone into the table
   pose. On a Duo that Device Hub has opened, run
   `DuoLayoutTests/testInnerDisplayHeldWide` with ISSA_SWEEP_DEVICE set to
   `iphone-duo-inner` (copy the sweep's `.xctestrun` and set it with
   `plutil`, as `layout-sweep.sh` does). Then by hand, clicking in Device Hub
   (XCUITest's coordinate taps and screenshots do not reach the inner
   display): a page turn on the spread; the table pose (the sentence above
   the fold, the player below); and opening, closing and turning mid-read
   three times over, starting past a chapter's first spread, with the place
   kept, every page full and none blank, and the rail below the sensor bar
   each time. From the first spread a lost place cannot show: the blank page
   and the walk back to the top of the chapter shipped in 1.6.0 under a walk
   that began there. Record what was seen.

   On Apple TV, `--platform tvos` runs `Apps/IssaLiveTVUITests` on the Apple
   TV 4K simulator, moving by the remote: the pairing, the library, the
   session surviving the covers and Settings' server version. The
   television shows no status label at all — a book opens straight into
   the read-along screen, which has none — so that check does not apply
   there. A page read and the read-along sit behind that screen, so on the
   television those two still need the screen. The Mac needs the screen for
   all of it: a signed Debug build, paired by device code (approved with
   `approve-device.mjs`, as the script does) and checked by hand.
   `scripts/mac-controls-check.sh <label>` then reads the running app's
   windows through the Accessibility API (the terminal running it needs
   Accessibility access in System Settings › Privacy & Security) and fails if
   any pop-up or pull-down is
   taller than a standard control or one a window should have is missing,
   writing `.build/mac-check/<label>.txt` as the record.

4. **The layout sweep** (`scripts/layout-sweep.sh`), which uses the built-in
   fixture rather than a server. Its quick pass includes iPhone Duo's outer
   display (`iphone-duo-outer`, iOS 27.1), where `DuoLayoutTests` measures
   the reader's rail and the shelf. The layout classes (the invariants, the
   screenshots behind the contact sheets, the Duo's rail) run on all four
   devices; the flow tests, which do not depend on the width, run once, on
   the 17 Pro. The changed contact sheets are read by eye. A flow test that
   fails and then passes when rerun alone is recorded as a flaky failure to
   fix, not a reason to hold the release.

5. **The Apple Watch's UI check** (`scripts/watch-ui-check.sh`), which opens
   every screen from a fixture scene rather than a server. It builds once,
   creates and deletes its own Watch simulators (42 mm, 46 mm and the 49 mm
   Ultra) and runs all of `IssaWatchUITests` on each. A failure, a skip or a
   size that ran no tests fails the run. `.build/watch-ui-check/summary.txt`
   has a PASS or FAIL per size and is the record; the contact sheets in
   `docs/screenshots/watch/_sheets/` are read by eye. It needs a `python3`
   with Pillow for the sheets. No simulator is paired with an iPhone here, so
   the link itself, the audio routes, the Crown, background downloads and
   complications on a face are tried on a wrist: the list is in
   `docs/RELEASE.md`, and what was tried is recorded.

If either server cannot be brought up, the release waits. It does not ship on
the strength of one generation.

## Android releases

The Android app (`Android/`, phone and Android Auto) follows the same rule,
against the same servers. Every Android release, whether an upload to a Play
testing track or a production rollout, is tested against **both** release
pins, and against the legacy rows as "Older servers" below requires. "All
tests" on Android means all of these:

1. **Every module's suites**, through `scripts/android-release-tests.sh`. It
   runs each module's JVM and Robolectric tests through Gradle, one module at
   a time, under `ISSA_RELEASE_RUN=1`: `:core`, `:epub`, `:render`, `:playback`,
   `:ask`, `:ui`, `:render-android`, `:playback-android`, `:ask-android` and
   `:app`, the screenshot tests among them. It fails the run on any skipped
   test, any failure, or a module that ran no tests.
   `.build/android-release-tests/summary.txt` is the record.
   - **Fixtures.** The suites read the Swift suites' fixtures where they lie, in
     `Packages/*/Tests/Fixtures`, so every server generation's captured
     responses and both read-along books are decoded on Android too.
   - **Parser parity.** The run includes the chapter parser's parity check
     against the goldens in `Packages/IssaRender/Tests/Fixtures/parity/`.
     Those are written on the Mac by
     `ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter ParityGoldenTests`, and
     written again and committed whenever the Swift parser's output changes.
     Absent goldens fail a release run on either platform: a position saved on
     one platform must land on the same sentence on the other.
   - **Real-model Ask suites.** `SystemAnswerModelTest` and
     `RegressionQuestionsTest` need Gemini Nano, which no emulator has. With
     `--ask-device <serial>` naming a phone that has it, they run there and
     must pass. Without such a phone to hand, the summary records them as NOT
     RUN, and only then may a release go ahead without them. The two opt-in
     recorders, `AskScorecardTest` and `RethinkExperiments`, are left out by
     name.
   - **The search model's suite.** `LiteRtEmbeddingModelDeviceTest` needs only
     the model's file on the device, which `scripts/android-push-ask-model.sh`
     puts there, so an arm64 emulator will do. With `--search-device <serial>`
     naming one (or on `--ask-device`, when that phone has the file) it runs
     there and must pass; otherwise the summary records it as NOT RUN.
   - **The search model's pack.** Google Play delivers the model as an asset
     pack, which no debug build is served. `scripts/android-pack-check.sh
     <serial>` installs a bundle the way Play does, by bundletool's local
     testing, and runs `PlayModelPackDeviceTest`: the model arrives from the
     pack, is checked and installed, and the pack is removed. An arm64
     emulator will do. `.build/android-pack-check/<label>.txt` is the record.
2. **The real-alignment suites, with their files present.** `:epub`'s
   `RealAlignmentTest` and `RealAlignmentV3Test` read the same thirteen
   `/tmp/pw*.epub` files as item 2 above, copied from the same place. Under
   the release switch they fail rather than skip when the files are absent.
3. **Live checks, against each server, on a phone or emulator running Android
   11 or later.** `scripts/android-live-check.sh <server> <label>` installs the
   app fresh (`--serial` names the device; the only one attached by default).
   It then:
   - pairs the app by device code, approved through `approve-device.mjs`;
   - drives the app through `Android/app/src/androidTest`'s live test: the
     library and its covers load and the session survives them, Settings ›
     Advanced shows the right server version, a book's status shows the
     server's label, and reading a page saves a position;
   - asks the server whether the position arrived and, on 3.x, whether the
     book was filed;
   - with `--audio`, checks that the read-along's position gets past its first
     file. It plays through the speaker, so ask first.

   `--fresh` clears the app's data so the pairing is a real one.
   `.build/android-live-check/<label>/summary.txt` is the record. Give an
   emulator the machine's LAN address, as a phone, not `10.0.2.2`: the
   server's sign-in has to see one host throughout.
4. **Android Auto, on the Desktop Head Unit, against each release pin.**
   `scripts/android-auto-check.sh <label>` walks the checklist:
   - the Downloaded, Recent and Library tabs, Downloaded first;
   - playing from Recent;
   - the chapter queue;
   - the rate button;
   - voice search;
   - the steering-wheel bindings;
   - the error shown when signed out;
   - the hand-off to the reader when the car disconnects.

   `.build/android-auto-check/<label>.txt` is the record.
5. **The layout sweep.** `scripts/android-layout-sweep.sh` records every screen
   at 360, 375, 402, 412 and 440 dp. Its contact sheets in
   `docs/screenshots/android-sweep/_sheets` are compared by eye with the
   iPhone's in `docs/screenshots/sweep/_sheets`. As on the iPhone, they are the
   only coverage for a control whose inner padding drifted.

The Android code is held to "Older servers" below exactly as the Swift is.
Both platforms read the same fixtures, so a response captured for one is
decoded by the other.

## Older servers

The pins are what the client is tested against, not a new minimum. Every
release still works with `web-v2.14.21` and the 3.x betas up to `beta.40`
(and beta.46, beta.49, beta.56 and beta.59, the pins before beta.61):

- No code may need a route, field or behaviour that 2.14.21 or beta.40 lacks.
  Features are detected by what the server answers
  (`Session.probeCapabilities`), never by its version string; any newly
  decoded field is optional; a new probe uses only routes 2.14.21 serves,
  such as `GET /api/v2/user`.
- Captured responses are added beside the old ones, never in their place, so
  every unit run keeps decoding 2.14.21's, beta.40's, beta.46's, beta.49's,
  beta.56's and beta.59's next to the pins'.
- The real-alignment suites read books aligned by the older servers as well
  as the newer ones (item 2).
- Each release runs `scripts/live-check.sh --fresh` on an iPhone against the
  legacy servers too (`docker compose --profile legacy up -d`, then
  `setup.mjs` against `:8011`, `:8013`, `:8023`, `:8033`, `:8043` and
  `:8053`): against 2.14.21 it is required, since App Review's server runs
  it; against beta.40, beta.46, beta.49, beta.56 and beta.59 it is
  recommended. Those
  runs also exercise the older device-approval page in `approve-device.mjs`,
  which the pins' runs no longer reach. An Android release does the same with
  `scripts/android-live-check.sh --fresh`: against 2.14.21 it is required,
  since Google Play's reviewers use the same server; against beta.40, beta.46,
  beta.49, beta.56 and beta.59 it is recommended.
