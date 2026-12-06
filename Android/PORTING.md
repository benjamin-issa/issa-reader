# Porting the Swift packages to Kotlin

The Android app is a port, not a rewrite: each Swift package has a Kotlin
module that keeps its types, its rules and its tests, so a fix on one side can
be found and made on the other. This file is how the two line up.

## Modules

| Swift | Kotlin module | Package | Kind |
| --- | --- | --- | --- |
| `Packages/IssaCore` | `:core` | `com.benjaminissa.issareader.core.*` | JVM |
| `Packages/IssaEPUB` | `:epub` | `com.benjaminissa.issareader.epub` | JVM |
| `Packages/IssaRender` (text, geometry, maths) | `:render` | `com.benjaminissa.issareader.render` | JVM |
| `Packages/IssaRender` (layout and drawing) | `:render-android` | `com.benjaminissa.issareader.render.android` | Android |
| `Packages/IssaPlayback` (logic) | `:playback` | `com.benjaminissa.issareader.playback` | JVM |
| `Packages/IssaPlayback` (AVFoundation parts) | `:playback-android` | `com.benjaminissa.issareader.playback.android` | Android |
| `Packages/IssaAsk` (engine) | `:ask` | `com.benjaminissa.issareader.ask` | JVM |
| `Packages/IssaAsk` (`SystemAnswerModel`, `CoreMLEmbeddingModel`) | `:ask-android` | `com.benjaminissa.issareader.ask.android` | Android |
| `Packages/IssaUI` | `:ui` | `com.benjaminissa.issareader.ui` | Android |
| `Apps/Shared`, `Apps/IssaReader-iOS`, `Apps/IssaWidgets` | `:app` | `com.benjaminissa.issareader.app` | Android app |

IssaCore's folders become sub-packages: `core.model`, `core.networking`,
`core.auth`, `core.diagnostics`, `core.download`, `core.store`, `core.sync`.

## Names

A Swift file `Foo.swift` becomes `Foo.kt` holding the same type. Acronyms
follow Kotlin's casing: `HTMLEntities` → `HtmlEntities`, `FNV1a` → `Fnv1a`,
`APIClient` → `ApiClient`, `EPUBPackage` → `EpubPackage`, `SMILTimeline` →
`SmilTimeline`, `sentenceID` → `sentenceId`. Swift extensions that add a few
members to a type become members or top-level extension functions in the file
of the type they extend.

## CarPlay and Now Playing

CarPlay becomes Android Auto, and the system half of Now Playing a Media3
media session; one `MediaLibraryService` is both.

| Swift | Kotlin |
| --- | --- |
| `CarPlaySceneDelegate` (tabs, rows, Up Next, the rate button, the alert) | `app.media.IssaPlaybackService`, `app.media.AutoBrowseTree` |
| `CarPlayBridge`, `AppServices.connectCarPlay()` | `app.media.MediaHost`, `app.media.AppMedia` |
| `CarPlayChapters` | `app.media.AutoChapters` |
| `RemoteCommandCenter`'s `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter` | `playback.android.IssaSessionPlayer`, `SessionTransport`; the decisions stay in `playback.CommandRouter` |
| AirPods' decoded presses | `playback.android.HeadsetButtons` |
| The CarPlay scene connecting | `playback.android.CarPresence` |

Android Auto adds voice search (`app.media.VoiceSearch`), which CarPlay
never had, and names the controller behind each command, which iOS never
did (`playback.android.ControllerSurfaces`).

## The search model

Ask's optional search model, which finds earlier scenes by meaning, is the
same model on both platforms, EmbeddingGemma, in two builds.

