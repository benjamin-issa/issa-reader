# Privacy Policy — Issa Reader for Android

**Effective 2 January 2027.**

## The short version

**Issa Reader sends no data to its developer. There is no account to create, no
analytics, no crash reporting, no advertising, and no tracking of any kind.**

The app is a client for [Storyteller](https://storyteller-platform.dev/), a
server you or somebody you know runs. Your books, your reading position, your
ratings, reviews and shelves, and your sign-in all travel between your device and
*that* server. The developer of Issa Reader operates no server, receives no copy of any of it, and has no technical
means of obtaining it.

Issa Reader can also open EPUB books you choose from your own files, or (from
version 1.11.0) download from a book catalog (OPDS) whose address you add, with
no Storyteller server at all. Those books, and your place in them, stay on your
device, unless you choose to send a question about one to an AI provider, as
described below. A catalog you add is contacted only when you add it, browse it
or download from it.

If you turn on "Ask AI about your books", Google's ML Kit library, which runs the
on-device model that answers, sends Google diagnostics about its own use. It
never sends your questions, the answers or your books. It is off unless you
turn it on.

If you add your own Anthropic or OpenAI API key in Settings › Ask AI, (from
version 1.9.0) sign in there with your ChatGPT account, or (from version 1.12.0)
configure an OpenAI-compatible AI server there by its address, a question you
choose to send to that provider or server goes there, with the book you are
reading up to your place (and, from version 1.11.0, when you choose to ask
across a series, excerpts from earlier downloaded whole-number books in that
series), under your account with them or that server's terms. Nothing changes
unless you add a key, sign in or add a server.

From version 1.11.0 you can speak a question instead of typing it. Your phone's
own on-device speech recognition turns it into text; the app itself never
records you and sends no audio anywhere.

From version 1.9.0 the app can also use an optional search model, which runs
on your device and helps "Ask AI about your books" find earlier scenes. From
version 1.12.1 it is downloaded on its own, on Wi-Fi, when you connect an AI
account or switch one on in Settings › Ask AI (or turn Ask on with one already
on). A download that starts because you connected or switched on an account
waits for Wi-Fi: away from Wi-Fi the app asks whether to download now or wait,
and with Data Saver on it waits without asking. It is never downloaded by an
update alone, or again after you remove it, unless you tap Download. It is
delivered once by Google Play where Play can supply it, and otherwise
downloaded once from this project's releases on GitHub. Neither learns
anything about your books or your questions; each sees only the download
itself.

The rest of this document says exactly what that means, because Google Play's
[User Data policy](https://support.google.com/googleplay/android-developer/answer/10144311)
requires a policy to identify what is collected, name every third party that
receives data, and explain retention and deletion. All three are answered below.

## The parties, and which is which

Confusing these is the single easiest mistake to make about an app of this shape,
so they are named up front.

| | |
| --- | --- |
| **Issa Reader** (this app) | Software that runs on your Android device. Published by the developer named at the end of this policy. Collects nothing. |
| **Your Storyteller server** | A computer you or somebody you know operates, at an address you type into the app. It holds your library, your reading position, and your ratings, reviews and shelves. **It is not operated by the developer of Issa Reader.** |
| **Google** | Distributes the app through Google Play, and provides system features the app uses. Google's own privacy policy governs anything Google receives. |
| **An AI provider or server you choose** (optional) | Anthropic or OpenAI, only if you add your own API key in Settings › Ask AI or, from version 1.9.0, sign in there with your ChatGPT account; or, from version 1.12.0, an OpenAI-compatible AI server you configure there by its address (for example Ollama or LM Studio on your own computer, or a hosted service such as OpenRouter). A provider's privacy policy governs what it receives, under your account with it; a server's is governed by whoever operates it. **A server you configure is not operated by the developer of Issa Reader.** |
| **A catalog you add** (optional, from version 1.11.0) | A book catalog (OPDS) at an address you type into the app, run by whoever publishes it. **It is not operated by the developer of Issa Reader.** Its operator's own policy governs what it receives. |

This policy covers the first only. What your server does with your data is
governed by whoever runs it — which, for most people using Issa Reader, is
themselves. The same goes for a catalog and whoever runs that.

## What the app collects

**Nothing is collected by, transmitted to, or accessible by the developer.**

There is no telemetry, no usage measurement, no identifier for advertisers, no
fingerprinting, no attribution SDK, and no crash reporting service. The app
contains these third-party software libraries:

- Google's [AndroidX](https://developer.android.com/jetpack/androidx) libraries,
  including Media3, which plays audio, and SQLite, which stores data in a
  database file on your own device. They perform no networking of their own.
- [OkHttp](https://square.github.io/okhttp/), which carries the app's requests to
  your server — and, only if you add your own AI key or sign in with ChatGPT,
  the questions you send to that provider, and, only if you download the search
  model (by tapping Download or, from version 1.12.1, by connecting or switching
  on an AI account), that one download, and, only if you add a catalog, the
  requests you make of it — and to no one else.
- Google's [ML Kit](https://developers.google.com/ml-kit), used only by "Ask AI
  about this book", and not started at all until you turn that feature on. What
  it sends Google is described below.
- Google's [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) and LiteRT
  (from version 1.9.0), which run the optional search model on your device.
  They perform no networking of their own.
- Google Play's [asset delivery](https://developer.android.com/guide/playcore/asset-delivery)
  library (from version 1.9.0), used only to download the search model — when
  you tap Download, or from version 1.12.1 when you connect or switch on an AI
  account: it asks the Google Play Store on your device to deliver the model's
  file, and is not called at all before that.

Because nothing is collected, there is nothing for the developer to sell, share,
disclose, retain, or lose.

## What stays on your device

The app stores the following locally. None of it leaves your device except as
described in the next section.

- **A sign-in token for your server**, encrypted with a key held in the Android
  Keystore. This is a credential for your server, not an account with the
  developer.
- **The address of your server**, as you typed it.
- **Your own AI keys, if you add any** — an Anthropic or OpenAI API key, each
  encrypted with a key held in the Android Keystore and kept in storage that is
  excluded from backup and device transfer, so it never leaves this device and
  is never written to the log. The provider and model you chose for each are
  kept with your preferences, which are backed up; a backup restored to another
  device brings those and not the key. Signing out of your server does not
  remove a key; removing it in Settings › Ask AI, or uninstalling the app,
  does.
- **Your own AI server, if you add one** (from version 1.12.0): its address,
  the model you chose and its Thinking setting are kept with your preferences,
  which are backed up. Any API key you add for it is held as the AI keys above
  are — encrypted with a key held in the Android Keystore, excluded from backup
  and device transfer, never written to the log. A server added without a key
  has nothing encrypted to lose, so a backup restored to another device brings
  it back connected, at the address you typed; one with a key asks for the key
  again there.
- **Your ChatGPT sign-in, if you use one** (from version 1.9.0), held the same
  way and under the same rules — encrypted with a key held in the Android
  Keystore, in storage excluded from backup and device transfer: the access and
  refresh tokens OpenAI issues to this app for your account, and the email
  address of that account, shown in Settings so you can see which account is
  connected. The app never sees your ChatGPT password. Beside them, in the
  app's preferences, are a random identifier for this installation and the
  client identifier OpenAI issued when you first signed in; both are sent to
  OpenAI when you sign in, as its sign-in requires, and to no one else.
- **A cached copy of your library** — titles, authors, cover images, chapters,
  reading progress and, from version 1.15.0, your ratings, scores, reviews and
  shelves — in a local database, so the app works offline. A rating, review or
  reading status you change with no connection waits there until it can be sent.
- **A random identifier for saving your place** (from version 1.15.0), made up
  by the app the first time it is needed and kept with its preferences, which are
  backed up. It says nothing about you or the device. It is sent only to your own
  server, if that server runs Storyteller 3, as described below.
- **Books and audio you download**, stored in the app's own storage and
  deliberately excluded from Android's backup to your Google account so that a
  large audiobook library does not consume your Google storage.
- **Earlier books of a series, for "Ask across a series"** (from version
  1.12.1). While "Ask AI about your books" and "Ask across a series" are on and
  an AI account you connected is switched on, downloading a book of a numbered
  series also downloads, from your own server, the ebook of each earlier
  whole-number book of that series that is under 30 MB and not already on your
  device. They are stored like any other download and excluded from backup,
  but are not shown in your library or among your downloads: they are listed
  only under Settings › Downloads & storage, "For Ask across a series", where
  each can be removed (and is then not downloaded again). They are removed
  when no downloaded book of the series needs them any more, and all of them
  when you turn "Ask across a series" off. Downloading them is a request to
  your own server and to nobody else; what a question across a series sends is
  described below.
- **Your sync history** (from version 1.14.0) — for each book, the places you
  have been in it: when you started, paused, skipped or changed chapter, when a
  sleep timer was set and ran out, a place every five minutes while you read or
  listen, and a place that arrived from another of your devices. Each line has
  the time, the place, the chapter's name and whether you were reading or
  listening. It is kept in the app's local database, which is backed up with
  the app's preferences. A line is removed after 30 days, or sooner in a book with more than a
  thousand of them. You can choose what is kept, turn it off or clear it in
  Settings › Sync history. Signing out clears it for your server's books. A book
  you added yourself keeps its own until you remove the book. It is never sent
  anywhere, your own server included.
- **Your reading preferences** — typeface, text size, page colour, playback speed
  and control mappings.
- **A small snapshot for the home-screen widget** — the current book's title,
  author, chapter, progress and cover — in the app's private storage, readable
  only by Issa Reader and its own widget.
- **Recent book titles as launcher shortcuts**, so you can open a book by
  pressing and holding the app's icon. These are kept by your device's launcher,
  on your device, and are removed when you sign out.
- **A diagnostics log**, kept for six hours and then discarded, and likewise
  excluded from backup. Credentials are removed as each line is written
  rather than when the log is read, so a token never reaches the file at all.
  From version 1.13.0 it also records your phone's maker and model, the app's
  build number and, when something fails, where in the app's code.
  This log stays on your device unless you deliberately export and send it (see
  below).
- **A text index of a book you ask questions about** — one small database per
  book, holding that book's own words so the app can search what you have
  already read. It is built on your device the first time you ask a question
  about that book or, from version 1.9.0, once you have downloaded the optional
  search model, when you open a book with "Ask AI about your books" turned on.
  From version 1.11.0, when an AI account you connected is available, one is
  also built for each earlier whole-number book of the same series that is on
  your device, so a question across the series can search them. It is
  excluded from backup, and is deleted when the book's last copy on your
  device goes, when you remove a book you added from your files, or when you
  sign out (books from your server). Your questions and the answers are never
  written down: they exist while the sheet is open and are gone when you close
  it.
- **An optional on-device search model** (from version 1.9.0; from version
  1.12.1 downloaded on Wi-Fi when you connect or switch on an AI account, or
  when you tap Download in Settings › Ask AI), about 165 MB, excluded from
  backup. It runs entirely on your device to match questions with earlier
  passages in what you have already read; what it works out about a book is
  kept in that book's text index, above, and nowhere else. It can be removed at
  any time in Settings › Ask AI or Settings › Downloads & storage, and is then
  not downloaded again unless you tap Download. Signing out of your server does
  not remove it: it is one download for every server and every book.
- **Books you add from your files** — a copy of each EPUB you choose, its cover
  and any narration extracted from it, kept in the app's own storage and
  excluded from backup (the original stays where you chose it from). Your
  reading position, highlights and bookmarks for these books are kept in the
  app's local database, which is backed up with the app's preferences. Removing
  a book deletes the copy, its position, its highlights and bookmarks and its
  sync history; the original file is not touched. Signing out of a server does
  not remove them.
- **Catalogs you add, and the books you download from them** (from version
  1.11.0). For each catalog: the name you gave it, its address, the date you
  added it, and, if it asks for a sign-in, your username and the kind of sign-in
  it uses. These are kept in a file in the app's own storage, which is excluded
  from backup. A catalog's password is encrypted with a key held in the Android
  Keystore, in storage excluded from backup and device transfer, and is deleted
  when you remove the catalog. A book you download from a catalog is kept
  exactly as a book from your files is, with a note of which catalog it came
  from on the book's record in the local database. The pages of a catalog and
  its covers are held in memory while you browse and are not kept.

Uninstalling the app deletes all of the above.

## What the app sends, and to whom

Exactly two destinations, and others only if you add or choose them: an AI
provider, the one-time download of the optional search model, a catalog, a web
or email link you tap in a book, and a word you hand to another app. Each is
described below. There are no others.

**1. The Storyteller server you configured.** The app sends your sign-in, and
thereafter an authentication token, in order to list your library, download books
and audio, and record how far through a book you are and its reading status. It
also sends what you choose to change there: your star rating, and, from version
1.15.0, your written review, your score for each of the server's categories, your
shelves (a shelf's name, the books on it and a smart shelf's rules, which are also
sent while you edit them, to count the books that match), and a request to make a
read-along or to stop one. From version 1.15.0, a place saved on a server that
runs Storyteller 3 also carries the words "Issa Reader on Android" and the random
identifier above, because that server asks which device saved it. It is the same
for every place saved from this device. The app contacts no server other
than the address you enter. What that server logs or retains is determined by its
operator and by the Storyteller software, not by this app.

**2. Google, only if you turn on "Ask AI about your books".** The model that
answers runs on your device, through Google's ML Kit library, and ML Kit reports
diagnostics about its own use to Google. According to Google's
[ML Kit data disclosure](https://developers.google.com/ml-kit/android-data-disclosure),
these are device information (manufacturer, model, OS version and build, available
ML hardware), the app's package name and version, device and per-installation
identifiers, performance metrics such as latency, the API's configuration, the
size of its input and output, the feature's version, event types and error codes.
They are sent over HTTPS. They do not include your questions, the answers or your
books, and the developer receives none of it. Until you turn the feature on, the
app does not start ML Kit at all, not even to check whether your device can run
the model. If the model is not yet on your device, the app asks Android to
download it from Google once this device is where your questions go: when you
turn the feature on, unless an AI account you connected is your default; and
otherwise when you choose this device to answer, in Settings › Ask AI or for a
single question, or when that account is switched off, removed or no longer your
default. What Google does with what it receives is governed by [Google's Privacy Policy](https://policies.google.com/privacy), and
all of this stops when you turn the feature off.

**Books you add from your files, or download from a catalog, are not sent to
your server, to the widget or to the launcher's shortcuts.** They are read from the copy on your device. One
thing can send part of such a book, and it is yours to choose: a question about
it that you send to an AI account you connected carries passages from it,
exactly as it would for a book from your server (see 3, below), and so does a
question across a series that such a book belongs to. Asked on your device,
nothing about the book leaves it.

**Ask by voice stays on your phone (from version 1.11.0).** If you tap the
microphone in the Ask screen, or press and hold the Ask button in the reader,
the app asks Android's on-device speech recognition to listen and hand back
text. The app asks for the microphone permission the first time, because
Android requires it of any app that starts recognition, but it never opens the
microphone itself: no audio reaches the app, and none is recorded, written to
storage or sent anywhere by the app. Only the recogniser Android provides for
recognition on the device, without a server, is used. Where a phone has none,
the microphone is not offered at all, and the app never falls back to a
recogniser that could use a server. To help it hear the names in your book,
the app gives that on-device recogniser up to 80 names you have already met in
what you have read, and in a series' earlier books where a question across the
series is on offer (Android 13 and later). If the language is not yet on your
phone, Android's speech service downloads it; that download is the system's
own, and the app passes it only the language. The text stays in the Ask box
until you choose to send it, and then follows whichever answerer you selected,
as a typed question does.

**"Ask AI about your books" sends your questions nowhere unless you choose a
provider of your own (3, below).** It is answered by Gemini Nano, the on-device
model behind Android's AICore, running on the device in your hand. Your
question, and the excerpts from your own book that it is answered from, are
processed there and sent to no one: not to the developer, not to Google, and not
to your server. The feature is off unless you turn it on in Settings, and it
needs a device that can run Gemini Nano; where the hardware cannot run the
model, the feature is not offered — unless you add your own AI key, which is
then what answers.

**Optional one-time model download, from Google Play or from GitHub, from
version 1.9.0.** When the optional on-device search model is downloaded — from
version 1.12.1 on Wi-Fi when you connect or switch on an AI account, or
whenever you tap Download in Settings — the app obtains its one pinned file in
one of two ways, and verifies the file's size and SHA-256 checksum on your
device before using it whichever way it came.

- *From Google Play, where it is available.* The file is part of the app as
  Play distributes it, delivered on request rather than with the install. The
  app asks the Google Play Store on your device for it, and Play downloads it
  as it downloads the app and its updates: under the Google account the app
  was installed with, and under
  [Google's Privacy Policy](https://policies.google.com/privacy). The app sends
  Play nothing about your books or your questions.
- *Otherwise from GitHub.* Where Play cannot supply the file — the app was not
  installed by Play, Play reports an error, or its delivery does not make
  progress — the app downloads the same file over HTTPS from this project's
  releases on GitHub (`github.com`, which hands the download to GitHub's file
  host under `githubusercontent.com`). GitHub sees what any web server sees of
  a download: your IP address and the file requested. No account is involved.
  What GitHub keeps of that request is governed by the
  [GitHub Privacy Statement](https://docs.github.com/en/site-policy/privacy-policies/github-general-privacy-statement).

No book text, question or account data is ever sent to either, and once
downloaded the model runs completely offline on your device. A download you
start carries on if you leave the app, under a notification that says so, and
on mobile data the app asks before it starts. One that starts because you
connected or switched on an account waits for Wi-Fi: away from Wi-Fi the app
asks whether to download now or wait.

**3. An AI provider or server you choose, only with your own key, sign-in or
server address.** In Settings › Ask AI you can add an Anthropic or OpenAI API
key of your own, sign in with your ChatGPT account (from version 1.9.0), or
(from version 1.12.0) configure an OpenAI-compatible AI server by its address
— for example Ollama, LM Studio or `llama-server` on your own computer, or a
hosted service such as OpenRouter — with an API key only if it needs one.
Nothing about Ask changes until you do. Adding one shows what will be sent and
to whom, and saves nothing until you agree. To check a server's address, the
app asks the server for its list of models, with any key you entered; that
request carries nothing about you or your books. After that, a question goes
to that provider or server only when you choose it in the Ask screen, or make
it your default in Settings: the question and the book you are reading, up to
your place (to a server you configured, the passages of it the question needs,
as Ask finds them, rather than all of it). From version 1.11.0, when you choose to ask
across a series, excerpts from anywhere in earlier whole-number books of that
series already downloaded on your device are sent too, with book numbers: the
number of the book you are reading, the numbers of the earlier books, and the
numbers of any that could not be searched. A question across a series is never
answered on your device; it is offered only where an account you connected can
take it. With an API key, when the question and the book text together come
close to what the model can take — in practice, a long book, however short the
question — they may first be sent to the same provider's token-counting service,
to measure whether they fit; that request carries the same question and book
text, to the same company, under the same key. If you ask follow-up questions (from version
1.10.0) while that Ask screen stays open, earlier questions and answers from
that screen are sent again to the same provider or server so it can keep the
thread together. If you change a server's address or key, a conversation
already open with it ends there: its next question starts afresh, at the new
address. Everything in the conversation stays in memory only and is gone when
you close the screen — or, if an answer is still on its way when you close it,
once you have seen that answer. With OpenAI, every question about a book, the
first as well as any follow-up, also carries a random caching identifier, so
OpenAI can reuse work it has already done on the same book. It carries nothing
about you or the book, but it stays the same for that book until the app is
closed, you sign out, or you remove your key or sign-in, so OpenAI can tell
that those questions came from the same place. Anthropic and an
OpenAI-compatible server are sent no identifier. The app asks OpenAI not to
store the conversation. A question to Anthropic or OpenAI is sent over HTTPS,
to its own API address and nowhere else, under your account and billed to it.
A question to a server you configured is sent to the address you typed and
nowhere else, over `https://` or, if that is what you typed, `http://` — which
travels unencrypted, and the app warns you of that before you connect to an
`http://` server that is not this device itself; it is run on that server,
under its operator's terms. Each connected account or server has a switch in
Settings › Ask AI that leaves it out of the Ask screen without disconnecting
it. Governed by each provider's privacy policy (see *Third parties*, below)
and your account with it, or, for a server you configured, by whoever operates
it. Nothing is sent to a provider or server before you ask it something. On a
device that cannot run Gemini Nano, an account or server you add is what
answers. If the provider or server cannot answer, the app says why; it never
sends the question somewhere else on its own. The developer receives nothing.

**Signing in with ChatGPT instead of a key (from version 1.9.0).** In the same
place you can sign in with your ChatGPT account, so that questions use your
ChatGPT plan rather than an API key. The sign-in page is OpenAI's own
(`auth.openai.com`), opened in a tab of your browser; you type your password
there, not into the app, and the app never sees it. While it waits for you to
finish there, the app shows a notification saying so, which goes when the
sign-in ends. When you approve, OpenAI gives the app tokens for your account
and the account's email address, which are kept as described above. To sign in,
the app sends OpenAI its name, a random identifier for this installation, and
the address on your own device that OpenAI's page should hand the result back
to. As with a key, the app shows what will be sent and to whom before anything
is saved, and after that a question goes to OpenAI only when you choose it: the
question and the book you are reading, up to your place, with a series'
earlier books, follow-up questions and the caching identifier as described
above. Those requests count
toward your ChatGPT plan's usage limits. They are made under your ChatGPT
account, not an API account. Governed by
[OpenAI's privacy policy](https://openai.com/policies/privacy-policy/) and the
data controls in your ChatGPT account's own settings, which are yours to check
and to change. Signing out in Settings › Ask AI deletes the tokens from
your device and asks OpenAI to revoke them. The developer receives nothing.

**When an answer is asked for a second time (from version 1.13.0).** The app
checks a generated answer before you see it. If the answer uses a name or word
the book has not used up to your place, the app may discard it and ask the same
place once more. That second request carries everything the first did (the
question, the book text and, for a follow-up, the earlier questions and answers)
and a short fixed instruction. It counts like any other to a provider or server
you connected, under your account with it. It happens once at most for each
question. Asked on your phone, both stay on your phone.

**4. A catalog, only if you add one (from version 1.11.0).** On the sign-in
screen and under **On this phone** you can add a book catalog (OPDS) by typing
its address. The app then asks that address, and the addresses its pages name,
for what you open: the catalog's pages, a search you type (the words go in the
request), cover images, and a book you choose to download. A cover or a book
may be served by a different host than the catalog itself, if the catalog's
pages say so. These are ordinary web requests: the catalog, and any such host,
sees your IP address, the page or file asked for, and the name and version of
the networking library the app uses (OkHttp). The app keeps no cookies from a
catalog and sends it no identifier, and nothing about your library, your
reading position, your highlights or your Storyteller server. If a catalog asks
for a sign-in, the username and password you type are sent only after you press
the button, only in answer to the catalog's own request for them, and only to
the address the form shows when you press it: never to another host, including
one that address later redirects to. The app tries HTTPS first. If you type an
`http://` address, or a bare address that answers only over HTTP, that traffic
is unencrypted, a password included; the form warns you and the button names
the address before anything is sent. What a catalog logs or retains is
determined by its operator. The developer receives nothing.

**5. A link in a book, only when you tap it (from version 1.13.0).** Tapping a
web link in a book opens its address in your browser, or in an app on your phone
that handles that site. An email link opens your mail app with the address
filled in. The app itself fetches nothing: the site sees what any website sees
of a visit from your browser, and its own policy governs that. Footnotes, and
links from one part of a book to another, are read from the book on your phone.
You can turn links off in Settings › Reading.

**6. A word you look up, only if you hand it to another app (from version
1.13.0).** Look Up shows definitions from an English dictionary inside the app,
and sends nothing; the words you look up are not kept. If you tap "Open in
another app", the word or short phrase goes to the app that opens, which may use
the internet; that app's own policy governs what it does with it. To know
whether to show that button, the app asks Android whether any app on your phone
takes a word to look up. The answer is not kept or sent. You can turn Look Up
off in Settings › Reading.

**If you choose to share a diagnostics log**, the export goes wherever *you* send
it — mail, messages, a file. Credentials are redacted before they are written, but
the log does describe your activity in the app and may contain your server's
address, book titles, and your phone's maker and model. Read it before sending
it to anyone, including the developer.

## Third parties

Google Play's policy requires that any third party receiving user data offer
equivalent protection. **The only third party that receives anything from this
app on its own account is Google, and only the ML Kit diagnostics described
above, once you turn on "Ask AI about your books".** Google's own privacy policy
governs them. The others are yours to make: a question you choose to send to an AI
provider with your own key or sign-in, which goes to your own account with them
under their terms, or to an OpenAI-compatible server you configured, which goes
there under its operator's terms; the search model's download, which you start
by tapping Download or, from version 1.12.1, by connecting or switching on an AI
account; the requests you make of a catalog you added; a web link you tap in a
book; and a word you hand to another app. For completeness:

- **AndroidX, OkHttp, LiteRT-LM and LiteRT** — libraries that run on your
  device. OkHttp talks only to your server, to an AI provider you added your
  own key for or signed in to, to an AI server you configured, to GitHub for the search model's one
  download where Google Play does not deliver it, and to a catalog you added;
  the others send nothing.
- **A catalog you add, and any host its pages point to for a cover or a book** —
  receives the requests described above because you directed the app to it.
- **Anthropic and OpenAI** — receive nothing unless you add your own key, or
  sign in with ChatGPT, and send a question to them, as described above.
  Signing in with ChatGPT is itself a request to OpenAI. Their own privacy
  policies ([Anthropic](https://www.anthropic.com/legal/privacy),
  [OpenAI](https://openai.com/policies/privacy-policy/)) govern what they
  receive.
- **An OpenAI-compatible AI server you configure** (from version 1.12.0) —
  receives nothing unless you enter its address and send a question to it, as
  described above; connecting it asks it for its list of models. What it does
  with what it receives is governed by whoever operates it, which may be you,
  on your own computer, or a hosted service such as OpenRouter.
- **GitHub** — serves the optional search model's file when it is downloaded
  and Google Play does not deliver it, and receives nothing about you, your
  books or your questions beyond that download request.
- **Google** — distributes the app, delivers the optional search model's file
  through Google Play where it can, when it is downloaded, and provides
  the Keystore, the backup service, the launcher's shortcuts, the widget
  system, Android Auto, on-device speech recognition, and ML Kit with the
  on-device model. Governed by Google's own privacy policy.
- **Your server operator** — receives the data described above because you
  directed the app to talk to them. If that is you, you are your own operator.
- **The Storyteller project** — publishes the server software under the MIT
  licence. It is a separate project. Installing or running it is not this app's
  doing, and the Storyteller project receives nothing from this app.

No data is sold or shared for advertising or any other purpose. Issa Reader does
not engage in "sharing" or "sale" as those terms are defined by the California
Consumer Privacy Act, and does not track users across apps or websites.

## Retention and deletion

**By the developer:** nothing is retained, because nothing is received. There is
no database to delete you from and no request to make.

**On your device:** everything listed above is retained until you remove it. You
can:

- sign out in **Settings**, which discards the stored token and, at your option,
  the books you have downloaded;
- turn sync history off, or clear it, in **Settings › Sync history**;
- delete individual downloads under **Downloads & storage**;
- remove a book you added from your files or downloaded from a catalog under
  **On this phone**;
- remove a catalog in the same place, which deletes its saved address, username
  and password; books you downloaded from it stay until you remove them;
- remove an AI key you added, or sign out of ChatGPT, under **Settings ›
  Ask AI**; signing out of ChatGPT also asks OpenAI to revoke the tokens it
  issued;
- remove the optional search model under **Settings › Ask AI**
  ("Remove" on its row), which deletes its file from your device;
- uninstall the app, which removes all of its storage — token, cache, downloads,
  preferences, widget snapshot and log;
- the diagnostics log discards itself after six hours regardless.

**At Google:** what Google keeps of the ML Kit diagnostics is governed by its
own privacy policy. The developer holds none of them and cannot delete them;
turning "Ask AI about your books" off stops any more being sent.

**At an AI provider you added a key for, or signed in to:** what it keeps of the
questions you sent it is governed by its own policy and your account with it;
the developer holds none of it. Removing the key, or signing out of ChatGPT,
stops any more being sent.

**At Google Play or GitHub:** what each keeps of the search model's download
is governed by its own policy; the developer holds none of it. Nothing more is
sent to either once the model is on your device.

**At a catalog you added:** what it keeps of the requests you made of it is
governed by its operator; the developer holds none of it. Removing the catalog
stops any more being sent.

**On your server:** deleting your account or your data there is a matter for its
operator and for Storyteller's own controls. The developer of Issa Reader cannot
reach it.

**Withdrawing consent** is therefore simply turning Ask off, removing an AI key,
signing out of ChatGPT, removing a catalog, signing out or uninstalling the
app; there is no separate consent held by the developer to withdraw.

## Your rights under GDPR, UK GDPR and CCPA

If you are in the European Economic Area, the United Kingdom, California or a
jurisdiction with comparable law, you have rights of access, correction, erasure,
portability and objection over personal data held about you.

The developer of Issa Reader is **not a data controller or data processor of any
personal data** in connection with this app, holding none. Those rights are
therefore exercised against the operator of the Storyteller server you use — which
is very often yourself. If somebody else runs your server, direct your request to
them. For a catalog you added, the same goes for whoever runs it. For the ML
Kit diagnostics, Google is the controller, and requests go to Google.

## Children

Issa Reader is not directed at children and knowingly collects no information
from anyone, of any age. It contains no advertising, no in-app purchases, no
social features and no messaging. The books shown are whatever the server or
catalog you connect to provides, or you add from your own files; the app itself
supplies none.

## Security

Your sign-in token, any AI key or ChatGPT sign-in you add, and any catalog
password are encrypted with keys held in the Android Keystore rather than kept
in ordinary app storage. Requests to Anthropic, to OpenAI, to OpenAI's sign-in and to GitHub
use HTTPS only, and trust only the certificate authorities Android ships with;
the search model's file is also checked against a fixed size and SHA-256
before it is used, whether Google Play delivered it or the app downloaded it.
Network requests to your server, or to an AI server you configured, use HTTPS
wherever the server offers it; if you deliberately enter an `http://` address
for a server on your own network, the app honours that choice (warning you
first, for an AI server that is not this device itself), and that traffic is
unencrypted. The same holds for a catalog, where the app also warns you
before a password would travel unencrypted. Data on your device is protected by
your screen lock and
Android's file-based encryption.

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
