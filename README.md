# Issa Reader

A native Apple client suite for **[Storyteller](https://storyteller-platform.dev/)** —
ebooks, audiobooks, and synchronised read-along on iPhone, iPad, Apple TV, Apple
Watch and the Mac — and its Android counterpart, for phones and Android Auto.

Written in Swift 6 for iOS 26, macOS 26, tvOS 26 and watchOS 26, built with
Xcode 27.1. The Android app is written in Kotlin with Jetpack Compose for
Android 11 and later; see [Android](#android).

<p align="center">
  <img src="docs/screenshots/ios-09-readalong-highlight.png" width="13%" alt="Read-along on iPhone: the sentence being narrated is highlighted">
  <img src="docs/screenshots/ios-24-book.png" width="13%" alt="A book's own screen on iPhone">
  <img src="docs/screenshots/ios-21-readalong-offer.png" width="13%" alt="Inside an ebook, the offer to download its read-along">
  <img src="docs/screenshots/ios-22-catalog.png" width="13%" alt="Browsing an OPDS catalog on iPhone">
  <img src="docs/screenshots/ios-23-ask.png" width="13%" alt="Ask about this book, answered from the part already read">
  <img src="docs/screenshots/ios-20-signin.png" width="13%" alt="The sign-in screen, with the way in without a server">
  <img src="docs/screenshots/android-01-readalong.png" width="13%" alt="Read-along on Android">
</p>
<p align="center">
  <img src="docs/screenshots/watch-01-home.png" width="16%" alt="Apple Watch: the book to resume">
  <img src="docs/screenshots/watch-02-now-playing.png" width="16%" alt="Apple Watch: Now Playing">
  <img src="docs/screenshots/watch-03-library.png" width="16%" alt="Apple Watch: the library's read-along books">
  <img src="docs/screenshots/watch-04-downloading.png" width="16%" alt="Apple Watch: a book downloading">
</p>
<p align="center">
  <img src="docs/screenshots/macos-02-library.png" width="33%" alt="The library on the Mac">
  <img src="docs/screenshots/macos-03-catalog.png" width="25%" alt="A catalog on the Mac">
  <img src="docs/screenshots/tvos-03-library.png" width="39%" alt="The library on Apple TV">
</p>

Top row: iPhone (read-along; a book; the read-along offered from inside its
ebook; a catalog; Ask; sign-in) and Android. Middle: Apple Watch. Bottom: the
Mac and Apple TV. Every book shown is in the public domain or invented for the
tests.

## Download

| | |
| --- | --- |
| iPhone, iPad, Mac and Apple TV | **[Issa Reader on the App Store](https://apps.apple.com/app/issa-reader/id6806803431)**. One listing covers all four; it is free, with nothing to buy inside |
| Apple Watch | Part of the iPhone app from 1.11.0: install Issa Reader on the iPhone and the Watch app is offered on the paired Watch |
| Android | **[Issa Reader on Google Play](https://play.google.com/store/apps/details?id=com.benjaminissa.issareader)**, for Android phones, with Android Auto. It is free, with nothing to buy inside. To build it from source instead, see [Android](#android) |

Either way you need a [Storyteller](https://storyteller-platform.dev/) server
to sign in to, or EPUB books of your own to open without one.

## About Storyteller

[Storyteller](https://storyteller-platform.dev/) is a self-hosted platform that
automatically aligns an ebook with its audiobook, so you can move between
reading and listening and keep your place. It does the genuinely hard part:
transcribing the narration, matching it to the text, and writing the result into
the EPUB as standard [media overlays](https://www.w3.org/TR/epub-33/#sec-media-overlays).
Everything this app does with narration rests on that alignment.

- **Documentation** — <https://storyteller-platform.dev/>
- **Source** — <https://gitlab.com/storyteller-platform/storyteller> (MIT)
- **Self-hosting guide** — <https://storyteller-platform.dev/docs/installation/self-hosting/>
- **The official Storyteller apps** — <https://storyteller-platform.dev/docs/reading/storyteller-apps/>

Storyteller ships its own cross-platform apps, and they are the supported way to
read a Storyteller library. If you want the officially maintained client, start
there.

This project is independent and unaffiliated. It exists because a client written
for one family of platforms can lean on things a cross-platform one reasonably
does not: TextKit 2 pagination, WidgetKit, CarPlay, a tvOS app, a real Mac app,
Handoff between them. That is a narrower goal, not a better one.

No code is taken from Storyteller's own clients. This talks to a server over its
documented HTTP API, the same as any other client, and the alignment data it
reads is standard EPUB 3 — so nothing here requires Storyteller to change to
accommodate it.

## What works today

| | |
| --- | --- |
| Sign-in | Two routes on iPhone and Mac — the server's own login page in the system browser, or a pairing code — both ending in the same token. The browser route covers a password and every identity provider the server offers, so nobody has to know which kind of account they have. The device authorization grant ([RFC 8628](https://www.rfc-editor.org/rfc/rfc8628)) is the only route on Apple TV; verified end to end against Keycloak on iPhone and Apple TV |
| Library | Whole catalogue in one fetch, cached locally; instant search, and every shelf and Explore rail derived on device |
| Reader | Native TextKit 2 layout, read as pages or as one long page that scrolls, six bundled faces, four page themes, adjustable size and leading |
| Read-along | SMIL media overlays parsed into a book timeline; the highlight tracks real narration with exact glyph rectangles and turns pages to follow it. From 1.11.0, Resume opens whichever edition is already on the device, and a book opened as its ebook offers its read-along from inside the reader: download it while you read, then switch to it on the same sentence |
| Links and footnotes | From 1.13.0. Tap a footnote's number to read the note over the page, without leaving it. A link to another part of the book goes there, with a button to come back to the same place; a web link opens in the browser and an email link in the mail app. On unless turned off in Settings › Reading. iPhone, iPad, Mac and Android, not Apple TV |
| Look Up | From 1.13.0. Press and hold a word in a book and choose Look Up for its meaning: from Apple's dictionary on iPhone, iPad and Mac, and on Android from an English dictionary inside the app, which needs no connection and can hand the word on to another app. On unless turned off in Settings › Reading. Not on Apple TV |
| Sync history | From 1.14.0. Where you have been in a book and how your place got there: when you started, paused or skipped, when a sleep timer was set and ran out, and what arrived from another device. Tap a place to go back to it, and Undo to return. In the reader's ••• menu and beside the sleep timer in the player; on Apple Watch, a short list under More. Kept on the device for 30 days and never sent. On unless turned off in Settings › Sync history |
| Playback | Variable rate with pitch correction, chapter and sentence navigation, Now Playing on the lock screen |
| CarPlay | Shelves and chapters as CarPlay lists, Now Playing, and a resume that lands on the sentence you left — the reader and the audiobook share one position anchor |
| Controls | Every external control remappable per surface — phone, CarPlay, headphones — including a car's steering-wheel buttons |
| Apple TV | Device-code sign-in, poster-shelf library, and a real page of the book with the spoken sentence highlighted, chapter marks on a timeline, and page turns from the remote |
| iPhone Duo | Closed, the reader's tools stand in a rail down the side below the sensor bar, and the shelf keeps three covers across. Open and held wide, a book reads as two pages either side of the fold, and the library shows the shelf and the chosen book side by side with the divider on the fold. Propped open like a laptop, a narrated book shows the sentence being read on the upright half and the player on the flat one. Every other iPhone and iPad draws what it did before |
| Android foldables | Open and held like a book, a Galaxy Z Fold or Pixel Fold reads as two pages either side of the hinge, and the library shows the shelf and the chosen book side by side with the divider on the hinge; closed, or wherever two good pages do not fit, one page, as on any phone. Folding and unfolding keep the same words on screen, and nothing reopens. Turned and propped open like a laptop, a narrated book shows the sentence being read on the upright half and the player on the flat one. Every other Android phone and tablet draws what it did before |
| Mac | Sidebar library, each book in its own window, menu-bar transport, `issareader://` links and Handoff |
| Apple Watch | Read-along books on the wrist, with the iPhone left behind. The Watch signs in from the iPhone, or with a pairing code of its own; lists the library's read-along books; downloads them over Wi-Fi; and plays them through headphones or its speaker, with chapters, speed, a sleep timer, the Crown for volume, complications and a Smart Stack card. The place is saved to the server, so the iPhone picks up where the Watch stopped and the other way round. Watch Settings on the iPhone chooses which books are kept there and how much room they may take |
| Ask about a book | A question about the story so far, answered on the device by Apple Intelligence from the part you have actually read — never from further on. On by default where the device can run it, and off in Settings. An on-device search model (~307 MB, on 4 GB+ Apple devices with a 16-core+ Neural Engine) improves scene retrieval across long books completely offline. From 1.12.1 it downloads by itself when Apple's servers or an AI account is switched on: at once on Wi-Fi, and on cellular or Low Data Mode only after asking. Once removed, it stays removed until Download is tapped. Apple's servers send a question, with the book up to your place, to Apple's Private Cloud Compute instead: off until you turn them on in Settings › Ask AI, then offered per question or as the default; iPhone, iPad and Mac with Apple Intelligence, not Apple TV. Your own Anthropic or OpenAI account (an API key, or a ChatGPT sign-in), added in Settings › Ask AI, adds that provider as a choice — and brings Ask to devices without Apple Intelligence, Android included. From 1.11.0, in a later book of a numbered series, Apple's servers or your own account can also be asked across the earlier books you have downloaded, and a question can be spoken instead of typed, transcribed on the device. From 1.12.1, "Ask across a series" (Settings › Ask AI › Book extras, on by default) also downloads by itself, when you download a book in a series, the ebooks of the earlier books that are under 30 MB, so a question can reach them. They are listed only in Downloads & storage, and are removed with the last later book that needed them, or all at once when the switch is turned off. Settings › Ask AI says beside each choice what it is sent |
| Widget | Current book, chapter and progress from a shared App Group snapshot |
| Books from your files | With or without a server, a DRM-free EPUB chosen from Files or iCloud Drive is copied into the app and read on that device alone, with read-along narration when it has media overlays. Kept apart from the server's library and never sent to it; passages leave the device only if you ask Apple's servers or your own AI account a question about the book. iPhone, iPad and Mac, not Apple TV |
| Catalogs | Add an [OPDS](https://opds.io/) catalog by its address, from the sign-in screen or beside the books from your files, with no Storyteller server needed: browse its shelves, search it, and download its EPUBs into the same list. OPDS 1.2 and 2.0 feeds; a catalog's own username and password where it asks for one (HTTP Basic or Digest), sent only to the address you confirmed. iPhone, iPad, Mac and Android, not Apple TV |
| Android | The iPhone app on Android phones: the same sign-in, library, reader, read-along, player, remappable controls, books from your files, catalogs, widget and Ask (by Gemini Nano, where the phone has it, and off until you turn it on; with your own key, ChatGPT plan or AI server and the on-device search model (165 MB, downloaded on Wi-Fi when you connect an account, from 1.12.1), as on the iPhone; across a series and by voice from 1.11.0, with the earlier books' small ebooks fetched for a series question from 1.12.1), with Android Auto in CarPlay's place |

## Layout

```
Packages/
  IssaCore      models, networking, auth, sync, downloads
  IssaEPUB      EPUB container and package parsing, SMIL media overlays
  IssaRender    XHTML to styled text, TextKit 2 pagination, highlight geometry
  IssaPlayback  audio engine, read-along coordinator, control remapping
  IssaUI        design tokens, type ramp, bundled fonts
  IssaAsk       per-book text index, bounded retrieval, on-device answering
  IssaWatchCore the Apple Watch's decisions, and the link between it and the iPhone
Apps/
  IssaReader-iOS      iPhone and iPad, plus the CarPlay scene
  IssaReader-macOS    native Mac app
  IssaReader-tvOS     Apple TV
  IssaReader-Watch    Apple Watch app, carried inside the iPhone app
  IssaWidgets         WidgetKit extension
  IssaWatchWidgets    the Watch's complications and Smart Stack card
  Shared              views and app model used by more than one platform
Android/              the Android app and its modules (see "Android" below)
Tools/
  docker    local Storyteller + Keycloak stack and its provisioning scripts
  scripts   fixture generation, and the app-icon generators (see Tools/design/app-icon/ICON.md)
  design    the app icon's SVG masters and spec
```

The Xcode project is generated from `project.yml` (the Watch's targets are in
`project.watch.yml`, which it includes) and committed. Change targets and
settings there: a change made in Xcode is lost at the next generation.

Run `xcodegen generate` after changing either file, after adding, moving or
deleting a file under `Apps/`, or after updating a package, and commit what it
changes. `scripts/xcode-project.py check` says whether the committed project is
up to date. If it conflicts in a merge, do not merge it by hand: resolve the
other files, run `xcodegen generate`, and `git add IssaReader.xcodeproj`.

## Getting started

```bash
open IssaReader.xcodeproj
swift test             # the package suites; no server needed
brew install xcodegen  # only to change the project (see "Layout")
```

To sign and run on a device, create `Signing.local.xcconfig` next to
`Signing.xcconfig` with your own team:

```
ISSA_TEAM_ID = ABCDE12345
```

It is gitignored and overrides the defaults. `docs/RELEASE.md` covers what
shipping to TestFlight needs beyond that.

### A local server to talk to

```bash
cd Tools/docker
npm install
npx playwright install chromium
docker compose up -d
PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
```

`docker compose up` brings up Storyteller `web-v2.14.27` and Keycloak;
`setup.mjs` waits for both, creates an admin account, wires Keycloak in as an
OIDC provider with group-derived permissions, and smoke-tests the endpoints the
client depends on. It is idempotent, and drives Storyteller's first-run screen
through Playwright's Chromium, hence the install step.

Everything must agree on **one host**. Auth.js sets the PKCE `state` cookie on
the origin that begins the OIDC redirect and reads it back on the callback, so
mixing `localhost` with the LAN address fails with "state value could not be
parsed" — and the LAN address is the only one a phone or Apple TV can reach.

```bash
node Tools/docker/verify-device-flow.mjs      # full sign-in round trip
node Tools/docker/verify-oidc-claims.mjs      # the claims Keycloak issues
scripts/release.sh --archive-only             # archive all three apps
```

The realm in `Tools/docker/keycloak/realm-issa.json` is imported only when
Keycloak does not already have it, so an edit to it takes
`docker compose up -d --no-deps --force-recreate keycloak` before anything can
see it; `verify-oidc-claims.mjs` then says whether the tokens and userinfo
carry `email_verified` and the reader's group. `--no-deps` because Keycloak
depends on Storyteller: run from any checkout but the one that started the
stack, a worktree say, Compose finds Storyteller's data mount changed and
recreates it too, on that checkout's empty `data/storyteller`. Keycloak's own
mount follows the checkout it is recreated from, so recreate it from the main
one once the edit has landed. Two things about that file are easy to
break. The `reader` user's `id` is pinned, because it becomes the `sub`
Storyteller links the account by, and a fresh one on re-import gets the sign-in
refused. And a client scope's `description` holds 255 characters: a longer one
stops Keycloak starting at all.

Keycloak runs in the `storyteller` container's network namespace, so
recreating `storyteller` (after moving its pin, say) leaves Keycloak on a
namespace that no longer exists, with nothing on :8080 and no error. Follow
it with `docker compose up -d --force-recreate --no-deps keycloak`.

Storyteller 3 (`web-v3.0.1`) runs beside it, on port 8003, for checking the
client against both generations. It needs its own **copy** of the library: 3.x
migrates the database one way, Storyteller 2 cannot open the result, and
the copy is tied to the `STORYTELLER_SECRET_KEY` it first boots with.

```bash
cd Tools/docker
# Guarded: `cp -R` into a directory that exists copies *inside* it, so a
# second run would leave the server on the old copy with a nested new one.
docker compose stop && { [ -e data/storyteller-v3 ] || cp -Rp data/storyteller data/storyteller-v3; } && docker compose up -d
docker compose --profile v3 up -d
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8003 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
```

The provisioning scripts take `STORYTELLER_URL` for either server.

The older tags the client must still work with run beside them under
`--profile legacy`: `web-v2.14.21` on port 8011, the version App Review's
server runs, `web-v2.14.23` (the 2.x pin before 2.14.27) on 8031 (not 8021,
which macOS's own ftp-proxy holds on localhost),
`web-v3.0.0-beta.68` (the pin before 3.0.1) on 8073,
`web-v3.0.0-beta.61` (the pin before beta.68) on 8063,
`web-v3.0.0-beta.59` (the pin before beta.61) on 8053,
`web-v3.0.0-beta.56` (the pin before beta.59) on 8043,
`web-v3.0.0-beta.49` (the pin before beta.56) on 8033,
`web-v3.0.0-beta.46` (the pin before beta.49) on 8023, and
`web-v3.0.0-beta.40` on 8013. Each needs its own copy of the
data its newer pin started from, taken **before** that pin moved, because a
newer server migrates the database one way and an older one must never be
handed data a newer one has migrated.

So the copies below are made once, while `data/storyteller` and
`data/storyteller-v3` are still the old pins' — at the latest, just before a
pin moves. After a move, copying them hands the old servers migrated data;
take the copy from a backup made before the move instead, and if there is
none, there is no safe copy to make. Make them before the first
`--profile legacy up`, too: Compose creates a missing bind-mount directory
empty, and the guards (which keep a second run from nesting a copy inside the
first) would then keep the empty one.

```bash
cd Tools/docker
docker compose --profile v3 stop
# Only while the pins are still the old ones; see above.
[ -e data/storyteller-legacy ] || cp -Rp data/storyteller data/storyteller-legacy
[ -e data/storyteller-v3-legacy ] || cp -Rp data/storyteller-v3 data/storyteller-v3-legacy
# beta.46's copy was taken from data/storyteller-v3 before beta.49 first booted on it,
# beta.49's before beta.56 did, beta.56's before beta.59 did, beta.59's before
# beta.61 did, beta.61's before beta.68 did, and beta.68's before 3.0.1 did;
# 2.14.23's was taken from data/storyteller before 2.14.27 first booted on it.
[ -e data/storyteller-v3-beta46 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta46
[ -e data/storyteller-v3-beta49 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta49
[ -e data/storyteller-v3-beta56 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta56
[ -e data/storyteller-v3-beta59 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta59
[ -e data/storyteller-v3-beta61 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta61
[ -e data/storyteller-v3-beta68 ] || cp -Rp data/storyteller-v3 data/storyteller-v3-beta68
[ -e data/storyteller-v2-14-23 ] || cp -Rp data/storyteller data/storyteller-v2-14-23
docker compose --profile legacy up -d
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8011 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8013 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8023 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8033 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8043 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8053 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8031 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8063 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
STORYTELLER_URL=http://$(ipconfig getifaddr en0):8073 PUBLIC_HOST=$(ipconfig getifaddr en0) node setup.mjs
```

They are not restarted on their own; `docker compose --profile legacy stop`
puts them away after the smoke run.

With a server up, `scripts/live-check.sh` runs the release rule's live checks
(`.agents/skills/release/rule.md`) on an iPhone or iPad simulator:

```bash
scripts/live-check.sh http://$(ipconfig getifaddr en0):8003 v3-iphone
scripts/live-check.sh http://$(ipconfig getifaddr en0):8001 v2-ipad --device "iPad Pro 11-inch (M5)"
scripts/live-check.sh http://$(ipconfig getifaddr en0):8001 v2-duo --device "iPhone Duo"
```

The iPhone Duo runs on its outer display: the simulator cannot be opened from
the command line, so the inner display and the folded poses are checked in
Device Hub.

It installs the app afresh and signs it in by device code, approving the code
through `approve-device.mjs` as the fixture admin. `Apps/IssaLiveUITests` then
drives the real app through the library, Settings › Advanced's server version,
a book's status label and a page read, and the script asks the server whether
the position arrived and, on 3.x, whether the book was filed. `--audio` adds a
read-along crossing the end of an audio file, out of the speakers: the script
puts the book back at its first chapter, the test sends the app Home a quarter
of a minute into the first file and brings it back once the second has begun,
and the crossing is judged twice: by the server's position reaching a later
chapter, since a player stuck at the file's end still shows Pause, and by the
app's log holding the `audio file change` line the player writes at each one
(`fileChange` in the summary). Neither can hear, so a book playing silently
passes both. `--fresh` clears the simulator's keychain, so the pairing is
a real one rather than a remembered token. The verdicts, screenshots and the app's log land in
`.build/live-check/<label>/`. `--platform tvos` runs the television's share on
the Apple TV simulator, by remote: the pairing, the library, the session and
the server version.

## Android

`Android/` is the same app for Android phones, with Android Auto, written in
Kotlin and Jetpack Compose. It is a port, not a second design: every module
mirrors a Swift package and passes that package's own test suites, read from
the same fixtures. It looks like the iPhone app, with the same screens, type,
colours and covers, while the system's own controls are Material 3 in the
app's palette and the system text is Roboto.

| Swift | Android | |
| --- | --- | --- |
| IssaCore | `:core` | models, networking, auth, sync, downloads |
| IssaEPUB | `:epub` | EPUB container and package parsing, SMIL |
| IssaRender | `:render`, `:render-android` | the chapter parser (same text, same offsets), then pagination with `StaticLayout` |
| IssaPlayback | `:playback`, `:playback-android` | the coordinators and control remapping, then Media3 ExoPlayer |
| IssaUI | `:ui` | palette, type ramp, the bundled fonts (read from IssaUI's resources), Material Symbols |
| IssaAsk | `:ask`, `:ask-android` | the same engine, answered by Gemini Nano through ML Kit; the optional search model on LiteRT-LM |
| Apps/Shared, Apps/IssaReader-iOS | `:app` | the app model, the screens, the media service and Android Auto, the widget and shortcuts |

The platform's own features stand in for the Apple ones:

| Apple | Android |
| --- | --- |
| Sign-in browser | Chrome Auth Tab, or a pairing code where Auth Tab is unsupported |
| CarPlay | Android Auto: the same three tabs, the chapter queue, the rate button, plus voice search |
| Siri's "Continue reading" | a "Continue reading" launcher shortcut |
| Spotlight | recent books as launcher shortcuts |
| WidgetKit | a home-screen widget (Glance) |
| Apple Intelligence | Gemini Nano, on the phones that have it |
| iPhone Duo | foldables such as the Galaxy Z Fold and Pixel Fold: two pages either side of the hinge, the shelf beside the chosen book, and the table pose for a narrated book |
| Handoff | none |

Building it needs JDK 21 and the Android SDK (platform 37, build tools 36);
Android Studio brings both. The Gradle wrapper fetches everything else.

```bash
cd Android
echo "sdk.dir=$HOME/Library/Android/sdk" > local.properties   # wherever the SDK is
./gradlew test                  # every module's suites; no device or server needed
./gradlew :app:installDebug     # onto the attached phone or emulator
```

Ask's optional search model is not in the repository or in a debug build. A
release bundle carries it as an on-demand Google Play asset pack
(`:ask_search_model`), which `scripts/android-fetch-ask-model.sh --stage`
fills before the bundle is built; an app Play did not install downloads the
same file from this project's GitHub Release
(`Models/embeddinggemma-2-litertlm`). Nothing above needs the file.

The suites take the repository's root from the build, so they read
`Packages/*/Tests/Fixtures` in place. `scripts/android-release-tests.sh` runs
them under the release switch, and `.agents/skills/release/rule.md` has the
rest of the Android release rule. Point an emulator at the local server below
by the Mac's LAN
address, as a phone is: the emulator reaches it too, and the server's sign-in
has to see one host throughout (see below). `10.0.2.2`, the emulator's name for
the Mac, would be a second one.

## Notes on the server

This client is built for Storyteller 3 and tested against `web-v3.0.1`. It
also works with Storyteller 2 from `web-v2.14.21`, which is what App Review's
server runs, and will until at least 2 April 2027; `web-v2.14.27` is the 2.x
release it is tested against. It is still checked against `web-v2.14.23`,
`web-v3.0.0-beta.68`, `web-v3.0.0-beta.61`, `web-v3.0.0-beta.59`,
`web-v3.0.0-beta.56`, `web-v3.0.0-beta.49`,
`web-v3.0.0-beta.46` and `web-v3.0.0-beta.40`. It tells
the generations apart by feature, not by version string: `GET
/api/v2/server/public` exists only on 3.x, while a self-built 3.x image
reports its package version, which is still a 2.x number. Where they differ it
adjusts. Shelves, category scores and a read-along's grade exist only on 3.x,
and are left out on 2.x. A place is saved through 3.x's own progress route where
`/server/public` lists `progress-sync/v3`, and as 2.x takes it everywhere else. Covers come from 3.x's content-addressed image route rather than the
cover route, which on 3.x only redirects. A status's label is shown where 3.x
lets an admin rename one. A book with no status, which 3.x allows and does not
advance, is shelved and advanced as 2.x would have. Settings › Advanced shows
the server's version beside the capabilities it offers.

The 3.x aligner also writes audio-only entries into read-along books — music,
credits, a chapter that is only narration — which share a sentence's place in
the text. Those are recognised from the book itself rather than the server,
because books aligned by either generation sit side by side on a 3.x server.

On 2.14.21, `GET /api/v2/books` takes no query parameters and returns the whole
library in one array, including this user's reading position and status. That
shapes the whole client, and in its favour: the catalogue is ingested once and
every search, filter and shelf is then built on device, which is faster than
round-tripping and works with no network at all.

A few details of the API are worth knowing if you are writing a client of your
own, and each is documented where the code handles it: dates arrive in three
formats and `StorytellerDate` parses all of them; `expires_in` on a token
response is not a duration, so validity is established by calling the API rather
than by arithmetic; `slow_down` in the device grant is a plain rate limit, so a
client should hold its polling interval steady rather than backing off the way
RFC 8628 §3.5 describes; and a book can be marked `ALIGNED` before its media
overlays are present, so narration is offered only once the timeline actually
has entries. All four were confirmed against a running instance, and all four
are straightforward to accommodate.

## Fonts

Six families ship with the app, all under the
[SIL Open Font License 1.1](https://openfontlicense.org/):

| | |
| --- | --- |
| [Literata](https://github.com/googlefonts/literata) | the default reading face |
| [Source Serif 4](https://github.com/adobe-fonts/source-serif) | |
| [Newsreader](https://github.com/productiontype/Newsreader) | |
| [Public Sans](https://github.com/uswds/public-sans) | also the interface face |
| [Lexend](https://github.com/googlefonts/lexend) | offered for reading proficiency |
| [OpenDyslexic](https://opendyslexic.org/) | |

Each licence is next to the fonts in
`Packages/IssaUI/Sources/IssaUI/Resources/Fonts/`.

## Dictionary

The Android app's dictionary is made from
[Open English WordNet 2026](https://github.com/globalwordnet/english-wordnet),
derived from Princeton WordNet, under
[CC BY 4.0](https://creativecommons.org/licenses/by/4.0/).
[`Tools/scripts/make-english-dictionary.py`](Tools/scripts/make-english-dictionary.py)
builds it, and its notice is in the app under Settings › Reading › Fonts &
licences. iPhone, iPad and Mac use Apple's own dictionary, and nothing is shipped
for them.

## Models

The optional on-device semantic search helper uses Google's
[`google/embeddinggemma-2`](https://huggingface.co/google/embeddinggemma-2)
(Apache 2.0; subject to Google's Gemma Prohibited Use Policy).

- **iPhone, iPad and Mac:** a single text-only Core ML INT8 package, built from
  Google's weights by [`scripts/convert-embedding-model.py`](scripts/convert-embedding-model.py).
  It is published as a GitHub Release of this repository and as an App Store
  asset pack. The app asks Apple first and falls back to the release. It is
  fetched when the reader taps Download in Settings › Ask AI, or by itself when
  they switch on Apple's servers or an AI account (on Wi-Fi; on a metered
  network only once they say so).
- **Android:** Google's own build of the same model for its LiteRT-LM runtime,
  one 165 MB file used exactly as Google published it. Google Play delivers it
  as part of the app when a reader asks for it or connects an AI account, and
  the app falls back to this repository's GitHub Release.

Whichever way a file arrives, the app checks it against a size and a SHA-256
digest built into the app before loading it. Where each model comes from, its
digests, and how to rebuild or check it are recorded in [`Models/`](Models/).

## Licence

MIT — see [LICENSE](LICENSE). Storyteller itself is MIT, and the EPUB fixtures
used in the tests are Project Gutenberg texts or invented for them.
