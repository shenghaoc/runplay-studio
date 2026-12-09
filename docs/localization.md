# Localisation

RunPlay Studio ships in English (the development language), Simplified Chinese
(`zh-Hans`, mainland conventions) and Traditional Chinese (`zh-Hant`, Taiwan
conventions). This page is the reference for how strings, formats, and exports
are localised. `scripts/check-localization.sh`, the tests listed below, and CI
are the executable truth.

## Where strings live

Each Swift module owns one String Catalog. The Core and Platform catalogs
compile into their package resource bundles. Studio is the app target of
`RunPlayStudio.xcodeproj`, so its catalog compiles into the app's main bundle:

| Module | Catalog | Helper for strings built in Swift |
|---|---|---|
| RunPlayCore | `RunPlayCore/Localization/Localizable.xcstrings` | `coreLocalized("…")` |
| RunPlayPlatform | `RunPlayPlatform/Localization/Localizable.xcstrings` | `platformLocalized("…")` |
| RunPlayStudio | `RunPlayStudio/Localization/Localizable.xcstrings` | `studioLocalized("…")` |

- The helpers take a `String.LocalizationValue` whose English text is the key.
  Each helper reads its module's own tables. `coreLocalized` and
  `platformLocalized` read their package bundle, never the host's main bundle.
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
- Core's catalog is a macOS-only resource. Linux has no `xcstringstool`, so on
  Linux the catalog sits outside the target, `coreLocalized` returns the English
  key, and no resource bundle is built. Count-bearing keys therefore read in
  their plural English form on Linux ("1 runs"). Tests that assert a singular
  form say so and stay platform-neutral.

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
  not altitude), `comparison.column.selected_run`, and the `route_group.*` keys.

- A label, tooltip, error or report line built as a plain `String` and shown
  through `Text(variable)` is never extracted, so the catalog check cannot see
  it and the app ships it in English. Wrap every such literal in the module
  helper. Alternatively, give the parameter a `String.LocalizationValue` or
  `LocalizedStringKey` type, so a literal cannot be passed as a plain `String`
  (`CommandDefinition` takes its titles that way).
  `PlainStringUserFacingTextTests` reads Studio's and Platform's sources. It
  fails on a literal that reads like prose (two or more words, or a
  capitalised word passed to a call), unless the literal sits inside something
  that localises it. A string no user reads (a
  diagnostic, a file name, a persisted raw value) gets `// l10n-exempt: <why>`
  on its line.
- Size layouts to the translated text, not to a width picked for English. A
  `Table` keeps the column widths it is given at first layout. For example, a
  column that fitted "Sep 28" clipped "2026年6月25日 下午3:49". Measure the headers
  and values that the column will draw (`TextMeasure`; `SplitTableColumnWidths`
  for the Splits table, `WorkoutLibraryView.dateColumnWidth` for All Runs,
  `SplitComparisonTableView.columnWidths` for the Compare tables). Alternatively,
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
- **Names and marks.** RunPlay Studio, Strava, Garmin, file formats, DEM,
  TRIMP, and the map and video marker letters S, F, P, and C.

## Formats

- **Numbers and units:** `DisplayFormatter` formats display values with
  Foundation measurement and number styles in the current (or a pinned) locale.
  For example, "5.00 km" is "5.00公里" in Simplified Chinese and "5,00 km" in
  German. Metres are 米 in zh-Hans and 公尺 in zh-Hant (Taiwan). Pace is the
  locale-neutral M:SS plus `perKilometerSuffix()` ("5:30 /公里"). Foundation
  does not model beats and steps per minute, so they come from Core's catalog
  (次/分, 步/分). Values round half away from zero ("10.05 km" shows "10.1 km"). On Linux the formatters keep
  their fixed English output.
- **Dates and times:** dates use `DateFormatter` styles or templates, never fixed
  patterns. The locale therefore orders the fields. The time of day follows the
  locale's and the user's 12/24-hour setting ("14:30" in zh_CN, "下午2:30" in
  zh_TW unless 24-hour time is on). Trends period labels use the `yMMMd`,
  `yMMM`, and `y` templates. Persisted or machine names keep fixed ISO-style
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
- **MP4 replay HUD:** `VideoHUDText` tags every string with the export's
  language (`kCTLanguageAttributeName`, the CoreText equivalent). It measures
  label columns with the real font instead of fixed Latin widths. It ends
  overlong lines with an ellipsis instead of clipping mid-glyph.

## App bundle and language selection

