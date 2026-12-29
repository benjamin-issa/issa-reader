# Shipping a build

```
scripts/release.sh
```

That bumps `CURRENT_PROJECT_VERSION` in `project.yml` by one, regenerates the
Xcode project, then archives and uploads **iOS, tvOS and macOS** to App Store
Connect. The bump changes both `project.yml` and `IssaReader.xcodeproj`: commit
them together. Useful variations:

```
scripts/release.sh --platforms macos              # one platform
scripts/release.sh --build 18                     # a specific number, no bump
scripts/release.sh --build 18 --destination export  # local .ipa/.pkg, no upload
scripts/release.sh --archive-only                 # stop after archiving
```

Uploading is the one outward-facing step, and it consumes a build number
permanently. The script checks App Store Connect first and refuses to start a
six-minute archive it already knows will be rejected.

Building needs Xcode 27.1 (the 27.1 SDKs): iPhone Duo's reserved regions and
`toolbarVerticalEdge` exist from 27.1, behind `#available`, so a 27.0 SDK does
not compile them. The iPhone's UI tests below also need the iOS 27.0 simulator
runtime for every row but the Duo's, and 27.1 for the Duo's;
`xcodebuild -downloadPlatform iOS` installs the latest.

## Credentials

Two files in the home directory, read at run time and never hard-coded:

| File | What it is |
| --- | --- |
| `~/.app-store-connect-key.p8` | the App Store Connect API private key |
| `~/.app-store-connect-key.json` | `{"keyID": …, "issuerID": …}` beside it |

**`xcodebuild` cannot use the account signed into Xcode.** There is no
`Xcode-Token` keychain item for it to read, so every command-line invocation
prints `error: exportArchive No Accounts` and cannot mint or refresh a
provisioning profile. The API key is the only route from the command line, for
signing as well as for uploading. `scripts/asc-api.py` mints the ES256 JWT the
same key needs for direct API calls:

```
scripts/asc-api.py platforms                 # which platforms the record carries
scripts/asc-api.py builds --platform MAC_OS  # build numbers already spent
scripts/asc-api.py get '/v1/profiles'
```

### From a Claude cloud session

A cloud session has none of the files above, and should not: whatever is in it,
Claude can read. The Android release and the direct calls to both stores run
there from the session's environment instead. `release.sh` does not: it needs a
Mac.

Two network secrets are added to the environment's settings, for the session's
network proxy to use. The session never sees either one:

| Secret | For |
| --- | --- |
| an AWS key, for `kms.us-east-1.amazonaws.com` | asking AWS KMS to sign with the App Store Connect key, which is imported there and cannot be taken out again. Give it `kms:Sign` on that one key |
| the Play service account, for `androidpublisher.googleapis.com`, with the scope `https://www.googleapis.com/auth/androidpublisher` | every `android-play.py` request |

And these variables. The first four are not secret. The last four are, and
Claude can read them, so they belong in an environment used for releases and
nothing else:

| Variable | What it is |
| --- | --- |
| `ISSA_ASC_KMS_KEY` | the KMS key's id or alias. Set, `asc-api.py` signs with it and reads no key file |
| `ISSA_ASC_KEY_ID`, `ISSA_ASC_ISSUER_ID` | `keyID` and `issuerID`, as in the JSON file above |
| `ISSA_PLAY_CREDENTIALS` | the word `proxy`: `android-play.py` sends no token, and the proxy adds one |
| `ISSA_UPLOAD_KEYSTORE_B64` | the upload keystore: `base64 < issa-upload.jks` |
| `ISSA_UPLOAD_STORE_PASSWORD`, `ISSA_UPLOAD_KEY_ALIAS`, `ISSA_UPLOAD_KEY_PASSWORD` | `storePassword`, `keyAlias` and `keyPassword` ("The upload key", below) |

`android-release.sh` writes the upload key to a private folder, checks that the
password opens it, and deletes the folder when it ends.

## Signing as somebody else

Every Apple-account-specific value is in **`Signing.xcconfig`**: the team, the
bundle identifier, and the names of the App Store profiles that Release pins
to. `project.yml` refers to them as `$(ISSA_TEAM_ID)`, `$(ISSA_BUNDLE_ID)` and
`$(ISSA_…_PROFILE)`, one for each thing that is signed (the three apps, the
iPhone widgets, the asset downloader extension on iPhone and Mac, and the
Apple Watch app and its widgets), and
`scripts/release.sh` reads the same file to fill in the export plists, which
carry no identity of their own.

To build under a different account, do not edit that file — create
`Signing.local.xcconfig` beside it. It is gitignored, `#include?`d last, and
anything it sets wins:

```
ISSA_TEAM_ID = ABCDE12345
ISSA_BUNDLE_ID = com.yourname.issareader
```

The team identifier alone is enough to build and run. Shipping needs your own
App IDs and profiles, and the App Group has to be renamed to match everywhere
it is written. It is a literal string on both sides of a container lookup, so
these are changed together or not at all:

- the `.entitlements` files of the iPhone app, the widgets, the Mac app
  (Release and Eval), the asset downloader extension (iPhone and Mac), and the
  Apple Watch app and its widgets;
- `CurrentBookSnapshot.appGroup`;
- `BAAppGroupID` in the iPhone and Mac apps' `Info.plist`.

## One team, one App ID, and how a Release is signed

The App ID is `UNIVERSAL`, so a single record and a single Apple Distribution
certificate cover all three platforms. A Release is signed one of two ways, and
`ISSA_RELEASE_SIGN_STYLE` in `Signing.xcconfig` says which, for every target at
once:

