# Localisation

RunPlay Studio ships in English (the development language), Simplified Chinese
(`zh-Hans`, mainland conventions) and Traditional Chinese (`zh-Hant`, Taiwan
conventions). This page is the reference for how strings, formats, and exports
are localised. The tests listed below and CI are the executable truth.

## Where strings live

Each module with its own strings owns one String Catalog. The Core catalog compiles into
Core's package resource bundle; it also holds the strings of the importer and
service sources that the plain-string scan reads. Studio is the app target of
`RunPlayStudio.xcodeproj`, so its catalog compiles into the app's main bundle.
The Quick Look preview extension has its own catalog, which is empty now:

| Module | Catalog | Helper for strings built in Swift |
|---|---|---|
| RunPlayCore | `RunPlayCore/Localization/Localizable.xcstrings` | `coreLocalized("…")` |
| RunPlayStudio | `RunPlayStudio/Localization/Localizable.xcstrings` | `studioLocalized("…")` |
| RunPlayStudioQuickLook | `RunPlayStudio/QuickLookExtension/Localization/Localizable.xcstrings` | none |

- The helpers take a `String.LocalizationValue` whose English text is the key.
  Each helper reads its module's own tables. `coreLocalized` reads Core's
  package bundle, never the host's main bundle.
  `studioLocalized` reads `Bundle.main`, where the app carries Studio's tables.
  The app and its tests (hosted by the app) resolve the same tables. An
  optional `locale:` pins a language (the PNG card, the video HUD, and tests).
  It costs tens of microseconds per call, so render paths resolve once and
  reuse the text.
