---
name: ask-ai
description: How Ask AI works and the promises it keeps. It reads only what the reader has read, answers only from the book, and sends a question only where the reader chose. Use for any change to Ask on any platform, such as a prompt, retrieval or ranking, a model or provider, follow-up or series questions, the search model, or the Ask screens and settings.
---

# Ask AI

Ask answers a reader's question about the book they are part-way through. It
makes one promise: it reads only what the reader has read, and answers only
from that. A spoiler is the worst thing it can do. A needless "The story
hasn't revealed that yet." is the cheap mistake, so every doubtful case is
settled that way.

Ask is on iPhone, iPad, Mac and Android. Apple TV and Apple Watch have none.

- The engine is `Packages/IssaAsk`, ported as `Android/ask`.
  `Android/ask-android` holds Gemini Nano and the search model.
- The screens and the coordinator are in `Apps/Shared/Sources/Ask`, and on
  Android in `app/ask` and `app/ui/ask` under
  `Android/app/src/main/kotlin/com/benjaminissa/issareader/`.

## What must stay true

1. **Nothing reads past the reader's place.** `ReadingBoundary` is taken when
   the question is asked and carried by value, so turning the page does not
   move it, and a follow-up keeps the first question's. Every read of the book
   goes through `AskIndexStore`, whose SQL (`readClause`) cannot return a
   later passage. Do not read a chapter directly, and do not filter in Swift
   or Kotlin instead: a filter can be forgotten at one call site and the
   `WHERE` clause cannot.
2. **The question never goes in the instructions.** The instructions are
   constant. A reader's words in them could rewrite the rules.
3. **Answers come from the book alone.** The instructions forbid outside
   knowledge and guessing ahead. The reply to anything the text does not
   answer is exactly "The story hasn't revealed that yet."
   (`AskAnswerParser.notYetSentinel`). An example in a prompt is invented: one
   from a real book teaches the model that recalling books is the task.
4. **Names are checked on the way in and on the way out.** A question that
   names someone the reader has not met is answered with that sentence, and no
   model is asked. An answer that names someone the reader has not met is
   refused whole, and streaming shows only words already checked
   (`AskIndexStore.unmetWords`). The check is crude and generous on purpose.
   Do not swap it for a name tagger: invented names are what a tagger misses
   and what readers are spoiled by.
5. **A question goes where the reader sent it.** Apple's servers fall back to
   the device, which sends nothing, when they cannot be reached or decline to
   answer. Nothing else falls back. A reader's own account that fails says
   why, and no other place is asked.
6. **Sending is the reader's choice.** A place that sends anything is off
   until the reader adds it and agrees to a screen that names who receives
   it. On Apple devices Ask starts on, because the device's own model sends
   nothing. On Android it starts off, because ML Kit reports diagnostics to
   Google from its first call.
7. **Keys and logs.** A key is kept on this device only, out of backups, and
   travels in a request header and nowhere else. No log line carries a
   question, an answer, book text, a name, a key or a provider's error
   message. A log says that a question went, and counts.

## Where a question can go

Each place is an `AskAnswerer` with its own `AskProfile`.

| Place | What answers | What it is shown |
| --- | --- | --- |
| `device` | Apple's model on the device, or Gemini Nano on Android | The passages found for the question. Nothing leaves. |
| `cloud` | Apple's servers. Apple devices only. | The passages found for the question |
| `anthropic`, `openAI` | The reader's own account | Everything read so far, up to the model's limit, with the book's name scrubbed |
| `openAICompatible` | A server the reader added | The passages found for the question, with the book's name scrubbed |

A question across a series can also read the earlier books the reader has
downloaded, to their end, with their introductions and previews always left
out. The screens round all of this up. The `privacy-wording` skill has their
rules.

## Privacy, for anything that sends

Rules 5 to 7 above are privacy rules. These go with them.

- **Nothing about a book is sent until the reader asks.** Indexing a book,
  the search model and turning a spoken question into text all run on the
  device.
- **Straight from the device, under the reader's own account.** A request
  goes from the reader's device to the place they chose. The app has no key
  of its own and no server in between.
- **Nothing else about the reader goes with it.** A request carries the
  question and the book text it needs. It carries nothing about their
  library or their server. Where a provider needs an identifier, the app
  makes a random one and the privacy pages name it.
- **Nothing is kept.** A conversation stays in memory only. It is gone when
  the Ask screen closes, or once an answer that arrived after closing has
  been seen.
- **Nothing is measured.** No analytics, no count of questions, no crash
  report. Rule 5 of `AGENTS.md` holds here as everywhere.
- **The reader sees it first, and can stop it.** A place shows what it will
  be sent before it is connected. Every answer says who answered it. Each
  account has its own switch, and removing a key or signing out ends it.
- **Plain http is allowed, with a warning.** A reader's own server may be on
  their own network. The app says the question and the book would cross it
  unencrypted.
- **The words follow the `privacy-wording` skill**, and both privacy pages
  change in the same pull request as the code.

## Measuring a change

The model is not deterministic, so the defence is proved without one and the
answers are measured with one.

- **Without a model.** `swift test --filter IssaAskTests` and
  `cd Android && ./gradlew :ask:test`. `ScriptedAnswerModel` stands in for the
  model, and the Android suites read the same fixtures. `BoundaryTests` and
  `SpoilerGateTests` are the spoiler tests. A change that needs one of them
  loosened is the wrong change.
- **With Apple's model.** `RegressionQuestionsTests` asks every fixture
  question. It is skipped on a machine without the model and required in a
  release run.
- **Before and after.** `AskScorecardTests` records the answers over several
  runs, on a Mac with Apple Intelligence:

      ISSA_ASK_SCORECARD=v1 swift test --filter AskScorecardTests

  It is how a change to a prompt, a profile, retrieval or ranking is compared
  with what shipped. One run proves nothing.
- **With a provider.** `ProviderStudy` asks the same questions with your own
  key, and costs money. `ISSA_PROVIDER_STUDY_DRYRUN=1` sends nothing and
  prints what a run would cost.
- **The books.** *Alice's Adventures in Wonderland*, Franklin's
  *Autobiography*, and an invented novella (`RethinkSyntheticBook`) that no
  model has read, so a spoiler about it can only come from the pipeline. The
  question sets are in `Packages/IssaAsk/Tests/Fixtures`. A study on any other
  book stays outside this repository. Its numbers may be quoted, never its
  title, its text or its questions.

`scripts/ask-eval.sh` measures Apple's servers and needs the maintainer's
signing. The maintainer runs it.

## Providers and models

- **The clients are written by hand**, over `URLSession` and OkHttp, with no
  vendor SDK: there was none for Swift, and the Java ones added 16.6 MB to the
  Android app. The session keeps no cookie and no cache, and refuses every
  redirect, because a redirect would carry the key with it.
- **No test calls a real provider.** `ProviderWireTests` answers from a script
  and records what was sent.
- **A new provider** gets its own `ProviderKind` and `AskProfile`, is off
  until the reader agrees, falls back to nothing, is ported to both
  platforms, and gets its band, its consent screen and its paragraphs in the
  privacy pages.
- **The search model** runs on the device and only chooses which passages a
  question needs. It does not change what can leave. Its files come from the
  store or from this project's releases, are checked against a size and a
  SHA-256 digest built into the app, and are recorded in `Models/`.