- **`Automatic`**, the default, for Xcode Cloud ("Xcode Cloud", below).
- **`Manual`**, which `scripts/release.sh` passes for its own builds: an App
  Store profile created through the App Store Connect API and named in
  `Signing.xcconfig`. The rest of this section is about these.

Debug builds are left to automatic signing, which is all a simulator needs.

| Platform | `release.sh` signs | Profiles |
| --- | --- | --- |
| iOS | the app, the widgets, the asset downloader | `$(ISSA_IOS_PROFILE)`, `$(ISSA_IOS_WIDGETS_PROFILE)`, `$(ISSA_IOS_ASSETS_PROFILE)` |
| watchOS (inside the iOS app) | the Watch app, its widgets | `$(ISSA_WATCH_PROFILE)`, `$(ISSA_WATCH_WIDGETS_PROFILE)` |
| tvOS | the app | `$(ISSA_TVOS_PROFILE)` |
| macOS | the app, the asset downloader | `$(ISSA_MACOS_PROFILE)`, `$(ISSA_MACOS_ASSETS_PROFILE)` |

`release.sh` does not use automatic signing because of what it needs on a Mac:

- **It mints a Development profile before it reaches the distribution one, and
  a Development profile enumerates device UDIDs.** This team has registered iOS
  devices and no others, which is why tvOS and macOS never could use it.
- **It mints profiles through an Apple account signed in to Xcode.**
  `xcodebuild` cannot borrow that account, and the API key does not stand in
  for it: with nothing signed in, a target that needs a profile fails with
  "Authentication failed: Make sure a bearer token was provided". iOS used
  automatic signing until 1.9.0 and only ever worked off profiles Xcode had
  cached. The asset downloader extension, new in that release, had none, and
  could not be archived until iOS was moved to the same footing as the others.

An extension has to be signed with the certificate its app is, so an app and
its extensions change style together.

The Apple Watch app has no upload of its own. It is embedded in the iPhone
app's `Watch/` folder and reaches the store inside it, with the iPhone app's
version and build number (`project.watch.yml` states neither). It has two App
IDs of its own, the iPhone app's identifier with `.watchkitapp` and
`.watchkitapp.widgets` appended, and one profile for each, both of the
`IOS_APP_STORE` type. Both App IDs need the App Group, by the tick box under
"The things no API can do". `scripts/release.sh` hands both profiles to the
iOS export and reads the Watch app and its extension for the test fixture's
marker, as it does the iPhone's. Each of the two bundles has its own
`PrivacyInfo.xcprivacy`.

macOS needs one thing the other two do not: **a Mac Installer Distribution
certificate**, because a Mac App Store upload is a signed `.pkg` and the `.app`
inside it is signed with a different identity. `-allowProvisioningUpdates` will
*not* create that certificate for you.

A profile is one API call. The type is `IOS_APP_STORE`, `TVOS_APP_STORE` or
`MAC_APP_STORE`; the bundle identifier's record comes from
`scripts/asc-api.py get '/v1/bundleIds?filter[identifier]=…'` and the
certificates' from `/v1/certificates`. A Mac profile lists two certificates, the
others one:

```
# profile — note BOTH certificates. With only the distribution one, the export
# fails "Provisioning profile … doesn't include signing certificate
# '3rd Party Mac Developer Installer'".
scripts/asc-api.py post /v1/profiles <<'JSON'
{"data": {"type": "profiles",
          "attributes": {"name": "<the name in ISSA_MACOS_PROFILE>",
                         "profileType": "MAC_APP_STORE"},
          "relationships": {"bundleId": {"data": {"type": "bundleIds", "id": "<bundle id record>"}},
                            "certificates": {"data": [{"type": "certificates", "id": "<Apple Distribution>"},
                                                      {"type": "certificates", "id": "<Mac Installer Distribution>"}]}}}}
JSON

# installer certificate — a plain RSA-2048 CSR, then import key and certificate
# together as a PKCS#12, which is the only format `security import` accepts here.
openssl req -new -newkey rsa:2048 -nodes -keyout k.key -out k.csr \
  -subj "/CN=<your name>/O=<your name>/C=US"
scripts/asc-api.py post /v1/certificates   # certificateType MAC_INSTALLER_DISTRIBUTION
openssl pkcs12 -export -inkey k.key -in cert.pem -out k.p12 -passout pass:…
security import k.p12 -k ~/Library/Keychains/login.keychain-db -f pkcs12 -P … \
  -T /usr/bin/productbuild -T /usr/bin/productsign -T /usr/bin/codesign -T /usr/bin/xcodebuild
```

The reply's `profileContent` is the profile, base64-encoded. Decoded, it goes in
`~/Library/Developer/Xcode/UserData/Provisioning Profiles/`, named by the
reply's `uuid`, with the extension `.provisionprofile` on macOS
(`.mobileprovision` elsewhere).

`scripts/export/macos.plist` pins **both** identities explicitly. Left to choose,
Xcode picked the installer certificate to sign the app with and failed with
"this identity cannot be used for signing code".

Replacing the **Apple Distribution** certificate invalidates every cached App
Store profile on the machine, and so breaks every other project signing with the
same team at the same time. The installer certificate is a separate type and
carries no such risk.

## Xcode Cloud

Xcode Cloud can build and test the Apple apps without this Mac. It has run since
1.14.0, with these workflows:

| Workflow | Starts | What it does |
| --- | --- | --- |
| Checks | on a push to `release/`, or by hand | A push builds the apps and runs the package suites, the app suite and the player's menus. By hand it runs the release's checks (`scripts/ci-release-checks.sh`), about 3.3 hours of the month's. |
| TestFlight | by hand | Archives iPhone with Watch, Mac and Apple TV and sends them to App Store Connect. |
| UI sweep | by hand | The occasional sweep (`.agents/skills/ui-sweep/SKILL.md`). No release needs it. |
| Release | by hand | Archives the same three and sends them nowhere. |

