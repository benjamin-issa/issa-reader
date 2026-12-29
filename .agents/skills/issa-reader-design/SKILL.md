---
name: issa-reader-design
description: How Issa Reader looks, feels and behaves. Use when adding or changing any screen, control, menu, setting, widget, icon, colour, font or wording a reader sees, on any platform (iPhone, iPad, Mac, Apple TV, Apple Watch, CarPlay, Android, Android Auto), and when reviewing a pull request that changes what a reader sees.
---

# Issa Reader's design

The app should feel like a book that happens to be on a screen: warm paper,
dark ink, one tangerine accent, serif titles, and controls that leave when the
reading starts. It is not stock system grey, and on Android it is not
Material's dynamic colour.

## The values are in the code

Read them there. Do not copy them into a view.

- **Colours**: `Packages/IssaUI/Sources/IssaUI/Palette.swift` and
  `Android/ui/src/main/kotlin/com/benjaminissa/issareader/ui/Palette.kt`.
- **Type, spacing and corners**: `Typography` and `Metrics`, in
  `Typography.swift` and `Typography.kt` beside the palettes.
- **Fonts**: `Packages/IssaUI/Sources/IssaUI/Resources/Fonts/`. Android builds
  its font resources from the same files.
- **Icons**: SF Symbols on Apple platforms. On Android, `Symbols.kt` names each
  icon after its SF Symbol. It is generated from `Android/ui/symbols.json` by
  `Tools/scripts/make-material-symbols.py`: edit the mapping, not the file.

How they are used:

- No literal colour, font size, spacing or corner radius in a view. If the
  token you need does not exist, add it to both palettes as a light and dark
  pair.
- The app follows the system's light and dark. The four page themes (paper,
  sepia, night, slate) do not: the page's colour is the reader's own choice.
- `tangerine` is for fills and switches. It is 2.7:1 on the paper and is never
  text. A link or a text button is `tangerineText` (`accentText` on Android).
  A primary button is `tangerineButton` under a white label.
- Text holds 4.5:1 against what it is drawn on. `inkTertiary` is 3.2:1 and is
  not for a sentence: use `inkSecondary` or `inkCaption`.
- Newsreader sets titles and Public Sans sets the interface. Use the named
  styles (`Typography.title`, `Typography.body`), not sizes. They follow the
  reader's text size, and on Apple TV the ramp is doubled, with a floor of 23
  points. Literata is the default face for a book's text.

Comments in the code cite "the design canvas", `SPEC` and `COPY.md`. Those are
the designer's packages, kept outside this repository. The code and its tests
are the record of them.

## Rules

1. **The page is the product.** A tap on the page hides every control at
   once, the progress figure included, and a tap brings them back over the
   text. Nothing that appears, turns or folds moves a line of the page.
2. **The platform's own control for the job.** A switch turns something on or
   off. A button starts something. Check Apple's Human Interface Guidelines or
   Material before inventing a control, and say in the pull request what you
   checked. CarPlay and Android Auto are drawn by the car from the system's
   templates: there is nothing to style, only what to list and in what order.
3. **Menus.** A menu has two rows or more. On iOS 27 a menu of one row opens
   as a see-through pill lying over the bar, so a lone item becomes its own
   button (`ReaderOverflow`). On the Mac a menu's label is plain text, a label
   or an image, with no capsule or chevron of its own, because macOS draws
   both. Mac changes go inside `#if os(macOS)` and leave the iOS branch as it
   was.
4. **Android is a port, not a second design.** The same screens, type, colours
   and covers, with the system's own controls in Material 3 and the app's
   palette. Anything new must work in E-Ink mode: ask `Palette.isEInk`, use
   `PaperMenu`, `PaperSheet`, `PaperAlertDialog`, `PaperSwitch` and
   `WaitingIndicator` in place of Material's, show state by shape and
   position and never by colour alone, and draw nothing translucent.
5. **Defaults.** A new option is welcome. What most readers want is on, with a
   switch in Settings. What few want sits behind the "•••" menu or under
   Advanced in Settings. Changing what a reader gets who touches nothing is
   the maintainer's decision.
6. **Words.** Short and friendly, in the reader's vocabulary. Name a thing by
   what the reader sees. Cut any sentence that says what the next screen will
   show anyway. For anything about data or AI, use the `privacy-wording`
   skill.
7. **Icons before paragraphs.** Where a screen explains how something works,
   use an icon row or a band. Keep paragraphs out of settings screens.
8. **Every size.** Check the smallest phone and the largest, an iPad or a
   foldable if the screen reaches one, light and dark, and the largest text
   size. Use `Metrics.screenMargin` and no fixed widths. Most of this app's
   layout bugs were one bug: a subview with a minimum width wider than its
   container, or a margin that drifted from the token.

## Checking it

- Screenshots in the pull request: light and dark, the smallest phone and the
  largest, and every other platform the change reaches.
- `swift test --filter IssaUITests` and `cd Android && ./gradlew :ui:test`
  check the tokens.
- Colour is checked by eye or by pixel. The accessibility tree cannot see it.
- `scripts/android-layout-sweep.sh` draws the main Android screens at six
  widths, light, dark and E-Ink, with no device or server. Read the sheets in
  `docs/screenshots/android-sweep/_sheets` by eye.
- `scripts/layout-sweep.sh` does the same on iPhone simulators. The whole sweep
  takes hours and is run only when the maintainer asks (the `ui-sweep` skill).
  `--devices 402` runs one width.
- `scripts/mac-controls-check.sh` checks the Mac's menus against rule 3, with
  the Mac app open.