| Swift | Kotlin |
| --- | --- |
| `EmbeddingModel`, `EmbeddingMode`, `EmbeddingMath`, `SemanticRetriever` | the same names, in `:ask` |
| `EmbeddingModelState` | `ask.android.EmbeddingModelState` |
| `CoreMLEmbeddingModel`: loading, unloading, `embed` | `ask.android.LiteRtEmbeddingModel` |
| `CoreMLEmbeddingModel.downloadModel`, `removeModel`, `isInstalledOnDisk` | the same class, over `EmbeddingModelDelivery` (Play's pack first) and `EmbeddingModelDownloader` (the download) |
| `CoreMLEmbeddingModel.ModelError` | `EmbeddingModelError`, with the same sentences |
| Core ML's `MLModel` | `EmbeddingRuntime`, the seam the JVM suites script; `LiteRtEmbeddingRuntime` is LiteRT-LM's `EmbeddingEngine` |
| `GemmaTokenizer`, the token table, the sequence-length buckets | nothing: the tokeniser is inside the model's file, and the engine takes text |

**Why not the Apple file.** The Apple apps download a Core ML conversion
(nine files, 307 MB), which only Core ML can run. Google publishes the same
model built for its own on-device runtime, LiteRT-LM
(`litert-community/embeddinggemma-2-text-270m-litert-lm`): one 165 MB file
with the tokeniser inside it, Apache-2.0. Android uses that file exactly as
Google published it, with no conversion of this project's own. Taking it means
no tokeniser to port and keep in step with the Swift one, and a runtime Google
maintains for Android (`com.google.ai.edge.litertlm:litertlm-android`).
Against the full-precision model its vectors measure a cosine of 0.98 to 0.99
on every text of the fixture
(`Packages/IssaAsk/Tests/Fixtures/embedding-*.json`), on the desktop build of
the runtime and on an arm64 emulator alike.

**Where the file comes from.** Its record is
`Models/embeddinggemma-2-litertlm/` (`MANIFEST.tsv`: the name, 164,626,432
bytes, the SHA-256), and `EmbeddingModelPinTest` holds the app's pin to it.
The file reaches a phone one of two ways, and is held to that size and
SHA-256 in the model's own folder before it is loaded whichever it was:

- **Google Play, first.** The release bundle carries the file as an on-demand
  asset pack (`:ask_search_model`, staged by
  `scripts/android-fetch-ask-model.sh --stage`, checked in the built bundle by
  `scripts/android-release.sh`). `app.ask.PlayModelPack` asks Play for it when
  the reader taps Download, behind `ask.android.ModelPackSource`, an interface
  with nothing of Play in it. What Play hands over is moved out of the pack
  into `AskModels/` (a rename; Android denies an app a hard link, and a copy
  would need the file's size twice over), checked there, installed, and the
  pack removed, so the model is stored once and never loaded from Play's path.
- **This project's GitHub Release, otherwise** (`embeddinggemma-2-litertlm-v1`,
  the same bytes): for an install Play did not make or does not recognise, a
  pack Play does not have, any error of Play's own, a delivery waiting for
  Wi-Fi or for a confirmation (the reader was already asked by the app), a
  status this build does not know, a delivery that says nothing new for two
  minutes, and bytes that fail the check. `PlayModelPack.classify` is the
  table, and `EmbeddingModelDeliveryTest` holds the rest against a scripted
  store. Three things do not end in the download: Play saying there is no
  room, which is reported as that; a network failure under Play, which the
  work retries as no connection and which becomes the download's only the
  second time, with the phone online; and the reader's Cancel, which stops
  Play too.

Swift downloads its own file from a GitHub Release alone.

**The two platforms' vectors need not match, and do not.** A book's vectors
are made on the device that searches them, kept in that device's index, and
never synced. Each is stored with the id of the model that made it
(`embeddinggemma-2-coreml-int8` there, `embeddinggemma-2-text-270m-litertlm`
here), and a question is only ever scored against vectors of the model that
embedded it. What the platforms share is the prompts (`title: none | text: `
and `task: search result | query: `), the 512-token window, and everything
above the model: the spans, the fusion, the fallback to the keyword search.

What differs from the Swift model, and why:

- **One file, and a download that is continued.** Swift downloads nine files
  into a fresh staging folder and starts again after a failure. Here the one
  file is written to a `.part` that a failed or cancelled attempt leaves
  behind, and the next attempt asks for the rest (`Range`, `If-Range`); a part
  is dropped after a week, when it is of another release, or when it fails
  its size or SHA-256. Free space is asked for what is still to come plus the
  same 128 MB.
- **A span the model fails on is set aside.** In Swift a span whose vector is
  not one, or a batch the model throws on, stays pending and is tried again on
  every pass. Here a span that fails twice, with the model shown to be working
  in between (another span of the batch, or a control text), is set aside so
  the rest of the book is embedded; a fault of the model itself stops the
  batch and blames no span (`AskIndexStore.embed`). The `embed_span` table
  keeps a `dim` column for the mark, which Swift's no longer has.
- **A question's own vector is checked.** One that is not finite, is all
  zeros, or is not the spans' dimension sends the question to the keyword
  search; Swift checks only that it is not empty.
- **Over-long text.** Swift's tokeniser cuts a text at 512 tokens. The engine
  here refuses one instead, saying how many tokens it was, and nothing else
  can count them; the text is shortened in proportion to that count and tried
  again, so a little less than 512 tokens is kept.
- **The CPU.** Swift runs on the Neural Engine. Here the engine's CPU backend
  is used on every phone: its GPU backend needs OpenCL declared in the
  manifest and behaves differently per vendor, and the CPU path is the one
  measured. So the build takes the runtime and the one native library it
  links, and leaves out what only the other backends need: the GPU
  accelerator, and LiteRT's own Kotlin API (`litert-api`), which would add
  permissions and vendor libraries to the manifest
  (`ask-android/build.gradle.kts`). Play's asset delivery, which that API
  also brings, is in the app on its own account now, for the pack above.
- **An unload is its own failure.** A call the model is unloaded or removed
  under fails with `EmbeddingFault.Unloaded`, never a
  `CancellationException`, so the question falls back to the keyword search;
  a cancelled caller never loads the model.
- **The model failing is not a text failing.** A model that is not installed,
  will not load, runs out of memory loading, or is found closed throws
  `EmbeddingFault.Unavailable`, with the `EmbeddingModelError` that has the
  reader's sentence as its cause. Both are `EmbeddingFault.Systemic`, which
  the index never sets a span aside for. `EmbeddingModelError.InferenceFailed`
  is thrown only when the engine ran and one text is what failed.
- **A file that stops loading is checked.** The engine aborts the process on a
  file cut short and answers from altered weights without complaint, so only
  a file at its exact size is ever loaded, and one that fails to load is
  hashed again: damaged, it is deleted and reported as such.
- **64-bit only, and no other floor.** The runtime ships native code for
  arm64 and x86-64. `LiteRtEmbeddingModel.isSupportedOnThisDevice()` is false
  in a 32-bit process, where the model is not offered. Swift's floor is Core
  ML's: 4 GB of memory and a 16-core Neural Engine, neither of which this
  runtime asks for. It runs on the CPU and has been measured at about 300 MB
  loaded, on an emulator with 2 GB. Whether Android wants a memory floor of
  its own is not decided; none is applied. As in Swift, a model that is on a
  device the runtime cannot use keeps its Settings row, marked "Not used on
  this phone", so it can be removed.
- **The engine's own cache.** The first load writes about 70 MB of compiled
  weights to the app's cache directory (`AskModels/<model id>/`), which makes
  later loads quick; the system may clear it, and removing the model deletes
  it.
- **Memory.** Loaded, the engine holds about 300 MB of native memory, measured
  on an arm64 emulator. Unloading returns all of it, which is what `unload`
  and `unloadIfIdle` are for.

### The search model in the app

| Swift | Kotlin |
| --- | --- |
| `EmbeddingPolicy`, `EmbeddingScheduler` | the same names, in `app.ask` (`EmbeddingScheduler.kt`) |
| `ProcessInfo.thermalState`, Low Power Mode, `UIDevice`'s battery | `EmbeddingEnvironment`: `AndroidEmbeddingEnvironment` over `PowerManager` and the sticky battery broadcast |
| the scheduler's `store` and `preparer` | `EmbeddingWork`, the seam the loop's suite scripts; `StoreEmbeddingWork` is `AskIndexStore` |
| `AskCoordinator`'s `coreMLEmbedder`, `embeddingModelState`, `downloadEmbeddingModel`, `removeEmbeddingModel` | `SearchModel` (`LiteRtSearchModel` over `LiteRtEmbeddingModel`), `searchModelState`, `downloadSearchModel`, `removeSearchModel` |
| the download's `Task` | `SearchModelDownloads`: `SearchModelDownloadWork` and its `SearchModelDownloadWorker`, on WorkManager |
| the row's strings, in the view | `SearchModelCopy`; `NetworkCost` has no Swift counterpart |
| the card on `AskAISettingsPage`, `offersEmbeddingModelRow` | `ui.ask.SearchModelCard` on `ui.ask.AskAISettingsPage`, `AskCoordinator.offersSearchModelRow`; "How it works" is `ui.ask.SearchModelPage` |
| `ReaderView`'s `ProgressView` beside the sparkle | `ui.ask.IndexingMark` |

The policy is Swift's number for number, and the loop keeps the three rules
its suite was written for: a loop tidies up only after itself, a stop reaches
the batch, and a model that cannot embed pauses the loop. Gemini Nano is asked
with the semantic preset for its own window
(`AskProfile.SemanticOptions.device(contextSize)`), a provider with
`PROVIDER`, and a provider's `searchBook` finds by meaning too, as in Swift;
there is no `cloud` preset, as there are no Apple's servers. What differs, and
why:

- **Heat has seven steps here.** `PowerManager.currentThermalStatus`: none and
  light are nominal, moderate is fair, severe is serious, and critical,
  emergency and shutdown are critical. Battery Saver stands for Low Power
  Mode. The charge is read before each burst from the sticky
  `ACTION_BATTERY_CHANGED`, not listened to; what starts a paused loop again
  is the charger's own broadcast, Battery Saver's, and the thermal listener.
  A phone plugged in and holding at a charge limit counts as on the mains.
- **The handle is the loop's own `Job`.** Swift gives each loop an id and
  compares it; here a loop clears the handle only while the handle is that
  loop (`driver === self`), which is the same promise
  (`schedulerStopRestartDoesNotClearNewDriver` is `EmbeddingSchedulerTest`'s
  "a stopped loop that exits late leaves its successor's handle alone"). The
  batch runs inside the loop's coroutine (`withContext`), so stopping the loop
  cancels it with no handler to forward the cancellation.
- **Catch-up is given one empty burst.** A burst that settles nothing ends
  look-ahead at once, as in Swift. In catch-up it ends the loop only the
  second time running (`EmbeddingPolicy.ZERO_PROGRESS_LIMIT`): an index
  replaced under one batch is not a reason to stop.
- **Priority is the thread's.** Swift gives a burst a task priority. Here a
  batch carries a `ThreadPriority` element, which lowers whichever thread the
  work is resumed on for as long as it has it — the model's own inference
  thread included — and puts it back after: default for a reader in the Ask
  sheet, less favourable for the rest, and Android's background priority for
  the unread chapters on battery. How much that slows the runtime's own
  worker threads is not measured.
- **No compile marker.** Swift remembers per OS build that Core ML has
  compiled the model, and warms it once ahead of the first question. LiteRT-LM
  keeps its compiled weights in the cache directory and makes them again when
  the system has cleared it; there is nothing to remember, so the model is
  loaded ahead only as the Ask sheet opens.
- **The idle minute asks before it unloads.** The scheduler does not count a
  question to a reader's provider, which embeds its own text. After a minute
  without work it calls `unloadIfIdle`, and waits the same again if the model
  was used meanwhile. Memory pressure with a question in flight does the
  same for "this instant"; with none, and when the app goes to the background
  with none, the model is unloaded at once.
- **The coordinator knows which book is open.** Swift's `ReaderView` calls
  `indexEmbeddingsInBackground` on each change to what the gate reads. The
  switch, Gemini Nano's availability and the keys are all the coordinator's
  own here, so the reader says only which book and chapter it is showing
  (`readerShowing`, `readerClosed`) and the coordinator asks the gate again
  whenever one of its halves changes (`syncIndexing`); the loop asks it too,
  on every pass.
- **The index is built without Gemini Nano's engine.** A book is indexed for a
  reader who only has a key, and nothing may call ML Kit while it need not:
  the scheduler prepares through the coordinator's index-only engine.
- **The download is WorkManager's.** Swift's is a task of the coordinator's
  that ends with the process. Here it is one unique request, kept and never
  replaced, running as foreground data-sync work under "Downloading search
  model…" in the books' own notification channel. It wants any connection
  when the reader was asked about mobile data and agreed, and an unmetered
  one when it was begun on Wi-Fi, so it waits for Wi-Fi again and does not
  move to mobile data unasked; a worker stopped for that reason stops Play's
  delivery with it. A connection that drops is tried again by itself up to
  four times, from what was kept, with a wait that doubles from thirty
  seconds; a worker Android stops runs again when it may; and work an earlier
  process left is found at launch. The row says "downloading" for as long as
  the work is queued or running.
- **The reader is asked before mobile data is spent.** Swift starts the
  download on whatever network there is. Here nothing is started with no
  network, or while Data Saver holds this app's background data back on a
  metered one, and the row says which; on a metered network without Data
  Saver the reader is asked first (`NetworkCost`).
- **Cancel frees what arrived.** The work's own failures keep the partial
  file; the reader's Cancel waits for the attempt to unwind and then removes
  it, with Play's pack if there is one, and a download started meanwhile
  waits for that.
- **The mark is drawn over the bar.** Twelve points wide, in the margin of the
  sparkle's own square, given no width in the row: in E-Ink mode seven
  48-point squares leave a 360-point bar four points to spare. E-Ink mode
  draws it still, as an open ring.
- **No 32-bit library.** LiteRT ships `libLiteRt.so` for 32-bit ARM and the
  runtime that links it does not; `:app` leaves that one file out of the
  package.

## Types

| Swift | Kotlin |
| --- | --- |
| `struct` (value type) | `data class` with `val`s; mutation through `copy` |
| `enum` without payloads | `enum class` |
| `enum` with associated values | `sealed interface` / `sealed class` |
| `Optional` | nullable type |
| `Codable` | `@Serializable`, read and written with `IssaJson` (`core/IssaJson.kt`) |
| hand-written `init(from:)` | a custom `KSerializer` doing the same tolerant decode |
| `Int` | `Int`, or `Long` where it can pass 2³¹ (byte counts, epoch milliseconds) |
| `TimeInterval` | `Double` seconds |
| `Date` | `java.time.Instant` |
| `NSRange` / UTF-16 offsets | `Int` offsets into a Kotlin `String` (also UTF-16) |
| `Character` (grapheme cluster) | walk with `java.text.BreakIterator.getCharacterInstance()` where clusters matter |
| `removingPercentEncoding` | `String.removingPercentEncoding()` (`core.model`) |
| `throws` | exceptions; the error enums become sealed exception hierarchies |
| `async` | `suspend` |
| `AsyncStream` | `Flow` |
| `actor` | a class whose state is guarded by a `Mutex`, or confined to one dispatcher |
| `@MainActor` state | state documented as main-thread-only; pure JVM modules take a `CoroutineDispatcher` |

Server shapes keep every newly decoded field optional (CLAUDE.md), and the JSON
written to the server omits absent values exactly as Swift's encoder does,
because Storyteller compares stored locators by deep equality.

## Comments

The Swift sources explain *why* at length, and many comments record a server
quirk or a bug that shipped. Keep that reasoning in the Kotlin, adapted to the
Kotlin names; drop only what is about an Apple API the port does not use.

## Tests

Every Swift suite in a package is ported into the matching module as a JUnit 4
class named after it (`UnitIntervalTests` → `UnitIntervalTest`), keeping every
test. A test's description becomes a backtick name or a short comment; a test
with `arguments:` loops over them. The suites read the Swift packages' fixtures
in place through `Fixtures` (`:testing`), so a captured response added for one
client is checked by both. Suites whose input lives outside the repository
(`/tmp/pw*.epub`, Gemini Nano) go through `ReleaseRun.require`, which skips on
an ordinary run and fails under `ISSA_RELEASE_RUN=1`.

A Swift test that cannot apply on Android is listed below with the reason,
rather than silently dropped.

### The app's suites

`Apps/IssaSharedTests` is ported into `:app`'s unit tests, under Robolectric
at SDK 36 with native graphics (chapters are laid out by `StaticLayout`). The
Swift suites are `@MainActor`; here one thread of the suites' own,
`issa-test-main`, plays the main thread (`TestMain`): `mainTest { }` runs the
body on it and every model is built on a `testScope()` that posts to it, so
the test and the code under test interleave only where something suspends, as
they do in Swift. `ScriptedServer` and `LifecycleServer` are `mockwebserver3`
dispatchers (`Servers.kt`); `SilentAudio`'s engine is `ScriptedBackend`, which
opens any file that exists as thirty minutes of silence and never ticks on its
own. Each test gets an emptied storage root (`FreshStorage`), and the local
library's store runs on the host's SQLite through the bundled driver's JVM
natives (`hostSqlite` in `app/build.gradle.kts`). "iPhone" in the copy deck is
"phone"; CarPlay is Android Auto; Spotlight is the launcher's dynamic shortcuts.

### E-Ink mode is Android's alone

Not a port: the Swift apps have no E-Ink mode and nothing here is shared with
them. Its settings are keys of their own (`issa.einkMode`,
`issa.einkNarrationMark`), never `ReaderStyle`, and `ReaderTheme.EINK` stands in
for the page colour in memory and is never stored, so turning the mode off
restores what the reader chose and a Swift client never sees the value. It is
off unless turned on, with no detection: the Palma 2 Pro is a colour panel.

It is built from a few parts, rather than a check at every place that animates:

- **Motion is one switch.** `MainActivity` parents the composition on a
  recomposer with a zero `MotionDurationScale` (`NoMotion`), which every
  animation in Compose, Material and the app reads, so none is wrapped. The
  scale is fixed when a composition is created, so the switch restarts the
  activity. A `withFrameNanos` loop ignores the scale; the page turn's is the
  only one, and it does not run at `PageTurnStyle.INSTANT`.
- **`IssaTheme(eink = true)`** gives `IssaColors.EInk`, no ripple, a press that
  inverts (`EInkIndication`), a 13 sp floor on the type and 12 dp corners. Its
  tree has the same shape in both modes, or the restart cannot find its saved
  state.
- **`Palette.isEInk` and `ReaderTheme.isEInk`** are what a component asks. Under
  them a fill becomes an outline, a spinner becomes `WaitingIndicator`, and
  anything translucent goes solid, because a panel dithers it to grey.
- **`PageDrawing.Treatment`** is how the page marks a sentence.

`scripts/android-layout-sweep.sh` draws every screen a second time, as
`<screen>-eink.png`. Whether it looks right on a panel, and how the panel copes
with a sentence redrawing, is only known on a real one.

### Not ported

| Suite or test | Reason |
| --- | --- |
| IssaCore `IssaLogTests.describesTransportError`, the `code` expectation | A JVM exception has no `NSError` domain and numeric code. `IssaLog.describe` records the exception's class as `domain`; the test checks that, and that the message survives. |
| IssaCore `StorageRootTests.rootIsUnchangedOffTV` | Application Support and tvOS's Caches root do not exist on Android. Ported as: the root is the directory the app passes to `StorageRoot.configure`, it is not purgeable, and `Books/` sits under it. |
| IssaCore `DownloadFilenameTests.unreadableDirectoryThrows`, under a privileged user | Permissions do not bind root, which this suite runs as in the container. Where `chmod 000` still leaves the directory readable, the test checks the same refusal for a path that exists and cannot be listed (a file where the directory should be); otherwise it checks the unreadable directory itself. |
| IssaCore download suites: the real background `URLSession` | The transfers run through a `TransferBackend` the app provides. The suites drive a fake backend whose callbacks land a turn later, as a session's delegate queue does, so what is ported is every rule the manager keeps (fence, pause, cancel, validation, adoption); the session's own behaviour (an invalid session raising `NSGenericException`, a contested identifier) is not reproducible and belongs to the app's backend. |
| `RenderTests.swift` › `SegmentLineTests` › "every segment of one line of a real chapter comes back in one group": the `split >= 5` count | It counts the justified lines TextKit reports as two segments (a near-zero-width flush-right remainder), a TextKit artefact. Android's layout splits a line only where its direction changes, so the count is zero there by construction; the grouping of a genuinely split line is held by the bidirectional case instead. The rest of the test is ported. |
| `RenderTests.swift` › `SegmentLineTests` › "a line split by a run of the other direction is still one group": `lines.count == 3`, `first.count == 2` | Exact line and segment counts are TextKit's line breaking. Ported as the invariants they stood for: the fixture wraps, the line holding the direction change is more than one segment, all on one line. |
| `RenderTests.swift` › `PageBoundaryTests.spannedParagraphLayout()` at 320 × 400 | At 400 Android sets every sentence of the fixture on exactly two lines and every page holds twelve, so no sentence straddles a page and the fixture tests nothing; `:render-android` lays it out 370 tall, where every other break falls mid-sentence. |
| `ArchiveImageSourceTests.swift` › R-59 on AppKit (a plate's size in points at its DPI) | The Mac's `NSImage` behaviour. Android follows the iPhone and iPad (`UIImage`): a plate is laid out at its pixel size whatever resolution it is tagged with, and the ported test asserts that. |
| `WhitespaceStabilityTests.swift` (IssaAsk) | Both cases are about the passage chunker and the ranker, not the parser's string, so they belong to the Ask port. The parser half of `IndexOffsetTests.swift` is `:render`'s `IndexOffsetTest`. |
| `CarPlayRootTemplateTests` (IssaReader-iOS) `nowPlayingIsExcluded`, `unknownTypesAreRefused` | CarPlay's templates have no Android counterpart. Ported as `AutoBrowseTreeTest` against what Android Auto asks of its root — browsable folders only: a playable item stands for `CPNowPlayingTemplate`, a row neither browsable nor playable for `CPAlertTemplate`. |
| IssaPlayback `HandlerBoxTests` (both tests) | `HandlerBox` exists because `MPRemoteCommandCenter` is process-wide and `removeTarget(nil)` stripped every instance's handlers. Android has no shared command centre: each `MediaSession` owns its callback, and `CommandRouter` keeps no targets to remove. |
| IssaPlayback `GainTapPerTapStateTests` `unprepareDoesNotClearTheOtherTap` | Stages two `MTAudioProcessingTap`s whose prepare/unprepare callbacks interleave across a chapter change. Android has one `GainKneeAudioProcessor` per sink, configured anew for each format; `GainKneeAudioProcessorTest.theLevelSurvivesAReconfiguration` checks the level survives that. |
| IssaPlayback `GainTapPerTapStateTests` `scratchIsPerTap`, `scratchIsPerTrackOfOneMix` | Working room per tap and per track of one `AVAudioMix`. The Android stage is one processor on one audio thread, holding its own scratch; there is no second tap or track to share it with. |
| IssaPlayback `GainTapPerTapStateTests` `retainBalance` | Checks the `Unmanaged` retain/release balance of the tap's client info. Kotlin has no manual retain counts. |
| IssaAsk `SearchBookToolTests` (all 14) | `SearchBookTool`, the `FoundationModels.Tool` wrapper, is not ported: ML Kit's Prompt API has no tool calling, so `AskEngine.usesSearchTool` is false and Gemini Nano is offered no tool. `BookSearchTool`, which a reader's own provider calls over HTTP, is ported and covered by `ProviderWireTest` and `ProviderCountingTest`; the engine's handling of excerpts a tool showed is covered by `AskEngineTest` with a stand-in tool. |
| IssaAsk `FailureTableTests`: `currentTable`, `legacyTable`, `toolCallUnwraps` | They assert FoundationModels' two error families and `ToolCallError`. `:ask-android`'s `FailureTableTest` asserts the ML Kit `GenAiException` table in their place, and unwrapping a cause chain stands in for the tool-call unwrap. |
| IssaAsk `GemmaTokenizerTests` (both tests) and `GemmaTokenizerParityTests.huggingFaceParity` | There is no tokeniser to port: Google's LiteRT-LM file carries its own, and `EmbeddingEngine` is handed text. What a tokeniser's truncation did is `EmbeddingTruncationTest`'s, against the engine's refusal of an over-long text. |
| IssaAsk `CoreMLEmbeddingModelTests`: `halfFloatRoundTrip`, `coreMLHardwareEligibilityGate` | Core ML's half-precision buffers, and Core ML's hardware floor (4 GB of memory since 1.11.0, a 16-core Neural Engine). The engine here takes a string and returns `float`s, and its only floor is a 64-bit process ("The search model", above); `LiteRtEmbeddingModelDeviceTest` asserts that on a device, and `AskEmbeddingCoordinatorTest` and `SearchModelRowTest` hold what an unsupported device is and is not offered. The rest of the suite is ported: `unalignedFloat32Decode` is `:ask`'s (`SemanticRetrieverTest`, on `EmbeddingMath`); `missingDirectoryRefusesEmbed` and `vectorValidation` are `EmbeddingResidencyTest` and `EmbeddingRequestTest` (and `EmbeddingMath.isValidVector` in `SemanticRetrieverTest`); `downloadVerificationAndFailureModes` is `EmbeddingModelDownloaderTest`, against `mockwebserver3` in place of a `URLProtocol`, with `EmbeddingModelDeliveryTest` for Play's pack and `EmbeddingModelPinTest` for the pin; `CoreMLLiveTests.liveANEInference` is the device suite `LiteRtEmbeddingModelDeviceTest`, which reads a file pushed by `scripts/android-push-ask-model.sh` rather than downloading 165 MB in a test. |
| IssaAsk `SemanticRetrieverTests.profileCodableCompatibility`: the JSON half | It decodes an `AskProfile` saved before the `semantic` field existed. The Kotlin profile is never serialised, so there is nothing saved to read. The other half, that laying spans over a profile changes nothing else about it, is `SemanticRetrieverTest`'s. The suite's other twelve tests are ported there by name of what they hold, `recapQuestionsRespectSemanticBudget`, `bookSearchToolUsesSemanticWhenReady` and `deviceSemanticPresetAdaptsToContextWindow` among them. |
| IssaSharedTests `AskEmbeddingCoordinatorTests` | All five are ported, across `AskEmbeddingCoordinatorTest` (the card's rule, where the download comes from, plain failures), `EmbeddingPolicyTest` (the pacing matrix) and `EmbeddingSchedulerTest` (a stopped loop and its successor). Where the download comes from is said on the model's own page, naming Google Play and GitHub where Swift's names GitHub, and the rule's hardware case is Android's: a 32-bit process. |
| IssaAsk `RethinkExperiments`: variants T, TR, H, P1, S, SR and Z; the probe's capability lines; per-session token usage; the prewarm "same session" mode | They need tool calling, guided generation (`@Generable`), reasoning levels, `LanguageModelSession.usage` or a session to prewarm, none of which the Prompt API offers as used here. The other variants, the probe and the cold/shipped prewarm comparison are ported as an opt-in device suite. |
| App `ReaderInsetsTests` (all eight) | Every case is the Mac's toolbar reserve (`ReaderInsets.mac`): a window whose toolbar has not attached yet, full screen, a negative measurement. The Android reader has no window toolbar; it draws its own bar over the page, as the iPhone does. `ReaderInsetsTest` checks the rule that takes the place of the iPhone's sampled safe area instead: the edges are read ignoring whether the bars are showing, so hiding them with the chrome cannot move the page. |
| App `FontImportTests`, `BookFontImportTests`: the picked file as a security-scoped URL | A document grant is read through the content resolver; `FontImport.adopt(fileName, bytes)` is the import after that read, and the suites drive it. A face the app does not ship is made in the test by renaming a bundled file's family in place, since the repository carries no other font. |
| IssaShared `BrowserOutcomeTests` (all four) | They decide `ASWebAuthenticationSession`'s outcomes — a callback racing a cancel, `canceledLogin`, a foreign `NSError`. Android's browser sign-in is Chrome's Auth Tab, whose result codes `AuthTabBrowser` maps; `AuthTabBrowserTest` (`app.platform`) checks that mapping, and `BrowserSignInBeginTest.noAuthTabOffersTheDeviceCode` the fallback when there is no Auth Tab. |
| IssaShared `BookRoutingTests`: R-20 `searchGoesToItsOwnWindow`, R-58 `publishedYearReadsUTC`, R-61 `stagingIsKept`, `titleCrossing` | Helpers on views — `LibraryView` hosted in two windows, `BookDetailView.publishedYear`, the tag page's `StagingCache`, `BookListPage.hasScrolledPast` — which belong to the screens' port, not the model layer. The model half of the suite (`LibraryModeSwitch`, `showLibrary(fromReading)`, the resume refusal) is ported. |
| IssaShared `ScreenAwakeTests`: the three scene-table tests | They walk `UIScene` activation states across windows. Android has one activity and reads the process lifecycle (`ProcessLifecycleOwner`) into `AppModel.setForeground`; the rules the table fed — a visible reader, a playing narration, foreground only — are `AppModelScreenAwakeTest`. |
| IssaShared `RootWindowTests.localTapOpensOneWindow` (R-29) | An Ask answer's tap routed through `LocalBookRequests` to one of several windows: the Ask port's, and Android has one window. |
| IssaShared `LocalBooksWiringTests`: `tapOpensTheLocalReader`, `tapWaitsForTheLibrary`, `tapOnScreenBringsItForward` | `AskNotificationDelegate`'s routing of an answer notification's tap: the Ask port's. `servicesWireTheLibrary` is ported against `LocalBooksWiring.connect` with no question index (`ask = null`). |
| IssaShared `LocalBooksRootTests.undoManagerTakesItBack`, `LocalBooksHardeningTests.undoIsWithdrawn` (R-27) | Edit › Undo through the window's `UndoManager`. Android has no shared undo stack; the toast's Undo is the only undo, and `staleUndo`, `removeAndUndo` and `commitPendingRemoval` hold its rules. |
| IssaShared `LocalBooksHardeningTests`: `allowsClone` | Android copies every picked file through a stream, chunk by chunk; there is no clone to turn off, so `chunkedCopyReachesTheEnd` and `copyReportsArePercents` run against the one path there is. |
| IssaShared `LocalImportTests.readalongIsAligned`: `isExcludedFromBackup` | Android has no per-file flag. The test reads `data_extraction_rules.xml` instead and checks `Local/` is not among what it includes — naming what is included excludes everything else. |
| IssaShared `DownloadRemovalTests.reconcileRemovesExtractedFontsOnly` | Android extracts no `Fonts/<uuid>/`: `ReaderFonts.registerPublisherFace` registers a book's own face from its archive, in memory, so a reconcile has no font folder to sweep. Elsewhere in the suite the extracted-face canary is a recording `BookIndexes` (the per-book derived files a removal releases). |
| IssaShared `LocalAccountIsolationTests`: the question index's files and `Fonts/<uuid>/` | The index files are the Ask port's: the sign-out's kept set, which is what the index store is told to keep, stands in. There is no extracted-fonts folder (above). |
| IssaShared `ReadingBoundaryTests.indexStringMatchesTheLaidOutChapter` | It compares the reader's laid-out chapter with `AskIndexStore`'s string; the index store is the Ask port's. The reader's half, `readingBoundary()`, is ported. |
| IssaShared `CarPlaySurfaceTests` (both) | `CarPlayBridge` is a process singleton that announced the surface as an event, so a late listener could miss it. On Android the car's media service calls `AppGraph.setCarConnected`, which writes `AppModel.setControlSurface` — state, read rather than heard — and the bridge itself is the Android Auto port's. `ListeningHandoffReaderTest.theCarKeepsPlaybackWhileConnected` covers what the surface decides. |
| IssaShared `SpotlightIndexerTests.renewsBeforeExpiry` | Spotlight items expire a month after indexing; launcher shortcuts do not expire, so there is nothing to renew. The rest of the suite is `ShortcutPublisherTest` (an older schema's shortcuts replaced, a changed library at once, a departure overtaking a pass), with `localBooksAreNeverPublished` and `aShortcutOpensTheBook` added. |
| IssaShared `ListeningHandoffReaderTests.anUnresolvedStartWhoseTrackWillNotOpenSpeaksUp`: the decoder's refusal | AVFoundation refused the non-audio chunks itself. The scripted engine opens any file that exists, so this test gives it the decoder's rule — a file whose bytes are the test's sentence will not open — and the start must still report `WOULD_NOT_PLAY`. |
| IssaShared suites using an Opus file as "narration this device can't play" | Android decodes Opus. `TestMedia` (`LocalFixtures.kt`) stands for a device without that decoder, which is what those tests are about; what a real device decodes is `AndroidMediaSupport`'s, tested in `:playback-android`. |
| IssaSharedTests `AskCoordinatorTests.expiredJobSurvivesItsOwnCancellation`, and `AskCoordinator`'s background assertion (`backgroundTimeExpired`, `BackgroundAssertion`) | iOS holds the process awake to finish an answer and is told when that time runs out. Android has no such assertion, and AICore refuses a generation for an app not on screen (`BACKGROUND_USE_BLOCKED`), so the coordinator holds the question and asks it again when the app returns. `AskCoordinatorTest` checks that instead: held in the background, re-asked on return with its original boundary, re-asked at once if the refusal lands after the return, and never twice in a row. |
| IssaSharedTests `AskCoordinatorTests.notificationPromptIsAskedOnce`, `twoDismissalsAskOnce`: the trigger | The iPhone asks for notification permission when a sheet is closed on a working question; on Android it is asked the first time a question is asked (the reader's decision; Android 13's runtime permission needs the sheet on screen to ask). Ported as "asked once and remembered" and "two questions ask once". |
| IssaSharedTests `AskNotificationTapTests.readerOnScreenIsBroughtForward`, and the forward half of `otherBookIsNotForwarded` | `bringReaderForward` brings the Mac's reader window to the front. Android has one window: a tap for the book on screen is taken by its reader through `reopenRequest`. The halves about the request left behind are ported. |
| `AskPanel.swift` (the Mac's resizable Ask popover) | Mac only. The Android sheet is a bottom sheet whose content scrolls, and which grows to full height when an answer needs the room. |
| `AskStatusBadge`'s bounce when an answer arrives | SF Symbols' `.bounce` effect. The Android badge and sparkle pulse while working and carry the accent dot when ready, as the iPhone's do; the one-off bounce is not drawn. |
| 1.5.2's Ask-on-by-default (`d184805`: `askEnabled` reads an absent key as on) | Ask stays **off by default on Android**. ML Kit reports diagnostics to Google from its first call, and `PRIVACY-ANDROID.md` promises it is not started until Ask is on; 1.5.2 turned Ask on by default on Apple devices, where nothing leaves the device. Only the copy is ported: the sheet of a model still downloading, or needing a system update, ends with "To hide the button, turn off Ask about your book in Settings." (`AskCopy.HIDE_BUTTON`). |
| 1.8.0's own AI keys (`ProviderKind`, `ProviderHTTP`, `AnthropicWire`, `OpenAIWire`, `ProviderAnswerModel`, `BookIdentityScrubber`, `AIKeys`, `ProviderKeySetup`) | Ported to `:ask` and `app.ask`/`app.ui.settings`, hand-written over OkHttp as Swift's are over `URLSession` — the official Java SDKs added 16.6 MB to the release APK (OpenAI's alone 15.2 MB). Four differences. **The search is a provider's alone**: `BookSearchTool` is ported for a reader's own provider (4 calls, 8 passages, 3,000 tokens; the wires' tool loops with thinking replay, `tool_choice` none once spent, OpenAI's items and `function_call_output`); Gemini Nano is still never offered it. **The study's setup**: a provider is asked with everything read so far (`AskProfile.provider(model, kind)`, the 1.8.0 provider study's choice) in its maker's own prompt style — Claude's tagged documents, GPT's sandwich with the reminder — with the cacheable prefix marked (`cache_control`, `prompt_cache_breakpoint`) and the rules in OpenAI's `developer` message; the budget is the model's whole window, packed from the estimate scaled to the provider's tokeniser (`tokenScale`) and, above 200,000 tokens, re-packed to the provider's own count (`exactTokenCount`), with `AskPromptBuilder.cutNote` when anything was left out. `AskProfile.provider` takes a provider, not nil (the shipped-prompt comparison is the study's, not the app's). **No Apple's servers**: the picker lists this phone and the registered providers. **The switch stays the gate**: a key makes the Settings switch usable on a phone without AICore, and every path that turned Ask back off (no AICore, ML Kit's "unsupported", a needed update, a failed download or model, two checks that never returned) only sets Gemini Nano aside while a key is registered; the breaker's set-aside is kept in the install's store, as the switch's off is without a key. Keys are sealed by `KeystoreTokenStorage` under their own alias (`issa.askkeys`) in `noBackupFilesDir/AskKeys`; `AskProviderTest`, `ProviderWireTest` and `BookIdentityScrubberTest` hold it; Swift's `appleReminder` is not ported (no Apple model here). |
| IssaSharedTests `AskPlacesTests`: the Apple's-servers cases — `appleServersOn` and `appleServersAgreed` in the migration and persistence tests, the `serversOn`/`cloudOffered` columns of the offered table, `"cloud"` as a default, and the Apple half of `turningOffTheDefault` | There are no Apple's servers on Android, and builds up to 1.9.0 (13) never wrote `issa.ask.appleServersByDefault`. The rest is `AskPlacesTest`, every case: the migration of `issa.ask.defaultProvider` (and a default already written left alone), the offered table less its cloud column, the default rule (with `"cloud"` a name nothing knows), default-first order, stored values, switching off and on, signing out, connecting, and `hasProviderOn`. |
| Ask AI settings v2 (the Ask AI page, its cards and accounts, the Default picker, the Ask sheet's menu, band and set-up prompt) | Ported to `ui.ask` (`AskAISettingsPage`, `AskPlaceCard`, `AskDisclosureBand`, `SearchModelCard`, `SearchModelPage`, `AskAINavigation`) and `ui.settings` (`AddAIAccountSheet`, `ChatGPTConnect`, `ProviderKeyEntry`, `ProviderModelChoice`, `ProviderManagePage`), every word from `AskAICopy`. Seven differences. **No Apple's servers**: no card, no consent sheet, no `cloud` place. **The switch stays the gate**, as before: Ask is off until the reader turns it on, and a phone that cannot run Gemini Nano still turns it back off without an account; so that phone's page shows the phone's card and the accounts under the switch even while it is off — connecting an account is what makes the switch usable — with "Add an AI account to ask on this phone." under it. **The search model's card keeps today's rule** (`offersSearchModelRow`): an installed model shows with Ask off, so it can be removed. **Gemini Nano's own sentence** says what Issa Reader sends and whose policy governs the model (`AskCopy.promise`), where it described Google's diagnostics. **The Ask sheet's compose state shows the band** in place of the origin pill; the pill stays for a question working or answered. **"Ask AI Settings…" opens the page over the reader**, full height, in its own stack (`AskAISettingsOverlay`), and closing it returns to the sheet. **Manage reads the key once** to show its first and last characters (`AskCoordinator.maskedKey`). E-Ink mode draws the bands outlined and untinted, like its other cards. `AskAISettingsPageTest`, `ProviderKeySetupTest`, `SearchModelRowTest`, `AskCopyRulesTest` and `AskContrastTest` hold it; `AskAIScreenshotTest` and the sweep's `askAI`, `askSheet` and `askSheetProvider` draw it. |
| 1.9.0's Sign in with ChatGPT (`OpenAIOAuth`, `OpenAITokenProvider`, `OpenAIBrowserAuth`, and the sign-in halves of `AIKeys`, `AskCoordinator` and `ProviderKeySetup`) | Ported to `:ask` (`OpenAiOAuth.kt`: the protocol, the wire and the single-flight token provider) and to `app.platform`, `app.ask` and `app.ui.settings`. The steps and the wording are the iPhone's ("Continue with ChatGPT"), the endpoints, client id, scopes and parameters are Swift's exactly, and a plan at its shared usage limit is told so in Swift's sentence. Nine differences. **The browser is a Custom Tab, and the listener is a `ServerSocket`** (`platform.OpenAiBrowserAuth`): bound to `127.0.0.1` by number on a port the system chose, reading at most 16 KiB of one request per connection, each connection on a thread of its own so a browser's idle preconnection cannot hold up the answer. There is no `ASWebAuthenticationSession` to close itself, so the listener's `302` to `issareader://openai-auth/done` — for a refusal as well as a success — is what brings the app back, `AppModel.open` treats that link as nothing to do, and the app also brings itself forward once the answer is in. **A request without the sign-in's `state` is refused and the wait goes on** (`OpenAiLoopback.reply`): any app on the phone can reach a loopback port, so only the browser the page was opened in can end the sign-in; an `error` without the state is ignored too, and no reply quotes a request. OpenAI's `error_description` is never shown. **A foreground service holds the process** (`OpenAiSignInService`, data sync, "Waiting for ChatGPT sign-in…"): with the tab in front the app has nothing on screen and Android would freeze it, listener and all; a service the system refuses is a listener that could not start. **The sign-in under way is the coordinator's** (`AskCoordinator.pendingSignIn`), not the screen's: the activity can be rebuilt while the browser is in front, and the screen it comes back to finds the sign-in where it had got to. Leaving the screen abandons it; "Cancel" is offered while it waits, since nothing tells the app a tab was closed. **The account's address is not in the preferences**, which travel in a backup, as it is no longer in Swift's: Settings reads it from the sealed session (`AIKeys.accountEmail`). The session is one string in `noBackupFilesDir/AskKeys` under `openai.oauth`, beside the keys and under their Keystore alias; a key and a sign-in for OpenAI are never both kept. **A session is revoked only when no sign-in is kept** (`AIKeys`' `revoker` and `discardSession`): on sign-out, when a key is saved over a sign-in, and for a session the reader never kept while none is saved. An old sign-in replaced by a new one, and a new one backed out of while another is saved, are dropped and left to expire, because it is not known whether OpenAI revokes by token or by everything granted to the client. The coordinator keeps the one `OpenAiTokenProvider` for a sign-in, retires it on sign-out or replacement, and lets go of tokens renewed since; a renewal landing after that writes nothing back. **A client id OpenAI refuses on its own page is given up after two unanswered sign-ins in a row** (`AIKeys.signInWentUnanswered`): that page redirects nowhere, so all the app sees is a closed tab or the wait running out. **A sealed session that stops reading back is asked for again** (`AIKeys.needsSignInAgain`), as a key is: nothing is deleted, and a question says the sign-in is not on this phone any more. **A signed-in reader is never told about a key.** Swift reports a session OpenAI will not renew, or a plan out of usage, in a key's sentences ("refused your key"). Here they are failures of their own (`AskFailure.SignInExpired`, `PlanLimitReached`, `PlanRateLimited`, `PlanModelUnavailable`), a refresh the token endpoint could not answer (a server error, a rate limit) is "couldn't reach" rather than an expired sign-in, and a 401 names the token that was refused so a second question does not refresh a second time. Swift's `OpenAIOAuthTests` are all in `OpenAiOAuthTest` and `OpenAiTokenProviderTest`, `tokenProviderCoalescesConcurrentRefreshes` as "many questions at once with an expiring token refresh it once". `OpenAiOAuthTest` and `OpenAiTokenProviderTest` hold the protocol; `OpenAiLoopbackTest`, `OpenAiBrowserAuthTest` and `OpenAiSignInServiceTest` the listener, a whole sign-in against a local server, and the service; `AIKeysSignInTest`, `AskChatGptSignInTest` and `ProviderKeySetupTest` the storage, the coordinator and the screens. |
| 1.10.0's follow-up questions, PR #20 (`AskThread`, `AskFollowUp`, and the follow-up halves of `AskEngine`, `AskPromptBuilder`, `BookSearchTool`, `QueryTerms`, the two wires, `ProviderHTTP`, `ScriptedAnswerModel`, `AskJob` and `AskCoordinator`) | Ported to `:ask` and `app.ask`, every rule and sentence of Swift's: the wires replay the conversation and route the cache (`prompt_cache_key` on a key's request, the `session_id` header always, Anthropic's top-level `cache_control`), a follow-up numbers on from the last excerpt, never shrinks and latches the thread full, the kinship answer seeds the conversation, the 20-follow-up limit, H2 kept as accepted (a follow-up that matched nothing and names nobody unmet goes to the model), and the spoiler check's new openers, lead-ins, contractions, glued verbs and lower-Cap hyphens. Eight differences. **One question of a conversation at a time**: Swift's engine is an actor; here an engine with a thread holds a `Mutex` for the whole of each question, its clean-up included, so a cancelled follow-up has dropped what it proposed before the next one starts (`FollowUpTest`'s "a cancelled follow-up's clean-up never discards the next follow-up's history"). **The thread holds parsed JSON** (`List<JsonElement>`), never re-encoded from anything else, so a replay is the bytes first sent; for a provider that reported no tokens, the estimate counts the UTF-8 bytes of the items serialised, as Swift counts its `Data`. **The `session_id` header** is added with `request.newBuilder()`, as `ProviderHttp.request` takes no headers. **Gemini Nano stays single-turn**, as This iPhone does: `forQuestion` gives a thread only to a model that runs its own tool loop, and there are no Apple's servers. **`followUp` does not go through `start`**, which would cancel the job and build a new engine; Gemini Nano's hold for the foreground is untouched, and a follow-up, always a provider's, has no hold. **Sign-out clears every book's cache key** (`purgeAll`), which Swift's did not until 1.10.0 (76) (R8), as removing a key does; removing a book forgets its own. **The index's name table keeps its pre-1.10.0 word lists**: `HeuristicNameTagger` builds every book's name table from `QueryTerms`' opener and imperative lists, so it keeps frozen copies (`INDEX_SENTENCE_OPENERS`, `INDEX_QUESTION_IMPERATIVES`) and no book needs indexing again or a parser-version bump; the question gate and answer vetting use the widened lists, as Swift. **The settings labels**: "One question at a time" on the phone's card, "Follow-up questions" on the accounts card, both with `Symbols.bubbleLeft`, and the same phrase under each place in `DefaultPlaceDialog`. The Ask sheet's follow-up field waits for the conversation-style sheet (phase B). Swift's `FollowUpTests` are all in `FollowUpTest`, `singleTurnEngineStaysStatelessAcrossRepeatedAsks` on Gemini Nano's profile at a 32K window (there is no `.cloud` profile); with them, the search path the owner asked for (the widened search stops at a mid-chapter boundary, six follow-ups never put later text in a prompt, a search inside a follow-up numbered on, cited and replayed) through `ScriptedAnswerModel.Turn.searching`. `AskFollowUpCoordinatorTests` are `AskFollowUpCoordinatorTest`, each test opting its provider into `runsItsOwnToolLoop` (in `AskHarness` it would offer every suite's provider the search), with the cancel and discard split and the cache keys through key removal, a book's removal and sign-out. `NameCheckKnownIssuesTest` records L2, what the name check still misses (a lower-case name the book's name table does not hold; U+2011, U+2010 and U+2212 hyphens; "said:Aldric" in an answer; ",Aldric" and "d'Aldric" glued to a lower-case word), each inside `expectKnownIssue`, Swift's `withKnownIssue`. Two of Swift's cases are not gaps here and are ordinary tests: a question splits "said:Aldric" at the colon, and "and the mock turtle?" at the end of Chapter II is stopped, because the heuristic tagger's whole-book name table holds "Mock Turtle" where the iPhone's did not. |
| 1.10.0's Skip intros and previews, PR #21 (`FrontMatterClassifier`, the paratext halves of `AskIndexStore`, `askSkipParatext`, the Book extras switch) | Ported to `:ask` and `app`, the classifier as it is: its vocabulary, thresholds and misfires alike, since what it decides is the owner's call on both platforms at once. The classification is `meta['frontMatterSpines']` (`v4`), written after a build and, for an index built before it, on the next `prepare`, with nothing rebuilt or embedded again; the skip list is inlined into `readClause` as integers, so `readArguments` keeps its three values. Three differences. **The setting reaches the index through the coordinator**: it applies the stored choice when it is built and each change at once (`setSkipParatext`), where Swift's `AppServices` and the page's `onChange` do. **Android's own `embed_span` paths** leave the hidden spines out too: the pending-span read behind `embedNextBatch` and its set-aside retry, and the progress counts. **The tests' books are invented.** `FrontMatterClassifierTest` keeps every Swift test and every rule it holds, but none of the Swift fixtures' titles, quotations, paraphrases or invented sentences about real people: each case is rebuilt over made-up books that meet the same rule the same way, with only the classifier's own vocabulary (Glossary, Ars Arcanum, Read On, Copyright, …) taken from the real thing; `TestEpub` writes the EPUBs with `java.util.zip`. Swift's `askSkipParatextPersists` is in `AskCoordinatorTest`, with the coordinator's wiring; the switch is `AskAISettingsPageTest`'s. |
| 1.10.0's Ask sheet as a conversation (`AskSheet`, `AskSourcesRow`'s `opensFirst`, the sheet's strings in `AskAICopy`) | Ported to `ui.ask.AskSheet`, every string from `AskAICopy`: the header with the title, Beta and Done only; the conversation scrolling above, anchored to the bottom, opening on the latest turn, following a question down and going to the top of the latest turn when its answer arrives; each question a right-aligned bubble (310 wide, "You asked: …" to a screen reader), each answer plain prose; earlier turns with their sources closed, and only the latest with the full sources row, the footnote, the end note (`ask.conversationFull`, `ask.followUpLimit`), Ask another, Copy and the pill; the field pinned at the foot under a hairline, its placeholder saying what Send does (a new question at the selector's place, a follow-up, or a new question at the conversation's place or the default once it takes no more), dimmed to 55% while an answer is worked out; a failed follow-up offering Try again as a follow-up, "Ask on this phone instead" as a new question there, and Ask another; the selector, band, chips, "Still opening" and the set-up prompt as the new question's content. Five differences. **Send is 48 to hit**, Android's minimum, where the iPhone's is 44; the arrow is the forward arrow turned up, as the symbol set has no up arrow. **No Apple's servers**, so no fallback sentence. **The sheet's detents are Android's**: half the screen, growing to full height once the conversation holds an answer taller than 300, as before; the conversation is measured, not the answer alone. **The keyboard** is left to the bottom sheet's own window insets, which keep the field above it; it is not checked on a device, as this port ran on no emulator. **Tags for what the iPhone names by label**: `ask.turn.latest`, `ask.turn.earlier`, `ask.sources.earlier` (so `ask.answer` and `ask.sources` stay the latest exchange's), `ask.tryAgain`, `ask.askAnother`, `ask.cancel`, `ask.failureMessage`, `ask.newChatFromFull` and `ask.conversation`. `AskSheetConversationTest` holds the field, Send and its modes, the turns and their tags, and the failed follow-up; `AskScreenshotTest` draws a conversation, a follow-up working and one failed; the sweep draws `askSheetAnswered` and `askSheetConversation`. |
| 1.11.0's Series Ask, PR #23: the engine (`AskScope`, `SeriesRetriever`, and the series halves of `AskIndexStore`, `AskRetriever`, `SemanticRetriever`, `AskEngine`, `AskPromptBuilder`, `AskAnswerParser`, `BookSearchTool`, `AskFollowUp`, `BookIdentityScrubber`, `FrontMatterClassifier`, `NameFinder`, `QueryTerms` and `EmbeddingModel`; IssaCore's `SeriesGroup.earlierBooks` and `SeriesMembership`'s position) | Ported to `:ask` and `:core`, every rule, number and sentence of Swift's: a scope of the open book and its earlier whole-number volumes, each earlier one read to its end with its front and back matter always left out (`ParatextPolicy.FORCED`) and not read at all while it has no classification (`AskIndexStore.readable`); one spoiler probe for the series; the pooled ranking with its two-fifths floor for the open book, keyword slots for a volume not yet embedded, and the pinned first and newest mentions; the previous book's ending (`FrontMatterClassifier.storyEnd`, `lastStoryRecapPassages`); "Book 2, Section 3" in the excerpts, the search's results and the Sources footer; the series' paragraph, context line and search note in the prompt; an earlier volume that will not index or classify dropped and named in the footer; and, with them, the fixes that came in the same change: Skip intros and previews on by default in the store, an unparseable chapter failing the build, a question never waiting for the search model to load (`isReadyForImmediateQuery`), the all-capitals spelling of a name never preferred, commas and semicolons splitting a question's words, "catch" and "refresh" and the plural structure words, and a long question cut at a whole word. Nine differences. **The name table's repair is not ported** (`NameFinder.prepare` and `Availability`, `meta['namesState']`, `ensureNames`, the tagger's language): Apple's tagger needs an asset the system downloads per language, and an index built without it has no names to repair. `HeuristicNameTagger` reads capitals, needs nothing and is the same in every language, so there is no such index; `AskIndexStoreTests.corruptZeroNameIndexSelfHealsInPlacePreservingEmbeddings` has nothing to hold. The build's log gains its `passages` and `names` counts. **The index's name table keeps its pre-1.11.0 word list too** (`INDEX_CAPITALISED_NON_NAMES`), for the reason it kept the 1.10.0 ones: the plurals are the question gate's. **And a question is read with the gate's list as it stands** (`NameTagger.namesInQuestion`): the tagger takes a capital after a verb for a person, so "Recap Books 1 and 2" was probed for `books` and refused in any book that never prints the word, where Apple's tagger never called it a name; after "in" and "across" it took it for a place, which is why Swift's own sentence could not show it. **A question's own vector is checked in a series as it is for one book**: one that is not finite, is all zeros, or is not the spans' dimension sends the series question to the keyword search. **The search model's side of `isReadyForImmediateQuery`** is `LiteRtEmbeddingModel.isResident`, as Core ML's is its own residency; Core ML's floor moving from 6 GB to 4 GB has no counterpart, as before. **The reads over a scope hold the store's lock once** (`unmetWords`, `volumesMentioning`, `topNames`, `nameWords`, `speechHintNames`), where Swift's actor runs each without suspending. **A new index is renamed over the old one in one step**, as before; what SQLite kept beside the old one is removed first, where Swift removes the old index too. **A quoted position was already read** when it was a number ("1", " 1.5 "): what lost a book's whole row was one that is not ("prologue", "", "NaN"), and `SeriesMembership.PositionSerializer` makes each of those no position, as Swift's `init(from:)` does. `earlierBooks` takes and gives a `File` where Swift has a URL. **The tests' books are Swift's**, which are invented, but for two things the name finder decides: `SeriesAskTest.previousBookEndingRouteIgnoresStopWordNames` indexes its book with a tagger that calls "The Broker" a name, as Apple's does and `HeuristicNameTagger` never will, and the two books of `AskVoiceAlternativeTest`'s name tests open two sentences on "Later" and "Then", because a capital that only ever opens a sentence is grammar to the tagger here. Swift's Apple's-servers profile is Gemini Nano's in `brokenEarlierVolumeDoesNotFailQuestion` and `singleBookPromptStaysIdentical` (and a provider's beside it); an index is made unclassifiable by a trigger where permissions do not bind. `SeriesAskTest` (21), `SeriesAskResolutionTest` (5, and two of Android's own), `AskIndexStoreTest`'s cold embedder, `QueryTermsTest`'s three and `NameFinderTest`'s rule hold it, with Android's own for the build that fails, the files beside an index, the span cache's bounds, the series' scrubber and the tagger's two readings; and `NameCheckKnownIssuesTest`'s ",Aldric" in a question, which the comma closes, is an ordinary test now (in an answer it is still a known issue, as in Swift). The app's half is the next row but one. |
| 1.11.0's Ask by voice, PR #24: the engine (`AskVoiceAlternative`, `AskIndexStore.speechHintNames`) | Ported to `:ask`: the names a recogniser is biased towards and the alternatives matched against them, bounded as every other read of the name table is, and the one-word "Did you mean" chip. `matchUtf16Range` is an `IntRange` over the transcript's own indices, and a chip whose range would split a surrogate pair is not applied, as Swift's `Range(_:in:)` refuses it. `AskVoiceAlternativeTest` holds it, every Swift test and one of Android's own for a chip applied to its own place. The recogniser, the microphone and the sheet are the last row below. |
| 1.11.0's Series Ask, PR #23: the app (`AskSeriesShelf`, `AskSeriesDownloadCard`, and the series halves of `AskSheet`, `AskJob`, `AskSourcesRow`, `AskCoordinator`, `EmbeddingScheduler`, `PlaybackSettings`, `AskAICopy` and `ReaderModel`) | Ported to `app.ask` and `ui.ask`, every rule and sentence of Swift's: the earlier whole-number books resolved from the server's catalogue and the reader's own files (`AskSeriesResolution.resolve`); the ebook fetched for Ask wherever the server has one and the read-along only where it has not; "Ask Books 1–N" only for an unbroken run from 1 and "Ask series" otherwise; the caption; the card's offer, downloads in flight and failure, its refusal line, and its dismissal per book (`issa.ask.seriesDownloadDismissed`, taken with an account's other per-book settings); the series' own send button only with one of the reader's accounts chosen, and the scope it sends never Gemini Nano's; the footer and the excerpts' headings from what the engine actually searched (`AskJob.seriesScope`, `scopeFooter`); "Open in the book" only for the open book's excerpts; the earlier volumes' indexes warmed newest first while the sheet is open (`prepareEarlierVolumes`) and embedded newest first at look-ahead's pace with their extras always left out (`EmbeddingPolicy.Tier.EARLIER_VOLUMES`); a provider's question counted as work on this phone while it builds or searches its index; the search model loaded again when the app comes forward with a sheet open; the vectors kept in memory trimmed when a conversation is discarded, a sheet closes, a job ends or the app leaves; Skip intros and previews on unless turned off, with its new note; and a read-along that cannot be fetched opening the ebook already on the phone, for any failure but the reader's own cancel. Ten differences. **No Apple's servers**: the series is a reader's provider's alone, and the half of `coordinatorRespectsOnDeviceExclusionAndCloudFallback` about a fallback from them has nothing to hold. **The card and the buttons are pure data to the sheet** (`AskSeriesView`, `AskSeriesCardView`, `AskSeriesDownloadPhase`, beside the resolution that words them), and whether the card has a place at all is `AskSeriesResolution.offeredDownloads`, a function a test holds, where Swift computes it in the view. **The card lays out by width**: side by side from 480 dp, the action under the words on a phone, where Swift measures whether the row fits; at the largest text sizes without its icon, as in Swift. Its pills are the app's own (`AskPill`: the pale accent for Download, outlined for Try again and Cancel), and E-Ink mode outlines it. **The caption is in the secondary ink**, not the tertiary: it says what is sent, and Android holds every such sentence to 4.5:1 (`AskContrastTest`). **Send as two buttons is 48 high**, Android's minimum, the series one filled in the accent's text colour with the surface for its words, the pairing the contrast suite already holds; in E-Ink mode a button that cannot be pressed yet is an outline. **One place sends** (`AskSheetActions.submit`): Send, the keyboard's action — which takes the series with it when the two buttons are showing, as the iPhone's Return does — and a dictation sent as it ends. **A download the reader starts runs on the app's scope**, so closing the sheet does not stop it, as Swift's unstructured task is not stopped. **The warm-up builds through the index-only engine**, never Gemini Nano's, as every build nothing has asked for does. **The scheduler's test seam is the one it had**: Swift adds `conditionsOverride`; `EmbeddingEnvironment` already stands there, and `FakeEmbeddingWork` gains the paratext each count and batch was asked with. **The reader's cancel is told apart by its sentence** (`AppModel.DOWNLOAD_CANCELLED`), as Swift compares the error it throws. `AskSeriesShelfTest` holds it: Swift's eight, the end-to-end one through `DownloadManager`'s `makeBackend` seam with transfers the test answers as a server would (the ebooks alone fetched for Ask, then Book 1 read as that ebook with nothing fetched, and its read-along fetched from the reader's own row, as Swift's has it since build 79), and Android's own for the offline fallback and its cancel (for an ebook that reaches the phone while the read-along is being fetched, now that one already there is opened without asking the server), the card's place, the headings, where an excerpt opens, and an account's dismissals. With it: `EmbeddingSchedulerTest` (newest first and each to its end, the middle volume's download deleted in its batch, the volumes taken away, one that will not index, the model loaded again on return), `EmbeddingPolicyTest` (paced as look-ahead under every condition), `AskEmbeddingCoordinatorTest` (Swift's `schedulerEmbedsEarlierVolumesNewestFirst` against the real index, the warm-up reaching the scheduler, a provider's question at work on this phone), `AskCoordinatorTest` and `AskAISettingsPageTest` (the default on), `AskCopyRulesTest` and `AskContrastTest`; `AskSheetSeriesVoiceTest` presses the buttons, the card and an earlier book's excerpt; `AskScreenshotTest` and the sweep's `askSheetSeries`, `askSheetSeriesOffer`, `askSheetSeriesDownloading` and `askSheetSeriesFailed` draw them. |
| 1.11.0's Ask by voice, PR #24: the app (`AskVoiceSession`, `AskVoiceTranscriber`, IssaPlayback's `MicrophoneSession` and `AudioPlayer`'s stop and start reasons, and the voice halves of `AskCoordinator`, `AskSheet`, `ReaderView`, `ReaderModel+Ask` and `ReaderCommand`) | Ported to `:playback` (`MicrophoneSession`, `AudioPlayer.StopReason` and `StartReason`, `lastStopReason`), `:playback-android` (`MicrophoneFocus`), `app.ask` (`AskVoiceSession`, `AskVoiceTranscriber.kt`, `OnDeviceSpeech.kt`) and `ui.ask`. The session is Swift's, state for state: its phases and targets, the 2.2 s, 6 s, 60 s and 4 s timers, the field's text before and during a dictation, a dictation over an untouched transcript replacing it, `stop(sending)` as the one way a turn sends, a turn owned by one book's sheet, the request the reader's sparkle leaves for the sheet, and the alternatives kept only while the transcript is untouched. Narration is paused as the voice's own stop (`StopReason.VOICE_INPUT`), the Ask boundary stays on the narrated sentence while it is, and the book starts again when the sheet closes (`StartReason.ASK_ENDED`) and not when the reader leaves for a cited page. The sheet has the microphone in the field (`ask.voice.mic`), what is heard in the field's place, one "Did you mean …?" chip (`ask.voice.alt.<name>`), and the banner with Open Settings for a refused microphone; a turn ends on a question, a follow-up, a discard, the sheet closing, the app leaving and low memory. Twelve differences. **Only the recogniser that works on the device** (`OnDeviceSpeech`: `SpeechRecognizer.createOnDeviceSpeechRecognizer`, asked to stay offline with `EXTRA_PREFER_OFFLINE`). The system's default recogniser, which may send audio to a server, is never created and never fallen back to. **Where a phone has none there is no voice**: no microphone in the field, no long press on the sparkle, and nothing said (`AskVoiceSession.isAvailable`); Android 11 has no such recogniser to ask for. **Each newer call is made only where the phone has it** (`AndroidOnDeviceSpeech`): Android 12 for the recogniser; Android 13 for which languages are on the phone, fetching one, the book's names (`EXTRA_BIASING_STRINGS`) and punctuation; Android 14 for hearing how a fetch went — on 13 the system is asked again every two seconds for a minute. **The app never holds the audio**: the system's recogniser opens the microphone and hands back words, so no buffer reaches this process, and none is kept, written or sent. `RECORD_AUDIO` is declared because the system will not listen for an app without it, with the microphone marked as hardware the app does not need. **One utterance to a turn**: what has been heard so far is the field's unsettled tail, and the end brings the recogniser's readings of the whole, best first. There are no timed segments, so `ExactRangeTranscript` and its test have no counterpart, and the segments a chip is made from are built by lining each runner-up up with the best reading word by word, one alternative to each place they differ (`AskVoiceHypotheses`, in `:ask`). **The names are waited for, up to 400 ms**, because the recogniser has to be given them as it starts; Swift starts the microphone and buffers. A read that is slower still finishes, for the chips. **The recogniser ends a turn itself** when the reader stops; it is given the session's 2.2 s as its own pause, and the session's timers still hold it. One told to stop that answers with an error has only stopped. **The microphone's turn is audio focus** (`MicrophoneFocus`): transient and exclusive, as the platform names for speech recognition, where Swift switches `AVAudioSession` to `.record`. The narration's own request hears it as an interruption, which resumes nothing, the book having been paused first. What the focus changes to while it is held is ignored: the recogniser may take focus of its own. **The permission is asked by the sheet** (`MicrophonePermission`), the first time the microphone is tapped, as the notification permission is; a reader Android no longer asks is told at once, with Open Settings going to the app's page in the system's settings. **The long press is `combinedClickable`'s**, at the system's own duration where Swift's is 0.35 s; TalkBack is offered it by name ("Ask by voice") and words its hint from that, so Swift's hint string is not carried. **The stops the player can tell apart are the eight it has** (`REQUESTED`, `INTERRUPTION`, `ROUTE_LOSS`, `ITEM_FAILED`, `SESSION_ENDED`, `UNLOADED`, `WATCHDOG`, `VOICE_INPUT`), and its starts three: the coordinators above it run a next file and a hand-off through the same call as the reader's Play. **The speech model that cannot be downloaded is Android's** in its sentence, where Swift's names Apple's, and the device is "phone" or "tablet". `ReaderCommand.ASK_BY_VOICE` is the name only, as the others are: the Mac's ⌥⇧⌘A and `AskPanel` have no Android counterpart. `MicrophoneSessionTest` (Swift's four, and the stops) and `MicrophoneFocusTest` hold the route; `AskVoiceSessionTest` Swift's five of the session — the boundary among them — with Android's own for the timers, a hung recogniser, the sparkle's request, the refusal as the reader meets it and everything the coordinator ends a turn for; `AndroidSpeechVoiceCaptureTest` the recogniser's words, languages and endings against one the test speaks for; `AndroidOnDeviceSpeechTest` which platform calls are made at which version and what the recogniser is asked for; `AskVoiceHypothesesTest` (`:ask`) the lining up; `AskSheetSeriesVoiceTest` and `ReaderAskByVoiceTest` the sheet and the sparkle; `AskScreenshotTest` and the sweep's `askSheetVoiceListening`, `askSheetVoiceListeningAlone`, `askSheetVoiceChips` and `askSheetVoiceBanner` draw it. What only a phone can show is said in each of those files: that the phone's recogniser hears, what it does with the names and the pause, and how its level reads. |
| 1.11.0's read-along from inside the reader, build 79 (`BookContentService.preferredReadingFormat`'s device-first rule and `servesAlignedReadaloud`, `ReadAlongOffer`, `ReadAlongTipPolicy`, `FrustratedTapDetector`, `ReadAlongTipPlacement`, and the read-along halves of `ReaderModel`, `ReaderView`, `ReaderReadAlong`, `ReaderOverflow` and `ChapterNoticeBanner`) | Ported to `:core` (`core.download`), `:render` and `app`, every rule, number and word of Swift's: Read opens the read-along that is on the device, then the ebook that is, and only then goes by the server's word (through `AppModel.isDownloaded`, so an edition in its undo window is gone); the offer's seven cases and their order, the row's title and second line, the tip's button, the ring's fraction, the spoken progress and the failure's words; the tip's five conditions and its one quiet hour with no limit on dismissals; three taps in two seconds within 44 of the first, edge taps not looked at; the model's `openedFormat`, `offersReadAlong`, `readAlongOffer`, `downloadReadAlong`, `cancelReadAlongDownload`, `switchToReadAlong` (the place saved, then handed straight to the open, and the voice started from the page by `playFromVisiblePage`) and `performReadAlong` with the row's own intent; the notices ("Read-along ready" with Listen for a download seen arriving, the failure with its reason, the Wi-Fi rule's sentence and said again when asked again), eight seconds for a notice with a button; the row directly under Contents and the menu a lone Contents button becomes. Twelve differences. **No television**: `opensDownloadedEbookFirst` is not ported, and an ebook on the device is always opened first. **No rail**: `ReadAlongTipPlacement.resolve` takes no rail and `arrowX` is never null, as `ReaderLayout` (iPhone Duo) is not ported; `ReadAlongTipPlacementTests`' four rail cases (`besideATrailingRail`, `besideALeadingRail`, `aRailNarrowsTheCard`, `aRailWithNoButtonYet`) have nothing to apply to, and `ReadAlongTipPlacementTest` adds a 360-dp phone with the Android bar's 38-dp square and a window too narrow for an arrow. **The detector is a class** holding its burst, where Swift's struct mutates in place; lengths are dp. **The edition opened is told from the file** (`ReaderModel.openedEdition`), where Swift's `resolveFile` returns it. **Cancel on the opening download** already stopped the edition the open set out to read (`openingFormat`); `ReadAlongInReaderTest` now holds it. **The watch runs while the reader is on screen**, not for the model's life: a coroutine on the app's scope would keep a model the app has let go of. The manager's states are a `StateFlow`, which a composition cannot hear, so the watch mirrors the read-along's into snapshot state for `readAlongOffer` to be heard by, while the offer reads the manager itself. Every open looks afresh and announces nothing; coming back on screen does the same; and `downloadReadAlong` and `cancelReadAlongDownload` look at once where Swift waits a turn for Observation. **The tip's state is the model's** (`showsReadAlongTip`, `middleTapAsksForReadAlong`, `presentReadAlongTip`, `dismissReadAlongTip`, `downloadFromReadAlongTip`), where Swift keeps it in the view: the page and the bar are separate composables with only the model between them. Its quiet hour is kept in the app's preferences under the iPhone's key, `issa.readAlongTip.dismissedAt`, as a string, since `KeyValueStore` holds no doubles. **The tip is a window of its own** (a focusable `Popup` anchored to the menu button), so a tap outside it, Back, and a screen reader's focus are the platform's; Android has no blur behind a card, so it is drawn solid, with the design's colours on the light pages, the page's own on the dark ones, and outlines for the tints and the shadow in E-Ink mode. Close is 44 to hit, 48 in E-Ink mode. **The ring in E-Ink mode** is a hairline track under a heavier arc with square ends: a panel has no faint ink and no second colour. **The menu redraws while it is open**, so the row's words follow the download; it still hands the model what it said when it was chosen. The row's second line is the palette's secondary ink. **A notice has no `persists`** here (narration that stopped is a banner of its own, `NarrationStoppedBanner`), so only `action` is added, and what the banner decides about a notice is `ChapterNotices`; Listen is 48 tall to hit, and both it and the row start their work on the reader's scope (`performReadAlongSoon`), not the composition's, which a closing menu would cancel. **The Mac's and the television's halves are not ported**: the toolbar item and its popover, the Playback menu's command (`ReaderCommand.readAlong`, `KeyReaderReadAlong`, `ReadAlongOfferReporter`; `ReadAlongInReaderTests.theKeyReadersOffer`), and the television's buttonless notice. `BookFormatTest` (7), `ReadAlongOfferTest`, `ReadAlongTipPolicyTest`, `FrustratedTapDetectorTest`, `ReadAlongTipPlacementTest`, `ReaderOverflowTest` and `DownloadRemovalTest` (2) are Swift's suites test for test, the first two with one more each, pinning the notice's words and the preference's key. `ReadAlongInReaderTest` is `ReadAlongInReaderTests`, with the manager's backend (`HeldTransfers`) where Swift has a server on the loopback and the system's background session, which is also what lets a download be caught half-way; it adds the transfer's progress reaching the offer, a download outliving its reader, a reader coming back to one that finished, the opening download's Cancel, and the tip's taps, quiet hour and Download, which Swift left to the view. `ReaderReadAlongViewTest` drives the screen: the row and its second line, the ring's colour read off the pixels, three taps to the tip, its close, a tap beside it, and Listen. The iPhone sweep's `ReadAlongOfferFixture` and its four pictures are `ReaderScreenshotTest`'s `readAlong*` (the reader is not in the Android sweep), drawn from a staged offer (`stagedReadAlongOffer`). |
| 1.11.0 (79)'s car shelf (`CarPlayCatalogue.downloadedAudioUUIDs`, `BookContentService.downloadedEditions` and `Format.carriesAudio`, `DownloadsInventory.booksWithAudio`, `AppModel.downloadedAudioUUIDs`) | Ported to `:core` and `app`, the rule as it is: Android Auto's Downloaded tab, and each row's downloaded mark, go by the books whose read-along or audiobook is on the phone (`CarCatalogue.downloadedAudioUuids`), from the one directory read that also gives the library's by-book set, with the undo window applied per edition and both sets emptied by "sign out and delete". The library's own Downloaded shelf and its counts stay by book. One difference. **No setter guards the car's set**: `AppModel.downloadedAudioUuids` is Compose state, which compares the set assigned with the one it holds and tells the car's lists (`AppMediaHost.observeLibrary`) only of one that differs, where Swift's `setDownloadedAudio` makes the comparison itself. `CarCatalogueTest`, `DownloadsInventoryTest` and `BookFormatTest` hold the rule; `DownloadRemovalTest` holds the set, with one of Android's own for "sign out and delete"; `AutoBrowseTreeTest` holds the tab and the rows' marks as the car is given them. |
| 1.11.0 (79)'s Terra default (`ProviderKind.preferredModel(among:)`, `newestTerra`, `terraVersion`, and `ProviderCatalog`'s two orders) | Ported to `:ask`, the rule as it is: a new OpenAI connection starts on the newest Terra the account lists (the version in the id read as numbers, the family's own id before a variant, then the later release, then the first listed), on GPT-6.2 Sol when it lists none, and on the first model when it lists neither; Anthropic's rule is unchanged. A key's list is newest first with that model moved to the front, a ChatGPT plan's is the server's order with it moved to the front, and both pages preselect by the same function. No migration: an account keeps the model stored with it. One difference. **A version's numbers are `Long`s**, as Swift's `Int` is 64 bits wide: the same ids are Terras on both platforms. `ProviderPreferredModelTest` is Swift's suite, with one of Android's own for what an id's shape says; `ProviderWireTest` and `OpenAiOAuthTest` hold the two orders; `ProviderKeySetupTest` holds what each page ticks, and that Manage › Model still ticks the account's own. |
| 1.11.0 (79)'s model pages (`ProviderModelGroups`, `ProviderModelList`, `AskPinnedBar`, `AskPinnedBarDetails`, `ChangeProviderModel`) | Ported to `:ask` (`ProviderModelGroups`, `ProviderKind.modelGroups`) and `ui.settings` (`ProviderModelChoice.kt`: `modelChoices`, `AskPinnedBar`, `MakeDefaultSwitch`, `KeyConsent`), every word from `AskAICopy`: the models tested with Issa Reader are the list, the rest are under "Other models", which opens when the model chosen is inside it and names that model when folded over it; and "Make it my default", a key's consent sentence and the button stand in a bar fixed under the list, at most half the page tall, with what is above the button scrolling inside it from its end. Manage › Model has the same bar with "Use This Model" alone (it was "Use this model", a row of the list). Six differences. **The bar is the page's bottom bar** (`SettingsPage(bottomBar =)`, Material's `Scaffold`), and the list ends at the bar's top edge instead of running beneath it, so a row scrolled into view is never behind the bar. **The bar answers for the bottom of the screen**: the navigation bar's and the keyboard's insets, and inside the tabs the mini player's band, which the paper runs under as the list's own padding did. **No problem is shown in the bar**: a key or a sign-in that cannot be saved takes the reader back a step on Android, and says so there, as before. **A model is chosen by its radio**, as before, so the folded rows keep theirs and stand in by 16; "Other models" has Material's expand and collapse actions, and nothing is animated. **Half the page is half of what the bar is offered**, which is the page's height less the insets under it, read as the bar is measured (`huggingUpToHalf`) where Swift measures the list. **The tags are Android's where it had them**: `aiKey.makeDefault` (Swift's `ask.model.makeDefault`), `screen.aiKey` and `screen.aiKey.model` for the lists (`screen.ask.model`), with `aiKey.agree`, `aiKey.useModel` and `aiKey.model.<id>` as in Swift; `aiKey.model.others`, `ask.pinnedBar` and `ask.model.consent` are new on both. `ProviderModelGroupsTest` is Swift's suite; `ProviderKeySetupTest` holds the fold, the bar, the button in view under thirty models and the half-page limit at twice the text size; `AskAIScreenshotTest` draws the pages at a phone's height (`askai-11`, `askai-14` and its variants, `askai-18`, `askai-22b`, `askai-22c`), from lists of its own in the iPhone fixture's order: Android has no UI-test fixture of providers, so `AskProviderTests`' two tests of that fixture have no twin. The layout sweep does not draw a model page on Android, as it did not before. |