`[ci skip]` in a commit's message keeps a push from starting "Checks". What it
relies on here:

- **The committed project**, and the `Package.resolved` inside it (README,
  "Layout"). Xcode Cloud does not run XcodeGen.
- **Automatic signing**, above. It archives with a temporary signature and signs
  for the store afterwards, with a certificate Apple keeps. This cannot be
  rehearsed on a Mac: with Xcode Cloud's own flags (`CODE_SIGN_IDENTITY=-
  AD_HOC_CODE_SIGNING_ALLOWED=YES CODE_SIGN_STYLE=Automatic`), Xcode here
  refuses even an empty iPhone app, with "has entitlements that require signing
  with a development certificate".
- **A shared scheme for each app**: `IssaReader-iOS` (which carries the Watch
  app), `IssaReader-macOS` and `IssaReader-tvOS`.
- **`ci_scripts/ci_post_xcodebuild.sh`**, which runs `scripts/archive-guards.sh`
  on every archive, as `release.sh` does, and fails the build if a guard does.
  Its folder and name are Apple's.

It numbers its own builds, starting from 1. Set the next number above every
build already uploaded, in App Store Connect → the app → Xcode Cloud → Settings
→ Build Number, before its first archive goes to TestFlight: the Mac App Store
refuses a lower one ("Build numbers", below). `CURRENT_PROJECT_VERSION` then no
longer says which build was shipped.

## The things no API can do

Three steps exist only as a checkbox in a web page. All have cost real time.

- **Putting an App ID in an App Group.** The API can register an App ID
  (`POST /v1/bundleIds`) and turn on its App Groups capability
  (`POST /v1/bundleIdCapabilities`, `APP_GROUPS`), but not say *which* group:
  the capability's `settings` are always null. Identifiers → the App ID →
  App Groups → **Configure** → tick the group → Continue → Save → Confirm. Do
  this before creating the App ID's profiles: saving it invalidates any that
  exist, and a profile made earlier grants no `group.` identifier at all. The
  asset downloader extension needed this in 1.9.0.

- **CarPlay.** Identifiers → the App ID → **Capabilities** tab → "CarPlay Audio
  App" → tick → Save. Not the *Capability Requests* tab, which is where you ask
  for it and which still reads "No Status" afterwards. The writable
  `capabilityType` enumeration has 28 values and none of them is CarPlay.
- **Adding a platform to the app record.** App Store Connect → Apps → Issa
  record → **Add Platform** in the left sidebar → macOS. Until that is done a
  macOS upload is rejected, and `scripts/asc-api.py platforms` will show only
  `IOS` and `TV_OS`.

## Build numbers

One `CURRENT_PROJECT_VERSION` for every target, on purpose: App Store Connect
counts build numbers per platform, so sharing one keeps the three apps legible
as a single release. `manageAppVersionAndBuildNumber` is `false` in every export
plist, so a reused number fails loudly as
`ENTITY_ERROR.ATTRIBUTE.INVALID.DUPLICATE` rather than being silently renumbered.
The counter never restarts for a new marketing version, because a macOS
`CFBundleVersion` must exceed every Mac build ever uploaded — iOS and tvOS would
allow a reset (Apple TN2420), the Mac App Store would not, and one shared counter
is the only way all three can carry the same number.

## Release tags

Every build submitted to App Review gets an annotated tag, `v<version>-<build>`
(`v1.10.0-77`), pushed to GitHub when the submission goes in:

```
git tag -a v1.10.0-77 <commit> -m "1.10.0 (77): the build submitted to App Review …"
git push origin v1.10.0-77
```

- The tag goes on the commit the build was **archived from**, usually
  "Version X (N)", not on `main`'s merge commit or the branch tip. To check,
  the archives `release.sh` leaves in `$TMPDIR/issa-release-<build>/` carry a
  `CreationDate` that should fall after that commit and before any later app
  change.
- The message opens "<version> (<build>): the build submitted to App Review",
  then says which platforms Apple received, when, and what the build carries.
- When platforms ship different builds, tag each build's commit and name its
  platform in the message.
- The build number is in the name because a version App Review sends back ships
  again as a new build, which gets its own tag. A pushed tag is never moved.
- These are plain tags, not GitHub Releases, which this repository keeps for
  the search model's files (`embeddinggemma-*`). TestFlight-only builds and
  Android releases are not tagged.

## macOS App Store specifics

- **The Mac's product is named "Issa Reader"**, not the target name. `PRODUCT_NAME`
  is set on that target alone, because the app menu comes from `CFBundleName`
  and the Dock from the bundle's filename on disk — macOS ignores a
  `CFBundleDisplayName` the filename does not match, which is why setting the
  display name alone left both reading "IssaReader-macOS". The consequence for
  this script: the fixture-leak scan must not glob on the product name, and no
  longer does. It globs for *bundles* and asks each one what its binary is
  called, reading `CFBundleExecutable` from the bundle's own `Info.plist`
  (`Contents/Info.plist` on the Mac, the top level on iOS and tvOS), so a rename
  carries the scan with it and a bundle that cannot answer fails the release by
  name. The "inspected no binaries" count is the backstop for an archive with no
  application bundle in it at all. It was never able to be more than that: on
  iOS the scan also covered the widget's executable, so a renamed app binary
  would have left the count at 1 and passed the release having never opened the
  app.
- **App Sandbox** is on in both configurations now. Debug signs with the Apple
  Development certificate rather than ad-hoc — ad-hoc gives the bundle a hash
  identifier, the sandbox cannot make a container from that, and the app trapped
  at launch. Debug deliberately carries no App Group, because that entitlement
  needs a profile and a macOS development profile needs a registered Mac;
  `PlaybackSettings` falls back to standard defaults when the group container is
  absent. Release has the group, granted by the store profile.
- **Hardened runtime** is on for Release.
- **`LSApplicationCategoryType`** is `public.app-category.books`. Without it the
  upload fails validation. `BOOKS` is a valid Mac App Store category — confirmed
  against `/v1/appCategories?filter[platforms]=MAC_OS`.
- A Release-signed build **will not launch on this machine** (`Launchd job spawn
  failed`): Gatekeeper refuses a Mac App Store signature outside the store. Test
  the sandboxed behaviour in the Debug build, which carries the same sandbox.

## The search model

Ask's search model is not in the app. It is downloaded once: when the reader
taps Download, or, from 1.12.1, by itself when they turn on Apple's servers or
an AI account (at once on an unmetered network, after asking on a metered one,
and never again after a Remove or Cancel until they tap Download). The files
reach the device one of two ways. The app asks the App Store for them first, as
an Apple-hosted asset pack, and falls back to this repository's GitHub Release.
Either way each file is held to a size and a SHA-256 digest compiled into the
app (`CoreMLEmbeddingModel.textManifest`) before the model's folder exists, and
the model is only ever loaded from that folder. Android does the same with
Google Play and its own file; see "Android" below.

What the files are, where they come from and how to rebuild them is in
[`Models/`](../Models/). `scripts/package-search-model.sh` does the rest:

```
scripts/package-search-model.sh fetch     # the files, from the public release, checked
scripts/package-search-model.sh package   # the asset pack, with Apple's ba-package
scripts/package-search-model.sh upload    # to App Store Connect
scripts/package-search-model.sh status
```

**A pack is not part of a build.** It is uploaded once and serves every build
that asks for its ID, so a release does nothing here unless the model changes.

**Who can use an uploaded pack:**

| Testers | What the pack needs |
| --- | --- |
| Internal TestFlight | nothing: the latest processed version is used |
| External TestFlight | its own TestFlight review. App Store Connect → the app → TestFlight → the asset pack → Submit for Review, after a build has been submitted. No API does this. Approved once, it serves every later build |
| The App Store | to be added to an app version's submission, and reviewed with it. The first time, it must go in with a version; later it can go alone |

Until a pack is approved for the testers a build went to, the store has no pack
for them, and the app takes the files from the GitHub Release. Apple's delivery
has its own failures too (fetches that hang, packs that never unpack), and they
end the same way. That fallback is why none of this holds a release up.

On a TestFlight build, on an iPhone with Apple Intelligence: with the model
removed and Download tapped once (to clear the no), switch Apple's servers off
and on over Wi-Fi: the model downloads with no question and the screen may
lock. With Wi-Fi off, the question appears; Wait for Wi-Fi leaves the card
waiting until Wi-Fi returns with the app in front; in Low Data Mode, Download
Now fetches it. Remove, then switch something on again: nothing downloads.
On the App Store build, start the automatic download on Wi-Fi and leave Wi-Fi
part of the way through: it stops and says it is waiting, and on Wi-Fi again it
carries on without starting from nothing. Lock the phone during an automatic
download: on unlocking, on Wi-Fi, it carries on. Quit the app in the middle of
one: the next launch on Wi-Fi carries it on.

**The extension.** Apple-hosted packs only work in an app that embeds a
downloader extension, in the app's App Group, and carries three keys in its
`Info.plist` (`BAAppGroupID`, `BAHasManagedAssetPacks`, `BAUsesAppleHosting`).
That is `IssaAssetDownloader-iOS` and `-macOS`. `scripts/release.sh` fails an
iPhone or Mac archive that lacks the extension or any of the keys, or whose
extension will not load on the oldest system the app supports: each of those
would leave every reader on the fallback with nothing to show for it.

**A different model** is a new release tag and a new pack ID, never new files
under an old one: every build already published holds the digests of the files
it was built for and would refuse anything else. Convert, record the files in
`Models/`, publish the release, change the pins, then package and upload.

## Before a release: the test run

The whole rule is in `.agents/skills/release/rule.md`, against the Storyteller
servers pinned in `Tools/docker/compose.yaml`. Its first two items are one
command:

```bash
scripts/release-tests.sh          # every package suite, then IssaSharedTests
```

It runs each suite one at a time under `ISSA_RELEASE_RUN=1`, so a suite whose
input is absent (the real-alignment books in `/tmp`, Apple Intelligence for
the real-model Ask suites) fails instead of skipping, and it fails the run on
any skipped test or a suite that printed no `Test run with` line. The record
is `.build/release-tests/summary.txt`.

`scripts/asc-api.py`, which the duplicate-build guard above relies on, has its
own tests against a loopback stub; they never reach App Store Connect:

```bash
python3 scripts/tests/test_asc_api.py
```

`test_android_play.py` and `test_android_upload_key.py`, beside it, do the same
for the two Android scripts that handle a key.

**If a read-along goes silent.** Export the log at once (it keeps six hours) and
note the lock screen's output icon. Read, around the time: `audio file change`
(readyAtStart, tap, volume, route, loadMs, outcome); `audio after its start` two
seconds later (status, waiting, item, route, deviceVolume, otherAudio, and
tapFrames, tapErrors and tapPeak when a tap is on); `audio route changed`
(reason, from, route); `audio boost stood down`; `audio watchdog woke late` (the
process was not running); `device locked`, `app went to the background`. On a
check before a release: lock the phone with a read-along on the speaker and
earphones nearby, let it cross two files, and confirm those lines say
`readyAtStart=true` and `route=Speaker`; once more with the book set louder,
`tapErrors=0` and a `tapPeak` above zero.

## Before a release: the Apple Watch

```bash
scripts/watch-ui-check.sh                  # 42 mm, 46 mm and the 49 mm Ultra
scripts/watch-ui-check.sh --only WatchPlayerTests 46mm
scripts/watch-ui-check.sh --purge          # after a hard kill
```

It builds the Watch app and `IssaWatchUITests` once, then for each size creates
a Watch simulator, runs every test, keeps the screenshots and deletes the
simulator. Every screen is opened from a fixture scene
(`-IssaUITestFixture -IssaUITestScene <name>`, and `-IssaUITestOpenURL <link>`
for a complication's tap, with `-IssaUITestOpenURLFirst` to hand it over just
before the app first comes to the front); what is playing is set by
`-IssaUITestPhoneNowPlaying now|late|stale` (the iPhone's word that a book is
playing), `-IssaUITestPhoneStartsAudio late|beforeModel` (watchOS's word that
the iPhone has started), `-IssaUITestWatchSounding <bookID>` (the Watch's
own player sounding that book) and `-IssaUITestCodeApprovedAfter <polls>`
(the code screen's library approves the first code it handed out once it has
been polled that many times); the books behind them are a real read-along
bundled with Debug builds only, so a book opens in the real player. The record is
`.build/watch-ui-check/summary.txt`. A whole run rewrites the three contact
sheets in `docs/screenshots/watch/_sheets/`, which a UI sweep reads and a release
does not. The sheets need a `python3` with Pillow.

`IssaWatchCoreTests` runs with the other package suites, on the Mac.

The simulators here are not paired with an iPhone, and a simulator has no
Crown, speaker or Bluetooth. Before a build with Watch changes goes to the
store, these are tried on a real Watch beside a real iPhone, and what was
seen is recorded:

- **Sign-in.** The Watch signs in from the iPhone with nothing typed; signing
  out on the iPhone signs the Watch out; "Sign out of this Watch" leaves the
  iPhone signed in; the code screen signs in a Watch whose iPhone is signed
  out.
- **Books.** "Add to Apple Watch" on the iPhone starts a download at once
  with Issa Reader open on the Watch, on Wi-Fi, off the charger, and the
  iPhone's ring follows it. With the Watch app closed, the book arrives when
  watchOS allows. Remove takes it off; Remove and Add again in quick
  succession leaves the book on the Watch. Off Wi-Fi the iPhone says
  "Waiting for Wi-Fi". A book too large for the Watch ends in "Not enough
  room" there, and in "Couldn't download" on the iPhone. A download that
  1.11.0 (79) left part-fetched resumes within about 20 seconds of opening
  the app, from where it had got to.
- **Listening.** The speaker and headphones; headphones taken off in the
  middle of a chapter; a phone call; the Crown's volume; double tap; the Now
  Playing controls; a book played to its end with the screen off. AirPods
  paired with the iPhone, chosen with the AirPlay button in the Watch's
  Control Centre while "Connect headphones" is up: the book starts by itself.
  After each try, Settings › Sound check says what the Watch answered; record
  it with whatever was seen.
- **Now Playing on the wrist.** With a book playing on the iPhone, raise the
  wrist: the Watch shows Now Playing. Go into the app (Settings, say), lower
  the wrist and raise it again: Now Playing again, after only a moment down as
  well. Force-quit the Watch app and open it: Now Playing. With the Watch app
  open on Home, start a book on the iPhone: Now Playing opens. Pause on the
  iPhone: the screen stays where it is. With each of these up when the iPhone
  starts a book — a Finished screen, the Remove question, "Sign out of this
  Watch?", a code screen and the player's Speed list — Now Playing comes up
  over it: the question and the list close with nothing removed or signed out,
  the code screen is still under Now Playing with its code (approving that code once back from Now Playing signs the Watch in), and the Finished
  screen and the sign-in news come back, unread, when Now Playing is left. Tap
  a complication while the iPhone plays: the book tapped opens, and the next
  raise shows Now Playing. After "Play on iPhone", the next raise shows Now
  Playing. Start the Watch's own book from the Action button and raise the
  wrist: its player, still playing, not the iPhone's Now Playing. Try the
  iPhone's cases with Auto-Launch Audio Apps on and off (Watch Settings ›
  General › Auto-Launch); with it off, Now Playing shows the next time the app
  is opened.
- **Places.** A place saved on the Watch offline reaches the server later and
  the iPhone opens there; "Picked up from iPhone" on the Watch; "Play on
  iPhone" with the iPhone app open, closed and not running; a bookmark made on
  the Watch appears on the iPhone.
- **Glances.** Each complication on a face, the Smart Stack card, a tap on
  each (it opens the player paused), and Always On.
- **The Action button.** Only workout and dive apps can claim it, so the
  wearer assigns the app's shortcut ("Play or Pause") to it once, in the
  Watch's Settings › Action Button. Try it with the app not running.
- **An older Watch.** A 32-bit Watch (`arm64_32`) runs the same build.

The App Store asks for Apple Watch screenshots once an app has a Watch app.
They are needed for an App Review submission, not for TestFlight.

## Before a release: the iPhone's UI tests

```bash
scripts/layout-sweep.sh --tests-only                    # every UI test once, about 1 h 15 min
scripts/layout-sweep.sh --only MenuTargetingFlowTests 402   # one class, on the 17 Pro
```

Builds once, then runs every test in `IssaLayoutUITests` on a 17 Pro, and
`DuoLayoutTests` on iPhone Duo's outer display, creating and **deleting** each
device. It keeps the pictures of failures only and leaves the contact sheets
alone. A skipped test fails the run. The record is
`.build/layout-sweep/summary.txt`.

`LayoutInvariantsTests` is the test for the tests: it feeds the invariants
hand-built trees shaped like each of the four bugs below and asserts that each
one fails. If those ever start passing, the layout tests have stopped working.

## Now and then: the UI sweep

No release waits for this. The maintainer asks for it, and
`.agents/skills/ui-sweep/SKILL.md` says when it is worth its time, how to run it
on each platform or on Xcode Cloud, and how to read what it draws.

```bash
scripts/layout-sweep.sh          # 375 / 402 / 440 and the Duo, about 1 h 45 min
scripts/layout-sweep.sh --all    # every width and the iPad, about 3.5 h
```

Builds once, then runs the layout invariants on one simulator at a time,
creating and **deleting** each device so peak disk is one of them. Contact
sheets land in `docs/screenshots/sweep/_sheets`, one per screen, every width
side by side with a hairline at `Metrics.screenMargin`.

Four of the recent shipped bugs were one bug — a subview with a rigid minimum
width larger than its container, or a margin that drifted from the token — and
each was found by eye, on one simulator, after shipping. Two of those four are
catchable by assertion. The other two are a control whose *inner* padding
drifted, and no assertion can see them: the text inside a `TextField` is not an
accessibility element and has no frame. **The contact sheets are the only
coverage for that class**, so a release can ship one until the next sweep.

The quick pass and `--all` both include iPhone Duo's outer display
(`iphone-duo-outer`, on iOS 27.1), where `DuoLayoutTests` measures the
reader's rail and the shelf. The
inner display cannot be reached from the command line: powering the outer
screen off with `simctl io … screenConfig` wedges the simulator. The inner
display held wide and tall, and the book and table poses, are walked in Device
Hub by hand; see the release rule.

`scripts/layout-sweep.sh --only DuoLayoutTests iphone-duo-outer` runs one test
class on one row and leaves the tracked sheets alone.

## Android

**Android goes to production with each App Review submission.** The build is
uploaded to Play's internal testing track and tried there first, with the
Android release rule in `.agents/skills/release/rule.md` run. When the Apple
build is submitted to App Review, the same version code is promoted to
production and to the closed and open testing tracks in one run
(`android-play.py promote <code> --track production --track alpha --track
beta`). A production release waits for Google's review, so the review server
stays up until it clears.

```
scripts/android-release.sh                # raise the build number, build the bundle
scripts/android-release.sh --build 18     # build this number, no raise
```

That raises `versionCode` in `Android/version.properties` by one, stages the
search model's file for its asset pack (below), builds `:app:bundleRelease`
(R8-minified, signed with the upload key), checks that the bundle is signed,
that no dex file holds the UI-test fixture and that the asset pack holds the
model's file, and leaves `IssaReader-<version>-<build>.aab`, its R8 mapping and
a note of what was built in `.build/android-release/`. The version name is
normally not Android's own:
the build reads `MARKETING_VERSION` from `project.yml`, so one release carries
one number on every platform. An Android-only release sets `versionName` in
`version.properties`, which wins (1.6.2, E-Ink mode, is the first); delete that
line once the Apple apps reach the number. The build number is Android's own
counter, because Play counts per app and refuses any number it has seen. Commit
`version.properties` with the release.

It also fails the bundle if R8's mapping lists AndroidX's `enableEdgeToEdge()`
helper (`androidx.activity.EdgeToEdgeApi*`) or any of the app's own classes
calls `Window.setStatusBarColor` or `setNavigationBarColor`, which Google Play
warns about; other libraries that still call them are listed.

The start-up guard is the other check of this kind (from 1.13.0). It reads the
classes the bundle's manifest names for Google's libraries to make by
reflection, and fails if one is missing or has lost its public no-argument
constructor, or if the manifest names none. R8 took that constructor from ML
Kit's registrar in every release build up to 1.12.1, and Gemini Nano never
started: ML Kit said so only in logcat, and a debug build kept the constructor.
The rule that keeps it now is in `Android/ask-android/consumer-rules.pro`.
`scripts/android-release.sh --check-bundle FILE.aab` runs this guard on a bundle
already built.

Both guards prove themselves on small files made for the purpose before every
build (`scripts/android-release.sh --guard-self-test` runs that alone), and need
`JAVA_HOME`, as the build does.

**The search model's asset pack (from 1.9.0).** Ask's optional search model
is one 165 MB file, Google's own, recorded in
`Models/embeddinggemma-2-litertlm/` and published as this project's GitHub
Release `embeddinggemma-2-litertlm-v1`. It is not in the repository. The
bundle carries it as an on-demand Play asset pack, `ask_search_model`
(`Android/ask_search_model`), which Play delivers when a reader taps Download
in Settings, or connects an AI account; where Play cannot, the app downloads
the same file from the GitHub Release, and either way holds it to the
manifest's size and SHA-256 before loading it.

`android-release.sh` runs `scripts/android-fetch-ask-model.sh --stage` before
it builds: the file is fetched from the release if this machine has no copy
(into `.build/ask-models/`, or use the one `ISSA_ASK_MODEL_FILE` names),
checked against `MANIFEST.tsv`, and placed in the pack's
`src/main/assets/`, which git ignores. After the build it reads the bundle
itself and stops unless the pack holds that one file, at that size and
SHA-256, and nothing else. A bundle is about 200 MB with the pack in it.

Only a bundle Play installed can be served the pack, so a debug build and a
sideloaded APK always take the GitHub path. bundletool's local testing stands
in for Play on a device, and one script uses it to try the pack's path:

```bash
scripts/android-pack-check.sh <adb serial>      # an arm64 emulator will do
```

It builds the debug bundle with the file staged, installs it with
`bundletool build-apks --local-testing` and `install-apks`, and runs
`PlayModelPackDeviceTest` on the device: the model has to arrive from the pack
(the download it could fall back to is pointed at nothing), match its size and
SHA-256, load and embed, and leave no pack behind.
`.build/android-pack-check/<label>.txt` is the record. It uninstalls the app
from the device before and after.

What it cannot show is Play itself, or the release build's own row. Internal
testing is the first place Play delivers the pack: tap Download in Settings ›
Ask AI about this book there, on a phone, before a build is promoted. The row
needs Ask on and something that can answer, Gemini Nano or a key.

A different model file is a new release tag, a new manifest and a new pin in
`EmbeddingModelDownloader.kt`, together (`EmbeddingModelPinTest` holds the
last two to each other); never a new file under a tag that has shipped.

Uploading is `scripts/android-play.py`, the Play Developer API's twin of
`asc-api.py`. It signs in as the service account in
`~/.google-play-sa-creds.json` (or `ISSA_PLAY_CREDENTIALS`), which needs access
to the app under the Console's Users and permissions. In a Claude cloud session
the network signs in for it ("From a Claude cloud session", above):

```bash
scripts/android-play.py upload .build/android-release/IssaReader-<version>-<build>.aab \
  --track internal --track alpha --notes Android/play/listing/en-US/release-notes.txt