The app's `RunPlayStudio/Info.plist` declares `CFBundleLocalizations` (`en`,
`zh-Hans`, `zh-Hant`). Xcode builds the app with Studio's compiled tables in
`Contents/Resources/<language>.lproj` and embeds the Core and Platform package
resource bundles. Module bundles follow the main bundle's language. To run
in Chinese, build and run the app from `RunPlayStudio.xcodeproj` (⌘R in
Xcode, or `./scripts/build-app.sh --open`). Then set the language per app in System
Settings → General → Language & Region → Applications. Alternatively, build
the app with `./scripts/build-app.sh`, which writes `build/RunPlayStudio.app`.
Then launch it once with a launch argument and a throwaway library:

```bash
RUNPLAY_LIBRARY_ROOT=/tmp/runplay-zh build/RunPlayStudio.app/Contents/MacOS/RunPlayStudio -AppleLanguages '(zh-Hans)' -AppleLocale zh_CN
```

Repeat with `-AppleLanguages '(zh-Hant)' -AppleLocale zh_TW` for Traditional
Chinese.

## Checking catalogs

```bash
./scripts/check-localization.sh            # check: fails on any problem
./scripts/check-localization.sh --update   # sync: add new keys, drop stale ones
```

The script builds the package's product targets (Core and Platform) with
`-emit-localized-strings`. It builds the app (Studio) with `xcodebuild`, whose
project sets `SWIFT_EMIT_LOC_STRINGS = YES`. Each build uses its own scratch
path (`.build-localization`, the Xcode derived data under
`.build-localization/xcode`). The script syncs a copy of each catalog with
`xcrun xcstringstool sync` (the same merge Xcode performs). It fails on these
problems:

- keys missing from a catalog
- stale keys no longer in source
- live keys without a translated `zh-Hans` and `zh-Hant` value whose format
  specifiers match the English

CI runs the script on every macOS pull-request run (and so in the nightly's PR
lane). In CI the script does not build again. The
package `swift build` passes `-emit-localized-strings`, and the app's
`xcodebuild build-for-testing` writes Studio's `.stringsdata` under its derived
data. The check reads both with
`--skip-build --scratch-path .build --stringsdata-dir <dir> --xcode-derived-data .build/xcode`.

To change a string: edit the code, run `--update`, translate the new keys in
Xcode's String Catalog editor (or the JSON), and rerun the check.

The catalogs are committed in the form that the Xcode IDE writes, so a build
in Xcode (⌘R) leaves a clean checkout clean. `--update` writes the same form:
top-level keys in Foundation's `localizedStandardCompare` order (through
`scripts/lib/xcstrings-key-order.swift`), nested keys in code-point order, no
`"extractionState" : "extracted_with_value"`, and no newline at the end of the
file. The check does not read `extractionState` from the committed catalogs. It
reads only the `stale` marks that `xcstringstool sync` writes into its own
temporary copy.

## Tests

- `CatalogResolutionTests` (Core, Platform, Studio): every catalog key resolves
  in English, Simplified, and Traditional Chinese through the compiled tables,
  and plural variants pick the right form.
- `ExportSummaryCardLocalizationTests`: summary-card snapshots in en, zh-Hans,
  and zh-Hant from a synthetic run, plus structural checks (no untranslated
  words, the locale's clock) and a typesetting check. The typesetting check
  verifies that the card renders byte-identically whatever typesetting
  language surrounds it, so Traditional text keeps Traditional glyph shapes.
  Snapshots catch a card in the wrong language or script. A difference in
  glyph shapes alone stays under the snapshot tolerance. References live in
  `RunPlayStudio/Tests/Snapshots/`. After an intended visual change, rerun with
  `RUNPLAY_RECORD_SNAPSHOTS=1` and review the PNGs before you commit them. A
  failing snapshot writes its actual render and a diff image to
  `RUNPLAY_SNAPSHOT_FAILURES_DIR` (default: a folder in the temporary
  directory). CI uploads them as a `snapshot-failures-*` artifact.
- `PlainStringUserFacingTextTests`: no plain-String user-facing text in Studio
  or Platform sources (see "Writing a localisable string"). It also tests its
  own scanner, so it cannot pass by matching nothing.
- `HealthAndLayoutLocalizationTests`: the Apple Health sentences and their
  plural forms, formatter-based durations, the elevation axis unit, and the
  Splits table and All Runs Date column fitting every language.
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
| Training load / Fitness / Fatigue / Form | 训练负荷 / 体能 / 疲劳 / 状态 | 訓練負荷 / 體能 / 疲勞 / 狀態 |
| Import / Export | 导入 / 导出 | 匯入 / 匯出 |
