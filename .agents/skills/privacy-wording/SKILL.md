---
name: privacy-wording
description: How Issa Reader tells a reader what leaves their device. Use when writing or changing any sentence a reader sees about data, AI, accounts, sign-in, downloads or the network (settings, consent screens, the Ask screens, alerts, PRIVACY.md, PRIVACY-ANDROID.md, the store listing, release notes), and whenever a code change alters what is sent, to whom, or what is kept on the device.
---

# Saying what leaves the device

Readers of Issa Reader are not engineers. At a glance they should know whether
something leaves their device and who receives it. They should never learn
later that more was sent than the app said.

Two kinds of writing say it, and they follow different rules:

- **The screens**: settings, consent screens, the Ask sheet, alerts, the store
  listing and release notes. Few words, plain, rounded up.
- **The privacy pages**: `PRIVACY.md` for the Apple apps and
  `PRIVACY-ANDROID.md` for Android. Complete and exact.

What the code sends, the pages say exactly, and the screens say at least that
much.

## On a screen

1. **Each place has its own line.** A question or book text can go to this
   device, to Apple's servers, to an AI account the reader connected, or to an
   AI server the reader added. Each has a band that says who receives it and
   what. A new place gets its own band.
2. **Round up, never down.** Say the most that could be sent, in the fewest
   words: "Your questions and the book up to this point." Do not say which
   parts are chosen, or how. If the honest answer is "sometimes all of it",
   the sentence says all of it. Overstating costs a little precision.
   Understating costs the reader's trust.
3. **A reader's words.** Name the company, not the product: "Apple's servers",
   not "Private Cloud Compute". Keep these off the screen: passages, excerpts,
   chunks, retrieval, embeddings, tokens, context, cache, identifiers, codes,
   requests, endpoints, payloads. "API key", a server's address and a model's
   name are allowed where the reader has to enter or choose one.
4. **Say what Issa Reader sends and to whom, then stop.** Never say what the
   other company does with it: not stored, kept, private, secure or used for
   training. Point to their policy: "Governed by OpenAI's privacy policy." For
   the reader's own server: "Governed by whoever operates this server." The
   platform's maker is another company too. Where Gemini Nano answers on an
   Android phone, the band says "Answered on this phone. Issa Reader sends
   nothing." and points to Google's policy.
5. **Promise that something is left out only when the code makes sending it
   impossible.** The app makes two such promises: nothing past the reader's
   place is sent, and a question an account cannot answer is sent nowhere
   else. It never promises that the book's title, author or chapter names are
   left out.
6. **One sentence, one point.** A second idea is a second line or an icon row.
   If a screen needs three sentences to say where a question goes, the screen
   needs redesigning.
7. **Be honest about the answer too.** "Answers stay within what you've read,
   but they can include spoilers and mistakes."
8. **One fact, one wording.** Each sentence is written once, in the wording
   file, and every screen reads it from there. Android uses the iPhone's
   sentence wherever the fact is the same. The device is named with
   `AskDevice.noun` or `LocalDevice.noun`, never typed as "iPhone".

## On the privacy pages

The pages are the full account. They name every place something is sent and
every company that receives it, say exactly what goes, and say how to delete
what is kept. What rule 3 keeps off the screen is written here, in plain
sentences: that Apple's servers are Private Cloud Compute, that Apple is sent
passages and not the whole book, that OpenAI is sent a random caching
identifier.

- A page never says less than the code sends.
- A page does not speak for another company either. It links their policy.
- When a page changes, the Effective date at its top changes with it.

## When code changes what is sent

Do all of these in the same pull request.

- [ ] The band, the card and the consent screen for that place say the new
      thing, in Swift and in Kotlin.
- [ ] `PRIVACY.md` and `PRIVACY-ANDROID.md` say it exactly under "What the app
      sends, and to whom". "Third parties" changes if a new company receives
      something. "What stays on your device" and "Retention and deletion"
      change if something new is kept. "The short version" changes if it is no
      longer true. The Effective date moves.
- [ ] The Play listing, `Android/play/listing/en-US/full_description.txt`, is
      still true.
- [ ] Each new sentence is in the list the rules tests walk: `disclosures` in
      `AskCopyRulesTests.swift`, and `AskAICopy.disclosures` in `AskAICopy.kt`.
      Both suites pass.
- [ ] Anything new that leaves the device is off until the reader turns it on.
- [ ] The pull request says in one line what now leaves the device that did
      not before, and who receives it. The maintainer updates the stores' own
      privacy forms from that line.

## What the tests hold

`AskCopyRulesTests` (Swift) and `AskCopyRulesTest` (Kotlin) walk every sentence
Ask AI shows about where a question goes.

- None may contain store, keep, retain, train, private or secure (rule 4), or
  title, author or chapter (rule 5). A harmless sentence that uses one of
  these words fails too. Reword it.
- "Never sent" appears once, in the accounts card's promise.
- The line that says what each place is sent may not contain passage, excerpt,
  token, identifier, code or context.
- A band that sends something lists what: the question, the book so far, and
  earlier books where the reader can ask across a series.
- Every consent says what a question sends, to whom, and what a question
  across a series adds.
- Text in a band has a contrast of 4.5:1 or better, in light and in dark.

Some sentences are older than rule 2 and still use the exact word. The consent
screens say "passages", and tests assert their words. Write new sentences to
the rules above, and leave the old ones unless the maintainer asks.

## Examples

| Instead of | Write |
| --- | --- |
| Private Cloud Compute | Apple's servers |
| Your question and relevant passages are sent | Your questions and the book up to this point. |
| Excerpts from earlier volumes may be included | When you ask across a series, the earlier books are sent too. |
| Stored securely on device | Your key stays on this iPhone. It isn't synced or backed up. |
| Your data is never used for training | Governed by Anthropic's privacy policy. |
| Requests go to your configured endpoint | Sent to your AI server |
| A random caching identifier is attached to each request | Nothing on the screen. `PRIVACY.md` says it. |

## Where the words are

- Ask AI: `Apps/Shared/Sources/Ask/AskAICopy.swift` and
  `Android/app/src/main/kotlin/com/benjaminissa/issareader/app/ask/AskAICopy.kt`
- Catalogs: `Apps/Shared/Sources/Catalogs/CatalogDecisions.swift` and
  `Android/app/src/main/kotlin/com/benjaminissa/issareader/app/catalogs/CatalogDecisions.kt`
- The rules tests: `Apps/IssaSharedTests/Sources/AskCopyRulesTests.swift` and
  `Android/app/src/test/kotlin/com/benjaminissa/issareader/app/ask/AskCopyRulesTest.kt`
- The privacy pages: `PRIVACY.md` and `PRIVACY-ANDROID.md`, at the top of the
  repository
- The Play listing: `Android/play/listing/en-US/`
