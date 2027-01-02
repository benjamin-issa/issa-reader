# Privacy Policy — Issa Reader

**Effective 2 January 2027.**

## The short version

**Issa Reader sends no data to its developer. There is no account to create, no
analytics, no crash reporting, no advertising, and no tracking of any kind.**

The app is a client for [Storyteller](https://storyteller-platform.dev/), a
server you or somebody you know runs. Your books, your reading position, your
ratings, reviews and shelves, and your sign-in all travel between your device and
*that* server. The developer of Issa Reader operates no server, receives no copy of any of it, and has no technical
means of obtaining it.

Issa Reader can also open EPUB books you choose from your own files, or
download from a book catalog (OPDS) whose address you add, with no Storyteller
server at all. Those books, and your place in them, stay on your device, unless
you choose to send a question about one to an AI service, as described below. A
catalog you add is contacted only when you add it, browse it or download from
it.

On Apple Watch, the app talks to the same Storyteller server and to your own
iPhone, and to no one else.

"Ask AI about your books" answers on your device unless you choose otherwise. If
you turn on Apple's servers in Settings › Ask AI, a question you send there goes
to Apple's Private Cloud Compute, with passages from the book you are reading,
up to your place (and, when you choose to ask across a series, excerpts from
earlier downloaded whole-number books in that series).
If you connect your own Anthropic or OpenAI account — or configure an
OpenAI-compatible server by address — in Settings › Ask AI, a question you send
there goes to that provider or server, with the book you are reading up to your
place (and, when you choose to ask across a series, excerpts from earlier
downloaded whole-number books in that series), under your account or server
terms. Nothing changes unless you turn one of these on.

The rest of this document says exactly what that means, because Apple's
[App Store Review Guideline 5.1.1(i)](https://developer.apple.com/app-store/review/guidelines/#privacy)
requires a policy to identify what is collected, name every third party that
receives data, and explain retention and deletion. All three are answered below.

## The parties, and which is which

Confusing these is the single easiest mistake to make about an app of this shape,
so they are named up front.

| | |
| --- | --- |
| **Issa Reader** (this app) | Software that runs on your Apple devices. Published by the developer named at the end of this policy. Collects nothing. |
| **Your Storyteller server** | A computer you or somebody you know operates, at an address you type into the app. It holds your library, your reading position, and your ratings, reviews and shelves. **It is not operated by the developer of Issa Reader.** |
| **Apple** | Distributes the app, and provides system features the app uses. Apple's own privacy policy governs anything Apple receives. |
| **An AI provider or server you choose** (optional) | Anthropic or OpenAI (with your own API key or ChatGPT sign-in), or an OpenAI-compatible server you configure by address in Settings › Ask AI. Its privacy policy — or whoever operates the server — governs what it receives. |
| **A catalog you add** (optional) | A book catalog (OPDS) at an address you type into the app, run by whoever publishes it. **It is not operated by the developer of Issa Reader.** Its operator's own policy governs what it receives. |

This policy covers the first only. What your server does with your data is
governed by whoever runs it — which, for most people using Issa Reader, is
themselves. The same goes for a catalog and whoever runs that.

## What the app collects

**Nothing is collected by, transmitted to, or accessible by the developer.**

There is no telemetry, no usage measurement, no identifier for advertisers, no
fingerprinting, no attribution SDK, and no crash reporting service. The app
contains one third-party software library,
[GRDB](https://github.com/groue/GRDB.swift), which stores data in a database file
on your own device and performs no networking whatsoever.

Because nothing is collected, there is nothing for the developer to sell, share,
disclose, retain, or lose.

## What stays on your device

The app stores the following locally. None of it leaves your device except as
described in the next section.

- **A sign-in token for your server**, held in the iOS/macOS Keychain. This is a
  credential for your server, not an account with the developer. If you use the
  Apple Watch app, the Watch holds a copy of the same token in its own Keychain
  (see *On your Apple Watch*, below).
- **Your own AI keys or ChatGPT sign-in session, if you add any**, held in the
  iOS/macOS Keychain on this device only — never synced to your other devices,
  never restored to a different one from a backup, and never written to the log
  — with the provider and model you chose for each. If you connect with ChatGPT,
  a random per-device installation identifier is also kept in local preferences
  for OpenAI's OAuth client registration. If you add an OpenAI-compatible
  server, its address, chosen model and optional thinking setting are kept in
  local preferences (and any API key you add is stored in the device-only
  Keychain above).
- **The address of your server**, as you typed it.
- **A cached copy of your library** — titles, authors, cover images, chapters,
  reading progress and, from version 1.15.0, your ratings, scores, reviews and
  shelves — in a local database, so the app works offline. A rating, review or
  reading status you change with no connection waits there until it can be sent.
- **A random identifier for saving your place** (from version 1.15.0), made up
  by the app the first time it is needed and kept with its preferences. It says
  nothing about you or the device. It is sent only to your own server, if that
  server runs Storyteller 3, as described below.
- **Your sync history** (from version 1.14.0) — for each book, the places you
  have been in it: when you started, paused, skipped or changed chapter, when a
  sleep timer was set and ran out, a place every five minutes while you read or
  listen, and a place that arrived from another of your devices. Each line has
  the time, the place, the chapter's name and whether you were reading or
  listening. It is kept in the app's local database, which is included in device
  backups. A line is removed after 30 days, or sooner in a book with more than a
  thousand of them. You can choose what is kept, turn it off or clear it in
  Settings › Sync history (Settings › Reading on a Mac). Signing out clears it for
  your server's books. A book you added yourself keeps its own until you remove
  the book. It is never sent anywhere, your own server included.
- **Books and audio you download**, stored in the app's own container and
  deliberately excluded from iCloud backup so that a large audiobook library does
  not consume your iCloud storage. From version 1.12.1 this includes ebooks the
  app downloads by itself for "Ask across a series" (Settings › Ask AI › Book
  extras, on unless you turn it off). While Ask can send a question to Apple's
  servers or your own AI account, downloading a book in a numbered series also
  downloads, from your Storyteller server, the ebook of each earlier book in that
  series that is not already on the device and is under 30 MB. They come one at a
  time, and only over Wi-Fi when "Download over Wi-Fi only" is on. Nothing is
  downloaded this way for books that were on the device before you updated. These
  ebooks are listed only under Downloads & storage (Downloads on a Mac), where
  each can be removed, and one you remove there is not downloaded this way again.
  They are removed when you remove the last later book of the series that needed
  them, and all of them when you turn "Ask across a series" off.
- **Your reading preferences** — typeface, text size, page colour, playback speed
  and control mappings.
- **A small snapshot for the home-screen widget** — the current book's title,
  author, chapter, progress and cover — in a shared App Group container readable
  only by Issa Reader and its own widget.
- **Book titles and authors in the on-device Spotlight index**, so you can find a
  book from system search. This index is local to your device and is not
  submitted to Apple for public search.
- **A diagnostics log**, kept for six hours and then discarded, and likewise
  excluded from iCloud backup. Credentials are removed as each line is written
  rather than when the log is read, so a token never reaches the file at all.
  This log stays on your device unless you deliberately export and send it (see
  below).
- **A text index of a book you ask questions about** — one small database per
  book, holding that book's own words so the app can search what you have
  already read. It is built on your device when you open Ask for a book (and for
  earlier whole-number books of the same series on the device, including the
  ebooks downloaded for "Ask across a series", when Apple's servers or a
  connected AI account is available), is excluded from iCloud backup, and
  is deleted when you delete the download (or when an ebook downloaded for "Ask
  across a series" is removed), remove a book you added from your
  files, or sign out (books from your server). Your questions and the answers
  are never written down: they exist while the sheet is open and are gone when
  you close it.
- **Ask by voice stays on your device.** If you hold the Ask button or tap the
  microphone in the Ask sheet, Issa Reader transcribes your spoken question
  locally using Apple's on-device Speech framework (downloading Apple's on-device
  language model from Apple once if your device does not already have it). Audio
  is processed in memory, is never written to disk, and never leaves your device.
  Transcribed text stays in the Ask box until you choose to send it, at which
  point it follows whichever answerer you selected below.
- **An on-device search model** (~307 MB, excluded from iCloud backup),
  downloaded when you tap Download in Settings › Ask AI, or by itself when you
  turn on Apple's servers or add or switch on an AI account: at once on Wi-Fi,
  and on a cellular or Low Data Mode connection only if you say so. It indexes
  the book locally on your device; only what you have already read in the current
  book (plus earlier downloaded books if you ask across a series) is ever
  searched. You can remove it at any time in Settings › Ask AI or Downloads &
  storage; once you remove it, or cancel its download, it is not downloaded again
  unless you tap Download.
- **Books you add from your files** — a copy of each EPUB you choose, its cover
  and any narration extracted from it, kept in the app's own container and
  excluded from iCloud backup (the original stays where you chose it from). Your
  reading position, highlights and bookmarks for these books are kept in the
  app's local database, which is backed up like the rest of it. Removing a book
  deletes the copy, its position, its highlights and bookmarks and its sync
  history; the original file is not touched. Signing out of a server does not
  remove them.
- **Catalogs you add, and the books you download from them** (from version
  1.11.0). For each catalog: the name you gave it, its address, the date you
  added it, and, if it asks for a sign-in, your username and the kind of sign-in
  it uses. These are kept in a file in the app's container, which is included in
  device backups. A catalog's password is held in the iOS/macOS Keychain on this
  device only, and is deleted when you remove the catalog. A book you download
  from a catalog is kept exactly as a book from your files is, with a note of
  which catalog it came from. The pages of a catalog and its covers are held in
  memory while you browse and are not kept.

Deleting the app deletes all of the above. One exception on the Mac: macOS keeps
Keychain items after an app is deleted, so remove your AI keys or ChatGPT
sign-in in Settings › Ask AI, and any catalog you signed in to, before deleting
the app from a Mac.

## What the app sends, and to whom

Two destinations, and others only if you add them or turn them on: Apple's
servers for a question, an AI provider, the one-time download of the optional
search model, a catalog, your own Apple Watch, a web or email link you tap in a
book, and a word you look up. Each is described below. There are no others.

**1. The Storyteller server you configured.** The app sends your sign-in, and
thereafter an authentication token, in order to list your library, download books
and audio (including, with "Ask across a series" on, the ebooks of a series'
earlier books, which it downloads by itself when you download a later one), and
record how far through a book you are and its reading status. It also sends what
you choose to change there: your star rating, and, from version 1.15.0, your
written review, your score for each of the server's categories, your shelves (a
shelf's name, the books on it and a smart shelf's rules, which are also sent
while you edit them, to count the books that match), and a request to make a
read-along or to stop one. From version 1.15.0, a place saved on a server that
runs Storyteller 3 also carries the kind of device it came from, such as "Issa
Reader on iPhone", and the random identifier above, because that server asks
which device saved it. It is the same for every place saved from that device. The
app contacts no server other
than the address you enter. What that server logs or retains is determined by its
operator and by the Storyteller software, not by this app.

**2. Apple's Handoff, between your own devices.** If you have Handoff enabled in
system settings, the app publishes the book and position you are currently
reading so you can continue on another of your Apple devices. This is carried by
Apple between devices signed into your Apple Account, is governed by
[Apple's Privacy Policy](https://www.apple.com/legal/privacy/), and can be turned
off in system settings. The developer receives nothing from it.

**Books you add from your files, or download from a catalog, are not sent to
your server, to Handoff, Spotlight or the widget.** They are read from the copy
on your device. One thing can send part of such a book, and it is yours to
choose: a question about it that you send to Apple's servers or to an AI account
carries passages from it, exactly as it would for a book from your server (see
below), and so does a question across a series that such a book belongs to.
Asked on your device, nothing about the book leaves it.

**"Ask AI about your books" keeps everything on your device unless you choose
otherwise, one question at a time.** By default it is answered by Apple's
Foundation Models framework — the on-device model behind Apple Intelligence —
running on the device in your hand. Your question, and the excerpts from your own
book that it is answered from, are processed there and sent to no one: not to the
developer, not to Apple, and not to your server. On a device that supports Apple
Intelligence the feature is on until you turn it off in Settings; where the
hardware cannot run the model, the feature is not offered — unless you add your
own AI key (below), which is then what answers.

**Apple's servers are off until you turn them on.** You turn them on in
Settings › Ask AI, after a screen that says what they are sent; from then on
they are one of the places the Ask screen offers for a question, and you can
make them the starting point for new questions. A question you send there goes
to Apple's Private Cloud Compute servers with passages from the book you are
reading, chosen from what you have read up to your place, and the answer comes
back. When you choose to ask across a series, excerpts from earlier
whole-number books of that series already downloaded on your device are sent
too, from anywhere in those books, with book numbers: the number of the book you
are reading, the numbers of the earlier books, and the numbers of any earlier
books that could not be searched. Nothing from after your place in the current
book is sent. Once you have turned Apple's servers on, opening the Ask screen
with them chosen may contact them once before you ask anything, to get the
model ready; that request carries the app's fixed instructions for answering
and nothing from any book.
Governed by [Apple's privacy policy](https://www.apple.com/legal/privacy/).
Requests count against a daily allowance tied to your Apple Account. The
developer receives nothing, either way. Each request to Apple's servers stands
alone, so a follow-up question you ask there is sent with the earlier questions
and answers from that Ask screen and the excerpts those answers came from; the
conversation itself stays in memory on your device, as above. If Apple's
servers cannot be reached, or decline to answer, a new question is answered on
your device instead and the answer says so. A follow-up is not, because your
device cannot carry the conversation on; the Ask screen offers to ask it on
your device as a new question.

**One-time model download, from Apple or from GitHub Releases (`github.com`).**
When you download the on-device search model in Settings, or it downloads by
itself because you turned on Apple's servers or an AI account, the app first asks
the App Store for its files, as it does for the app itself. If Apple cannot
supply them, the app fetches the same files over HTTPS from this project's GitHub
Releases. Either way the files are checked against fixed SHA-256 checksums on
your device before they are used. No book text, question or account data is sent
to either, and once downloaded the model runs completely offline on your device.

**3. An AI provider or server you choose, only with your own key, ChatGPT
account, or server address.** In Settings › Ask AI you can add an Anthropic or
OpenAI API key of your own, sign in with your ChatGPT account
(`auth.openai.com`) to use your ChatGPT plan, or configure an OpenAI-compatible
server by address (for example Ollama, LM Studio, `llama-server`, or
OpenRouter). Nothing about Ask changes until you do. Adding one shows what will
be sent and to whom, and saves nothing until you agree. After that, a question
goes to that provider or server only when you choose it in the Ask screen, or
make it your default in Settings: the question and the book you are reading, up
to your place (plus, when you choose to ask across a series, excerpts from
anywhere in earlier whole-number books of that series already downloaded on your
device, with the number of the book you are reading, the numbers of the earlier
books, and the numbers of any that could not be searched). With an API key, when
the question and the book text together come close to what the model can take —
in practice, a long book, however short the question — they may first be sent to
the same provider's token-counting service, to measure whether they fit; that
request carries the same question and book text, to the same company, under the
same key. If you ask follow-up questions while that Ask screen stays open,
earlier questions and answers from that screen are sent again to the same
provider or server so it can keep the thread together. Everything in the
conversation stays in memory only and is gone when you close the screen — or, if
an answer is still on its way when you close it, once you have seen that answer.
With OpenAI, every question about a book, the first as well as any follow-up,
also carries a random caching identifier, so OpenAI can reuse work it has
already done on the same book. It carries nothing about you or the book, but it
stays the same for that book until you close the app, sign out, or remove your
key or sign-in, so OpenAI can tell that those questions came from the same
place. Anthropic and OpenAI-compatible servers are sent no identifier. It is
sent under your account or server setup (billed to your API account, counted
toward your ChatGPT plan, or run on the server you chose). Each connected account
or server has a switch in Settings › Ask AI that leaves it out of the Ask screen
without disconnecting it. The app asks OpenAI not to store the conversation.
What each provider keeps of what it receives, and for how long, is governed by
its own privacy policy
([Anthropic](https://www.anthropic.com/legal/privacy),
[OpenAI](https://openai.com/policies/privacy-policy/)) and your account with it,
or — for an OpenAI-compatible server you configure — by whoever operates that
server. On a device that cannot run Apple Intelligence, an account or server you
connect is what answers. If the provider or server cannot answer, the app says
why; it never sends the question somewhere else on its own. The developer
receives nothing.

**When an answer is asked for a second time (from version 1.13.0).** The app
checks a generated answer before you see it. If the answer uses a name or word
the book has not used up to your place, the app may discard it and ask the same
place once more. That second request carries everything the first did (the
question, the book text and, for a follow-up, the earlier questions and answers)
and a short fixed instruction. It counts like any other: to Apple's servers,
against your daily allowance; to a provider or server you connected, under your
account with it. It happens once at most for each question. Asked on your
device, both stay on your device.

**4. A catalog, only if you add one (from version 1.11.0).** On the sign-in
screen and under **On this iPhone** (**On this iPad**, **Books on This Mac**)
you can add a book catalog (OPDS) by typing its address. The app then asks that
address, and the addresses its pages name, for what you open: the catalog's
pages, a search you type (the words go in the request), cover images, and a book
you choose to download. A cover or a book may be served by a different host
than the catalog itself, if the catalog's pages say so. These are ordinary web
requests: the catalog, and any such host, sees your IP address, the page or file
asked for, and the standard details a web request carries (such as the app's
name and version and your device's language). The app keeps no cookies from a catalog and
sends it no identifier, and nothing about your library, your reading position,
your highlights or your Storyteller server. If a catalog asks for a sign-in, the
username and password you type are sent only after you press the button, and
only to the address the form shows when you press it: never to another host,
including one that address later redirects to. The app tries HTTPS first. If you type an `http://`
address, or a bare address that answers only over HTTP, that traffic is
unencrypted, a password included; the form warns you and the button names the
address before anything is sent. What a catalog logs or retains is determined
by its operator. The developer receives nothing.

**5. Your own Apple Watch, if you install the Watch app (from version 1.11.0).**
See *On your Apple Watch*, below.

**6. A link in a book, only when you tap it (from version 1.13.0).** Tapping a
web link in a book opens its address in your browser, or in an app on your
device that handles that site. An email link opens your mail app with the
address filled in. The app itself fetches nothing: the site sees what any
website sees of a visit from your browser, and its own policy governs that.
Footnotes, and links from one part of a book to another, are read from the book
on your device. You can turn links off in Settings › Reading.

**7. A word you look up, only when you choose Look Up (from version 1.13.0).**
The app gives the word or short phrase to Apple's dictionary, which is part of
iOS, iPadOS and macOS, and which shows the meaning itself. It is not given the
sentence the word came from or the book's title, and the app does not keep the
words you look up. Apple says that when you use Look Up, limited information
will be sent to Apple; see
[Apple's page about this](https://www.apple.com/legal/privacy/data/en/siri-suggestions-search/).
Apple's dictionary screen can also offer to search the web. You can turn Look Up
off in Settings › Reading. The developer receives nothing.

**If you choose to share a diagnostics log**, the export goes wherever *you* send
it — mail, messages, a file. Credentials are redacted before they are written, but
the log does describe your activity in the app and may contain your server's
address and book titles. Read it before sending it to anyone, including the
developer.

## On your Apple Watch

From version 1.11.0, Issa Reader has an Apple Watch app. It downloads read-along
books to the Watch so you can listen without your iPhone nearby. It is part of
the same app and held to the same rule: nothing goes to the developer. It has no
"Ask AI" and no catalogs, so nothing in those sections applies to it.

**What the Watch keeps.** None of it leaves the Watch except as described under
the next heading.

- A sign-in token for your server, in the Watch's own Keychain, on the Watch
  only; and, in the app's preferences, your server's address, the name you
  are signed in under, and your account's identifier on that server, which is
  how the Watch can tell that a different account has signed in.
- A cached copy of your library's list — titles, authors and covers, with each
  book's reading status and saved place as your server last gave them — so the
  list draws offline. It is emptied when the Watch signs out; the covers of
  books still on the Watch stay with those books.
- The read-along books you download to the Watch.
- For each of those books: its size, your place in it, and when you last opened
  it and finished it. Your place is kept after a book is removed, so you can
  pick it up again.
- From version 1.15.0, a random identifier for saving your place, as the iPhone
  has (see *What stays on your device*, above).
- Places not yet sent to your server, which wait on the Watch until it can
  reach the server. If the Watch signs out first, it tries for a few seconds
  to send them and then deletes any it could not; they are never sent under
  another account.
- Which books the iPhone asked it to remove while one of them was playing, so
  the removal still happens after the app is closed, and a counter that puts
  the iPhone's requests in order.
- The Watch's settings: speed, the speaker rule, how finished books are cleared,
  how much room books may take, what a double tap and the Action button do,
  whether your current book is kept on the Watch, and whether your iPhone
  offers to continue from it. With them, a note that the speaker has been used
  and one that a sign-out notice has been read.
- From version 1.14.0, a sync history of its own: the places you have been in a
  book you listened to on the Watch, kept as the iPhone keeps its own (see *What
  stays on your device*, above) and listed under More in the player. It stays on
  the Watch. The switch on the iPhone turns it off, and clearing all history on
  the iPhone clears it too. Signing the Watch out deletes it.
- A small snapshot of the current book — title, author, chapter, progress and a
  small cover — for the complications and the Smart Stack card, in a container
  readable only by Issa Reader on the Watch and its own widgets.
- From build 80, a record of the last time you pressed Play and the Watch was
  asked for its sound: when, whether the Watch gave it, the error code if not,
  the kinds and names of the outputs it listed (for example "AirPods Pro"),
  whether it was charging and your speaker setting. It is shown in Settings ›
  Sound check, so that a problem with headphones can be described; it stays on
  the Watch, and the app's diagnostics log records only the kinds of outputs,
  never their names.

**What the Watch sends, and to whom.** Two destinations.

*Your Storyteller server*, directly from the Watch. It sends the sign-in token
in order to list your library and its covers, download a book (over Wi-Fi), and
record how far through it you are: the same requests your iPhone makes, to the
same address. From version 1.15.0, a place saved on a server that runs
Storyteller 3 also carries the words "Issa Reader on Apple Watch" and a random
identifier of the Watch's own, as the iPhone's do.

*Your own iPhone*, over Apple's link between an iPhone and the Watch paired with
it. That link is Apple's, runs only between your two devices, and is governed by
[Apple's Privacy Policy](https://www.apple.com/legal/privacy/). Over it:

- the iPhone gives the Watch your server's address and the name you are signed
  in under, and, when the Watch asks, the sign-in token itself. The token is
  handed over only in the direct answer to that request; it is never left in
  the link's own storage;
- the two keep the Watch's settings the same on both, among them whether sync
  history is kept and when you last cleared it;
- the iPhone tells the Watch which books you chose to keep on it, and when you
  remove one or sign the Watch out from the iPhone. Each of these carries a
  counter and nothing else about you, so a message that arrives late is not
  mistaken for a new one;
- the Watch tells the iPhone which books are on it, by title, how large each
  is, how far each download has got, and how much room they take together. It
  does not report how much free space the Watch has;
- each tells the other when it last saved a place in a book, so "Picked up from
  iPhone" and "Listened on Apple Watch" can be shown;
- a bookmark you make on the Watch is handed to the iPhone, because bookmarks
  are kept on the device and not on your server;
- "Play on iPhone" sends the book and your place to the iPhone.
- From build 80, while a book is playing on the iPhone, the iPhone tells the
  Watch which book it is (its identifier and title) and when it last confirmed
  it, so the Watch can offer its Now Playing controls; it tells the Watch again
  when the book stops.

**What the iPhone keeps about the Watch.** In the app's preferences on the
iPhone: which books you chose to keep on the Watch, the Watch's settings, and
what the Watch last reported — the books on it, their sizes and progress, and
where and when you last listened there. A bookmark made on the Watch is sent
with the server address and account it was made under, so the iPhone adds it
only for that account. One that arrives while the iPhone app is signed out is
kept on the iPhone until that account signs in again. Signing out of your
server on the iPhone leaves the list of what is on the Watch in place, because
the books are still on the Watch and that list is how you remove them from the
iPhone; deleting the app removes it.

**Signing in.** The Watch normally uses your iPhone's sign-in: one token, held
on both devices. "Sign out of this Watch" makes the Watch forget its copy.
Signing out on the iPhone signs the Watch out as well. Either way the books
already on the Watch stay and still play, each with its place. If a different
account then signs in to the same library, the Watch clears those places
first, so one reader's place is never written into another's library. Where there is no
signed-in iPhone to ask, the Watch can sign in on its own: it shows a short code
and an address, you approve the code on your server's own page in a browser, and
your server gives the Watch a token of its own; signing that Watch out also asks
your server to end that session. No password is ever typed on the Watch.

**Removing things.** Removing a book on the Watch deletes its files from the
Watch. A finished book is removed a day after you finish it unless you choose to
keep it, and when books outgrow the room you allowed, the one opened longest ago
goes first. Deleting the Watch app removes everything it kept.

## Third parties

Apple's guideline requires that any third party receiving user data offer
equivalent protection. **No third party receives user data from this app**, so
the requirement is satisfied by there being nothing to pass on. The exceptions
are yours to make: a question you choose to send to Apple's servers, which
Apple's privacy policy governs; one you choose to send to an AI provider or
OpenAI-compatible server you configured, which goes there under your account or
server operator's terms; the requests you make of a catalog you added; a web
link you tap in a book; and a word you look up. For completeness:

- **GRDB** — a database library. Runs entirely on your device; sends nothing.
- **Apple** — distributes the app and provides Handoff, Keychain, Spotlight,
  the widget system, on-device speech recognition, the dictionary behind Look
  Up and the link between an iPhone and its Apple Watch. Governed by Apple's own privacy policy. If you turn on
  Apple's servers and send a question there, Apple's Private Cloud Compute
  answers it, as described above.
- **Anthropic and OpenAI** — receive nothing unless you add your own key, or
  sign in with ChatGPT, and send a question to them, as described above.
  Signing in with ChatGPT is itself a request to OpenAI.
- **An OpenAI-compatible AI server you configure** — receives nothing unless you
  enter its address and send a question to it, as described above. What it does
  with that data is governed by whoever operates it (which may be you, on your
  own machine, or a hosted provider such as OpenRouter).
- **GitHub** — serves the on-device search model's files when it is downloaded
  (because you tapped Download, or turned on Apple's servers or an AI account)
  and Apple cannot supply them, and receives nothing about you, your books or
  your questions beyond that download request.
- **A catalog you add, and any host its pages point to for a cover or a book** —
  receives the requests described above because you directed the app to it.
- **Your server operator** — receives the data described above because you
  directed the app to talk to them. If that is you, you are your own operator.
- **The Storyteller project** — publishes the server software under the MIT
  licence. It is a separate project. Installing or running it is not this app's
  doing, and the Storyteller project receives nothing from this app.

No data is sold or shared for advertising or any other purpose, because none is
gathered. Issa Reader does not engage in "sharing" or "sale" as those terms are
defined by the California Consumer Privacy Act, and does not track users across
apps or websites as defined by Apple's App Tracking Transparency.

## Retention and deletion

**By the developer:** nothing is retained, because nothing is received. There is
no database to delete you from and no request to make.

**On your device:** everything listed above is retained until you remove it. You
can:

- sign out in **Settings**, which discards the stored token and, at your option,
  the books you have downloaded;
- turn sync history off, or clear it, in **Settings › Sync history** (**Settings ›
  Reading** on a Mac);
- delete individual downloads under **Downloads & storage**, including the ebooks
  downloaded for "Ask across a series" (turning that switch off in Settings › Ask
  AI removes all of them);
- remove a book you added from your files or downloaded from a catalog under
  **On this iPhone** (**On this iPad**, **Books on This Mac**);
- remove a catalog in the same place, which deletes its saved address, username
  and password; books you downloaded from it stay until you remove them;
- remove an AI key, or sign out of ChatGPT, under **Settings › Ask AI**;
- remove the on-device search model under **Settings › Ask AI** or **Downloads &
  storage**; it is not downloaded again unless you tap Download;
- on Apple Watch, remove a book or choose **Sign out of this Watch** in the
  Watch app, or delete the Watch app, which removes everything it kept;
- delete the app, which removes the entire container — token, cache, downloads,
  preferences, widget snapshot and log;
- the diagnostics log discards itself after six hours regardless.

**On your server:** deleting your account or your data there is a matter for its
operator and for Storyteller's own controls. The developer of Issa Reader cannot
reach it.

**At Apple, an AI provider or a catalog:** what each keeps of a question you
sent it, or of the requests you made of it, is governed by its own policy; the
developer holds none of it. Turning Apple's servers off, removing a key, signing
out of ChatGPT or removing a catalog stops any more being sent.

**Withdrawing consent** is therefore simply turning Apple's servers off,
removing an AI key, signing out of ChatGPT, removing a catalog, signing out or
deleting the app; there is no separate consent held by the developer to
withdraw.

## Your rights under GDPR, UK GDPR and CCPA

If you are in the European Economic Area, the United Kingdom, California or a
jurisdiction with comparable law, you have rights of access, correction, erasure,
portability and objection over personal data held about you.

The developer of Issa Reader is **not a data controller or data processor of any
personal data** in connection with this app, holding none. Those rights are
therefore exercised against the operator of the Storyteller server you use — which
is very often yourself. If somebody else runs your server, direct your request to
them. For a catalog you added, the same goes for whoever runs it; for a
question you sent to Apple's servers or to an AI provider, that company.

## Children

Issa Reader is not directed at children and knowingly collects no information
from anyone, of any age. It contains no advertising, no in-app purchases, no
social features and no messaging. The books shown are whatever the server or
catalog you connect to provides, or you add from your own files; the app itself
supplies none.

## Security

Your sign-in token, any AI key or ChatGPT sign-in you add, and any catalog
password are stored in the system Keychain rather than in ordinary app storage.
Network requests to your server or AI server use HTTPS wherever the server
offers it; if you deliberately enter an `http://` address for a server on your
own network, the app honours that choice (and warns when connecting to a
non-local `http://` AI server), and that traffic is unencrypted. The same holds
for a catalog, where the app also warns you before a password would travel
unencrypted. Requests to Anthropic, OpenAI, and OpenAI's sign-in use HTTPS only.
Data on your device is protected by your device passcode and Apple's file
protection.

No system is perfectly secure, and no assurance of absolute security is given.

## Disclaimer

Issa Reader is free, open-source software published under the MIT licence and
provided **"as is", without warranty of any kind**, as set out in the
[LICENSE](LICENSE) file. To the fullest extent permitted by law, the developer
accepts no liability for the practices, security, availability or content of any
Storyteller server or catalog, for the Storyteller software itself, or for any
loss arising from use of this app.

Nothing in this policy limits any right you have that cannot lawfully be limited.

## Changes

This policy will be updated if the app's behaviour changes. The effective date at
the top will change with it, and the full revision history is public in the
repository this file lives in. Material changes will be noted in the release
notes of the version that introduces them.

## Contact

Questions about this policy, or about the app's handling of data, can be sent to:

**issa-reader@protonmail.com**

Issa Reader is developed by **Benjamin Issa** in the **United States**.

Please note that a question about the contents of a particular library, or a
request to access or delete data held there, has to go to whoever runs that
Storyteller server — see *Your rights* above. The developer has no access to any
server and cannot act on such a request.

---

*This document describes the behaviour of Issa Reader as published. It is not
legal advice. If you need certainty about your obligations in a particular
jurisdiction, have it reviewed by a lawyer.*