- SwiftUI literals (`Text("Overview")`, `Button`, `Label`, `.help`,
  `.accessibilityLabel`, `TableColumn`, `.value(…)` in Charts) are
  `LocalizedStringKey`s that SwiftUI resolves against the **main** bundle, where
  Xcode compiles Studio's catalog into `Contents/Resources/<language>.lproj`
  (see [App bundle and language selection](#app-bundle-and-language-selection)).

## Writing a localisable string

- Wrap the whole sentence in one call with interpolations, so a translator can
  reorder it. Never build a sentence from `+`-joined fragments or splice a word
  chosen in code into an English literal.
- Interpolate only `String` and integer values. A `Double` becomes `%lf` and
  prints six decimals. Format numbers and units first with `DisplayFormatter`,
  then interpolate the text.
- Counts: write the plural English form and interpolate the integer
  (`studioLocalized("\(count) runs")`). The catalog's `en` entry carries the
  singular as a plural variant. When the string has several arguments, the
  entry carries it as a substitution (`%#@runs@`). Chinese has no plural forms and translates the sentence
  once with a measure word (`%lld 次跑步`).
- Enum raw values and other persisted strings never change. When a raw value
  doubled as display text, the type has a display property (`message`,
  `displayName`) that switches over its cases.
- When one English word needs two translations, give the rarer meaning a
  semantic key with an English default and a translator comment:
  `String(localized: "compare.delta.paused_time", defaultValue: "Paused",
  bundle: .module, comment: "…")`. The module helpers cannot carry semantic
  keys, because the compiler would extract the default value as the key. These
  semantic keys are in use: `*.paused_time` (a duration, not the paused state), `*.elevation_gain` (gain,
  not altitude), and the `route_group.*` keys.

- A label, tooltip, error or report line built as a plain `String` and shown
  through `Text(variable)` is never extracted, so the catalog check cannot see
  it and the app ships it in English. Wrap every such literal in the module
  helper. Alternatively, give the parameter a `String.LocalizationValue` or
  `LocalizedStringKey` type, so a literal cannot be passed as a plain `String`
  (`CommandDefinition` takes its titles that way).
  `PlainStringUserFacingTextTests` reads Studio's sources and the Core
  sources it lists (the importers and the services). It
  fails on a literal that reads like prose (two or more words, or a
  capitalised word passed to a call), unless the literal sits inside something
  that localises it. A string no user reads (a
  diagnostic, a file name, a persisted raw value) gets `// l10n-exempt: <why>`
  on its line.
- Size layouts to the translated text, not to a width picked for English. A
  `Table` keeps the column widths it is given at first layout. For example, a
  column that fitted "Sep 28" clipped "2026年6月25日 下午3:49". Give a column
  one fixed width that fits its header and its widest value in all three
  languages (`WorkoutLibraryView.dateColumnWidth` for All Runs, the widths of
  `ComparisonTableView` for the Compare tables), and pin it with a test. The
  Splits table is the exception: no one set of widths fits its English headers
  and its Chinese values in the default window, so it measures the headers and
  values it will draw (`TextMeasure`, `SplitTableColumnWidths`). Alternatively,
  let a control take its ideal size (`.fixedSize()` on the Trends pickers). Let
  the replay dock stack when its metric tiles need the room.

## Deliberately not translated

- **Machine-readable exports.** CSV column headers, CSV section comments, CSV
  numbers (`DisplayFormatter.formatNumber`), and JSON keys and values form a
  stable schema in every language. The JSON export writes analysis warnings by
  their English raw value.
- **Persisted text.** Detected segment highlights store their English
  `canonicalTitle` and a POSIX-formatted subtitle (also the segments CSV
  "Title" column); `SegmentHighlight.displayTitle()` / `displaySubtitle()`
  rebuild the text in the app's language from the stored type, pace, and climb.
  Workout names generated at import ("Imported Run", multi-session FIT names)
  and route-group derived names are stored in the language active at import or
  derivation, like any default name the user can edit.
- **Identifiers and vocabularies.** Unit tokens (`"km"`, `"s/km"`, `"bpm"`) that
  metric code matches on (shown through `DisplayFormatter.unitSymbol(forToken:)`),
  parser vocabularies (GPX/TCX/FIT names, Strava CSV columns and activity types),
  search tokens, logs, and developer diagnostics.
- **Names and marks.** RunPlay Studio, Strava, Garmin, file formats, DEM, and
  the map and video marker letters S, F, P, and C.

## Formats

- **Numbers and units:** `DisplayFormatter` formats display values with
  Foundation measurement and number styles in the current (or a pinned) locale.
  For example, "5.00 km" is "5.00公里" in Simplified Chinese and "5,00 km" in
  German. Metres are 米 in zh-Hans and 公尺 in zh-Hant (Taiwan). Pace is the
  locale-neutral M:SS plus `perKilometerSuffix()` ("5:30 /公里"). Foundation
  does not model beats and steps per minute, so they come from Core's catalog
  (次/分, 步/分). Hours and minutes in words use Foundation's units style
  ("1 hr 12 min", "1小时12分钟"). Values round half away from zero ("10.05 km" shows "10.1 km").
- **Dates and times:** dates use `DateFormatter` styles or templates, or a
  `Date.FormatStyle`, never fixed patterns. The locale therefore orders the fields. The time of day follows the
  locale's and the user's 12/24-hour setting ("14:30" in zh_CN, "下午2:30" in
  zh_TW unless 24-hour time is on). Trends period labels are a
  `Date.FormatStyle` with the year, the abbreviated month and the day, the year
  and the abbreviated month, or the year alone. Persisted or machine names keep fixed ISO-style
  formats (export file names, FIT session candidate names).
- **Week start:** weekly Trends buckets follow `WorkoutTrendsWeekConvention`,
  read from the user's calendar — the locale's week data, or the first weekday
  chosen in System Settings. Core defaults to ISO 8601 (Monday).

## Exports

- **PNG summary card:** `ExportSummaryCardModel(…, locale:timeZone:)` and
  `ExportSummaryCardPresentation.locale` resolve every string in one language;
  `ExportSummaryCardLabels` holds the card's fixed labels. The card is typeset
  in its language (`.typesettingLanguage`). That selects the Simplified or
  Traditional Chinese font for Han characters. SwiftUI's `\.locale` alone does
  not. The split table is a `Grid` sized to its content. Tile labels scale
  down rather than truncate.
- **MP4 replay HUD:** `VideoPanelRenderer` draws the text panels as SwiftUI
  views, typeset in the export's language (`.typesettingLanguage`) like the
  card. SwiftUI sizes the label column to the text and ends an overlong line
  with an ellipsis.

## App bundle and language selection

The app's `RunPlayStudio/Info.plist` declares `CFBundleLocalizations` (`en`,
`zh-Hans`, `zh-Hant`). Xcode builds the app with Studio's compiled tables in
`Contents/Resources/<language>.lproj` and embeds the Core package
resource bundle. Module bundles follow the main bundle's language. To run
in Chinese, build and run the app from `RunPlayStudio.xcodeproj` (⌘R in
Xcode). Then set the language per app in System Settings → General → Language &
Region → Applications. Alternatively, build the app with the Release command in
[CONTRIBUTING.md](../CONTRIBUTING.md#build-and-test), then launch it once with a
launch argument and a throwaway library:

```bash
RUNPLAY_LIBRARY_ROOT=/tmp/runplay-zh build/DerivedData/Build/Products/Release/RunPlayStudio.app/Contents/MacOS/RunPlayStudio -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
```

Repeat with `-AppleLanguages '(zh-Hant)' -AppleLocale zh_TW` for Traditional
Chinese.

## Checking catalogs

Two checks read the three catalogs:

- `StringCatalogTranslationTests` reads them from the source tree. It fails when
  a live key has no translated, non-blank `zh-Hans` and `zh-Hant` value, or when
  the placeholders of a value do not match the English, plural forms included.
  It also fails when an English text is in state `new`.
- The CI step "Check String Catalog keys" compares the keys with the source. With
  `SWIFT_EMIT_LOC_STRINGS=YES` the compiler writes the strings of every module as
  `.stringsdata` files. The step merges them into a copy of each catalog with
  `xcrun xcstringstool sync`, and fails on keys that are missing or stale. It
  reads the build that the tests run from, and does not build again.

To add or remove a string:

1. Edit the code and build in Xcode (⌘B in `RunPlayStudio.xcworkspace`). Xcode
   updates all three catalogs, the one of the `RunPlayCore` package included. It
   adds the new keys and marks the removed ones `stale`. A build with
   `xcodebuild` does not change the catalogs.
2. Translate the new keys in Xcode's String Catalog editor or in the JSON, and
   delete the stale ones.
3. For a new key with several arguments, Xcode writes an English value with
   argument positions in state `new`. Read it, then change the state to
   `translated`: a `new` value is not compiled into the app.

The catalogs are committed in the form that Xcode writes, so a build in Xcode
leaves a clean checkout clean.

## Tests

- `StringCatalogTranslationTests` (all three catalogs): every live key is
  translated, as [Checking catalogs](#checking-catalogs) says.
- `CatalogResolutionTests` (Core, Studio): every catalog key resolves
  in English, Simplified, and Traditional Chinese through the compiled tables,
  and plural variants pick the right form.
- `ExportSummaryCardLocalizationTests`: summary-card snapshots in en, zh-Hans,
  and zh-Hant from a synthetic run, plus structural checks (no untranslated
  words, the locale's clock) and a typesetting check. The typesetting check
  verifies that the card renders byte-identically whatever typesetting language
  surrounds it, so Traditional text keeps Traditional glyph shapes. Snapshots
  catch a card in the wrong language or script. A difference in glyph shapes
  alone can stay under the snapshot tolerance. References live in
  `RunPlayStudio/Tests/RunPlayStudioTests/__Snapshots__/ExportSummaryCardLocalizationTests/`.
  After an intended visual change, rerun with `SNAPSHOT_TESTING_RECORD=all` and
  review the PNGs before you commit them. A failing snapshot writes its actual
  render to `SNAPSHOT_ARTIFACTS` (default: the temporary directory). CI uploads
  that folder as a `snapshot-failures-*` artifact. `xcodebuild` passes a
  variable to the test process only with a `TEST_RUNNER_` prefix, for example
  `TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all`.
- `PlainStringUserFacingTextTests`: no plain-String user-facing text in Studio
  or the Core sources it scans (see "Writing a localisable string"). It also
  tests its
  own scanner, so it cannot pass by matching nothing.
- `HealthAndLayoutLocalizationTests`: the import report sentences and their
  plural forms, the elevation axis unit, and the
  Splits table, the Compare tables and the All Runs Date column fitting every
  language.
- `VideoHUDLocalizationTests`, `LocalizedDisplayFormatterTests`,
  `SegmentHighlightLocalizationTests`, `WorkoutTrendsWeekConventionTests`.

## Terminology

| English | zh-Hans | zh-Hant |
|---|---|---|
| Pace / Active Pace | 配速 / 运动配速 | 配速 / 運動配速 |
| Heart rate | 心率 | 心率 |
| Cadence | 步频 | 步頻 |
| Elevation (altitude) / gain | 海拔 / 爬升 | 海拔 / 爬升 |
| Split / Lap | 分段 / 圈 | 分段 / 圈 |
| Segment (route stretch) | 路段 | 路段 |
| Personal record | 个人纪录 | 個人紀錄 |
| Elapsed / Active / Moving time | 总用时 / 运动时间 / 移动时间 | 總用時 / 運動時間 / 移動時間 |
| Route / Loop | 路线 / 环线 | 路線 / 環線 |
| Import / Export | 导入 / 导出 | 匯入 / 匯出 |
