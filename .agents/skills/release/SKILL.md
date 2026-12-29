---
name: release
description: How a release of Issa Reader is built, reviewed, tested, uploaded and submitted. Holds the order of work and the release rule, the test run against both Storyteller generations that every release must pass. Use for any release work, such as cutting a release branch, a TestFlight or Google Play upload, an App Review submission, or merging a release into main. For the maintainer only.
---

# Releasing Issa Reader

A release is the maintainer's. Nothing here applies to a contributor's pull
request.

Three files hold it:

- This file is the order of work.
- `rule.md`, beside this file, is the release rule: which servers, which
  suites, which live checks and which UI tests, on the Apple platforms and on
  Android. Read all of it at the start of every release. Do not work from
  memory of it.
- `docs/RELEASE.md` is the mechanics: credentials, signing, build numbers,
  uploading, tags and the Play Console.

## Before starting

- Plan first and ask every question while planning. A release run is long and
  is usually left to finish unattended.
- The brief says how far this release goes: on Apple's side TestFlight's
  internal testers, external testers, or App Review; on Google's the internal
  track, the closed track, or production. Stop where it says.
- Each step that leaves this machine needs the maintainer's word, in the brief
  or at the time: an upload, a submission, a push, a merge into `main`, a tag.
  Word given for one release does not carry to the next.
- The brief may put part of the rule off. Whatever was put off is named in the
  report, and is run before that version goes to App Review.
- After a small fix to a candidate, the maintainer says which tests to run
  again. What passed on an earlier candidate of the same version then counts,
  and the report names each part and the build it passed on.
- The UI sweep is not part of a release. It is run when the maintainer asks for
  it (`.agents/skills/ui-sweep/SKILL.md`). Do not start one here.

## The order

1. **Branch.** `release/<version>`, cut from `main`.
2. **Packages.** Bring third-party packages up to date on both sides:
   `Package.swift` and `Package.resolved`, and
   `Android/gradle/libs.versions.toml`.
3. **Contributors' work.** Merge each pull request the brief names into the
   release branch with `--no-ff`, so GitHub records it as merged. Finish what
   it left undone for the other platforms.
4. **The changes**, on every platform they apply to.
5. **Review, before any testing.** A full code review of everything the
   release changes (in Claude Code, `/code-review xhigh`). Fix the real bugs:
   wrong behaviour, a crash, lost data, a race, an older server broken, a fix
   that nothing calls. List the trivial and presentational findings in the
   report and leave them.
6. **Test.** Run `rule.md`, all of it, against both servers. Its summary files
   are the record.
7. **Upload.** `scripts/release.sh` sends iOS, tvOS and macOS to App Store
   Connect. The commit a build is archived from is named "Version <version>
   (<build>)", and an upload uses its build number up for good. On Android,
   `scripts/android-release.sh` builds the bundle and `scripts/android-play.py`
   uploads it, to the internal track first and promoted from there.
8. **App Review.** In this order:
   - If `PRIVACY.md` or `PRIVACY-ANDROID.md` changed, merge the release into
     `main` first. The stores' privacy links point at `main`.
   - Submit to App Review. At the same time, promote the Android build from
     the internal track to production and to the closed and open testing
     tracks (`docs/RELEASE.md`, "Android").
   - Tag the build `v<version>-<build>` and push the tag (`docs/RELEASE.md`,
     "Release tags").
   - Start the review server, and only now. It stays up until Apple and Google
     have both finished reviewing, then it is paused.
9. **Into `main`.** A pull request titled "Ship <version> (<build>)". `main`
   takes changes only that way, and every review thread on it must be resolved
   before it will merge. Read the commits for private details before anything
   is pushed. Merging deletes the release branch on GitHub, which is expected.
10. **Report.** What went where, by version, build and track. Which parts of
    the rule ran, against which server, with the path of each record. What was
    put off. The review findings left alone. What still needs the maintainer's
    hands, such as the checks on a wrist.

## The review server

The server that Apple's and Google's reviewers sign into stays on Storyteller 2
(`web-v2.14.21`). Do not upgrade it to 3.x. Its address, credentials and
tooling are kept outside this repository and stay there.