scripts/android-play.py promote <version code> --track alpha --notes <notes>   # a build already on Play, onward
scripts/android-play.py listing Android/play/listing   # text, icon, feature graphic, screenshots
scripts/android-play.py status                          # each track and its releases
```

`upload` sends the bundle once and creates a *draft* release of it on every
track named: Play takes a version code only once, so a second upload of the
same bundle for another track is refused, and an app that has never been
published takes nothing but drafts. Once the first review has passed, `--publish`
rolls the release out instead: internal testing goes live at once, and a closed
track goes to Google's review. Internal testing is the quickest way onto your
own phone; every other track goes to Google's review. Sending it for review is done in the Console (Publishing
overview), once the app's declarations below are complete. The Console is also
where the testers and the staged rollout are chosen. The tracks are `internal`,
`alpha` (closed testing), `beta` (open testing) and `production`.

**A commit never cancels a review.** Every change `android-play.py` makes is
committed with `changesInReviewBehavior=ERROR_IF_IN_REVIEW`. Play's own
default, when a release of the app is in review, is to cancel that review and
submit the new changes in its place, silently. With the flag the commit is
refused instead, the script deletes its edit and says so, and the release in
review is left alone: wait for the review to finish and run the command again.
`status` commits nothing and is always safe.

The bundle is sent as a stream, so the upload's timeout (30 minutes) bounds a
stalled connection and Play's own processing of the bundle, not the transfer
of all 200 MB.

The store listing lives in `Android/play/listing/en-US/`: the title, the short
and full descriptions, the release notes, `graphics/` (the icon and the feature
graphic, drawn by `Android/play/make-graphics.py`) and `phoneScreenshots/`
(1080×1920, taken on an emulator signed into a local v2 server).

To take them: `adb shell wm size 1080x1920` and `wm density 420`, System UI's
demo mode for a 9:41 clock and full bars (`-e fully true` on the wifi, or it
shows no internet), and the media volume at zero so a read-along can play for
its highlight in silence. The fixture's Gap Book has no cover, so file it as
To read for the shots and put it back afterwards, with every other book the
shots touched. Look at each one before it goes up, and convert them to RGB:
Play refuses a PNG with an alpha channel. Reset `wm size` and `wm density`
afterwards.

The listing describes what this build does: nothing about Android Auto until
it has passed `android-auto-check.sh` and Play has approved the opt-in below.

### The upload key

Play App Signing holds the key that signs what users install. The repository
holds neither that key nor the upload key that signs what is sent to Play. The
upload key's properties file lives outside it, at
`~/.android-upload-key.properties` or wherever `ISSA_ANDROID_UPLOAD_KEY` points:

```
storeFile=/Users/you/keys/issa-upload.jks
storePassword=…
keyAlias=upload
keyPassword=…
```

`Android/app/build.gradle.kts` reads it. Without it a release build is
unsigned and `android-release.sh` refuses to go on. In a Claude cloud session
the script makes the file from four variables ("From a Claude cloud session",
above). To make the key:

```bash
keytool -genkeypair -v -keystore ~/keys/issa-upload.jks -alias upload \
  -keyalg RSA -keysize 4096 -validity 10000
```

Back it up. If it is lost, Play can reset the upload key from the console, but
that takes a request and a wait.

### The Play Console, once

Two of the answers below, the Data safety description of the search model's
download and the `dataSync` foreground-service description, must be changed in
the Console for 1.12.1 before a production rollout; internal testing is not
affected.

- **App access.** Reviewers need to sign in. Give them the App Review server
  (CLAUDE.md: Storyteller 2, `web-v2.14.21`, address and credentials kept
  outside this repository) and the steps: the server address, then "Continue
  in browser" and the account.
- **Data safety.** This follows PRIVACY-ANDROID.md. The answers below are a
  recommendation, and the form's answers are the developer's to give:
  - **Data the app sends to the reader's own server.** This goes to a server
    the reader chose and runs, not to the developer or anyone acting for them,
    so it is not declared as collected. Self-hosted media clients commonly
    answer the same way.
  - **ML Kit's diagnostics.** Declare these as collected, because they leave
    the phone for Google:
    - data types: "Device or other IDs", plus "App info and performance" ›
      "Diagnostics" and "Other app performance data";
    - purpose: "Analytics";
    - shared: no (Google's ML Kit disclosure says it passes them to no third
      party);
    - processed ephemerally: no;
    - collection: optional, because it starts only when the reader turns Ask
      on;
    - encrypted in transit: yes.
  - **The search model's download (from 1.9.0).** The file reaches the phone
    one of two ways when the reader asks for it, or connects an AI account (from
    1.12.1, on Wi-Fi or after "Download now"), and the app sends nothing of
    the reader's with either: no account of the app's, nothing about a book or
    a question. The model then runs on the phone, and what it computes stays
    in the book's index on the phone, which the form does not count as
    collected. The new way in changes the description, not any answer.
    - *From GitHub*, where Play does not deliver it. GitHub sees the IP
      address the request came from, as any file host does, which the form
      asks about only where an address is used to work out a location, and
      here it is not. No answer changes for this.
    - *From Google Play*, as an asset pack. The app now contains Play's asset
      delivery library, and Google's
      [disclosure for it](https://developer.android.com/guide/playcore/asset-delivery#terms-data-safety)
      says the library collects device metadata and the application's version,
      to serve the right pack and to keep installed packs across an update,
      encrypted, shared with no third party. Google adds that how to answer
      the form for it is the developer's decision. Decide it before the first
      build with the pack is sent for review; the form has not been changed
      for it.
  - **Sign in with ChatGPT (from 1.9.0).** Answer it as a reader's own API key
    is answered, because it is the same transfer by another credential: the
    reader's question and the book up to their place, sent to OpenAI only when
    they choose to, under their own account, after a screen that says what
    will be sent and to whom. Two things are new, and neither goes to the
    developer. The sign-in sends OpenAI a random identifier made for this
    installation, and OpenAI returns the account's email address, which is
    kept on the phone only and shown in Settings. If questions sent with a
    reader's own key are declared on the form, declare the same for the
    sign-in and add the identifier under "Device or other IDs" with the
    purpose "App functionality"; if they are not, on the ground that the
    reader sends them to their own account, the sign-in does not change that
    answer. Either way the two are answered alike.
  - **Deletion.** The developer holds no data, so there is nothing to request
    deleted. Point to PRIVACY-ANDROID.md.
  - **Privacy policy URL.** PRIVACY-ANDROID.md as published (the Apple apps keep PRIVACY.md).
- **Foreground services.** The app declares two foreground-service types, and
  Play asks for each to be justified with a short video:
  - `mediaPlayback`: audiobook and read-along narration that keeps playing with
    the screen off (ticked as "Media playback");
  - `dataSync`: book and audio downloads the reader started, which run to the
    end with the app closed (ticked as network processing, "Other"). From
    1.9.0 the same type covers two more things the reader starts: the search
    model's download, which runs the same way under its own notification, and
    the short wait while they sign in with ChatGPT in their browser. From
    1.12.1 the search model's download can also start when the reader connects
    an AI account (still a reader action, still under the same notification).
    The hidden series ebooks do not use a foreground service (plain WorkManager
    work, no notification), so they need no declaration. If Play asks for the
    declaration again, its description names all three; the book download's
    video still shows the type in use. Suggested wording for the first two:
    "Book and audio downloads the reader starts, and the on-device search
    model, downloaded when the reader taps Download or connects an AI account;
    each runs to the end with the app closed, under a notification."

  App content shows nothing to declare until a release is previewed; the
  release's preview then refuses to save without it. The videos are
  `adb shell screenrecord` clips from the emulator: narration started, then
  carrying on from the notification shade; and an audiobook's "Save for
  offline" with its download notification filling in the shade (an ebook
  finishes too fast to show one). They are linked from Drive, shared as anyone
  with the link, which reviewers must be able to open signed out.
- **Android Auto.** The app is a media app (`automotive_app_desc.xml`). Opt in
  under Advanced settings › Release types. Review checks Google's
  car-media-app quality rules: browsing within its limits, voice search, and
  errors shown on the car's screen. `scripts/android-auto-check.sh` walks the
  same ground on the Desktop Head Unit first.
- **Content rating and target audience.** A reading app that shows whatever the
  reader's own server holds: no user-generated content, no ads, not directed
  at children.

### Before a release: the tests

The whole rule is in `.agents/skills/release/rule.md`, "Android releases". Its
first two items are one command:

```bash
scripts/android-release-tests.sh                        # every module's suites
scripts/android-release-tests.sh --ask-device SERIAL    # and the real-model Ask suites on that phone
scripts/android-release-tests.sh --search-device SERIAL # and the search model's suite on that device
```

The search model's suite needs the model's file on the device, which
`scripts/android-push-ask-model.sh SERIAL` puts there (fetching it first, with
`android-fetch-ask-model.sh`, if this machine has no copy); an arm64 emulator
will do. `python3 scripts/tests/test_android_play.py` holds the upload script
to its rules against a stub, and talks to nothing at Google.

`.build/android-release-tests/summary.txt` is the record. The parity goldens
it checks are written on the Mac:

```bash
ISSA_WRITE_PARITY_GOLDENS=1 swift test --filter ParityGoldenTests
```

Write them again, and commit them, whenever the Swift chapter parser's output
changes.

On a foldable, `scripts/android-fold-walk.sh <label> --book <uuid>
[--narrated <uuid>]` folds and unfolds an open book, on an attached foldable
(`--serial`) or on a Pixel 9 Pro Fold emulator it starts itself, and checks
that every fold is handled with no relaunch, that three rounds from past the
first spread keep the same words, the book pose, the Aa sheet across a fold
and, with `--narrated`, the table pose; `.build/android-fold-walk/<label>/`
holds the record, `summary.txt` with a PASS or FAIL per check beside a
screenshot of each step.
