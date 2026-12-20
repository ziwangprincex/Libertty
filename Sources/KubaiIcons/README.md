# KubaiIcons (line style)

The line-style icons of [Kubai Icons](https://icons.kubai.design/), drawn and animated
natively in SwiftUI. Libertty hosts them where AppKit draws icons (`Design/LineIcons.swift`).

Kubai Icons is © Kubai087 and the Kubai Icons contributors, MIT licensed: see `LICENSE`
in this folder. The icons are data, not code Libertty wrote.

## What is here

From [kubai-icons-swift](https://github.com/kubai087/kubai-icons-swift) 0.21.1
(commit `0aae1c53de7a074e0bda7401dd41c107a4f90ddc`), the files the line style needs:

| File | Upstream file | Changes |
|---|---|---|
| `KubaiLineIcon.swift` | `Sources/KubaiIcons/KubaiLineIcon.swift` | the four `@State` properties are `@ViewState`; the `#Preview` block is gone |
| `Names.swift` | `Sources/KubaiIcons/Names.swift`, lines 3923–5367 | only `KubaiLineName` and `KubaiIcons.version` are kept |
| `LineModel.swift` `LineMotion.swift` `LineScene.swift` `LineRenderer.swift` `SVGPath.swift` | same names | none |
| `Resources.swift` | same name | the data file is looked for beside the sources (`Resources/kubai-icons`) as well as in the app bundle |
| `Catalog.swift` | — | Libertty's own, in place of the catalogue in `LineModel.swift`: the data file is decoded once, into its icons by name (see below) |
| `Support.swift` | parts of `KubaiDuotoneIcon.swift` and `KubaiIcon.swift` | the shared pieces the line style uses, gathered in one file: `Color.init(hex:)`, `KubaiBadgeColor`, `PointerHover`, `IconAccessibility` |
| `ViewState.swift` | — | Libertty's own |
| `LICENSE` | `LICENSE` | none |

The icon data is `Resources/kubai-icons/line.json.deflate` (upstream
`Sources/KubaiIcons/Resources/line.json.deflate`, unchanged): 1438 icons, raw DEFLATE.

The layered and two-tone styles are not here, and neither is the layered style's
JavaScriptCore motion engine.

## The catalogue

Upstream decodes all 1438 icons when the first icon is drawn: about half a second, and
about 47 MB kept. `Catalog.swift` does the same, done off the main thread by
`KubaiIcons.prepare()`. (0.7.16 tried to keep only an index of byte ranges into the
inflated JSON, decoding one icon when first drawn. On macOS 27 every lookup through
that index came back nil and no Kubai icon was drawn, while the data and the same scan
run again in the process were fine; so the index is gone.)

## Why it is vendored

The package depends on the SwiftUI macros `@State` and `#Preview`, whose compiler plugin
ships with Xcode only. Libertty builds with the Command Line Tools, where the plugin is
absent and the package does not compile (the same reason `SettingsPages.swift` declares
`ViewState`). `ViewState.swift` is that workaround: `@ViewState` is the `State` property
wrapper, spelled without the macro. With a full Xcode, the package can be depended on
directly instead.

## Updating

1. Take the files above from the new release; keep this table truthful.
2. Keep the `@ViewState` edit and drop the `#Preview` block.
3. Replace `Resources/kubai-icons/line.json.deflate`.
4. `swift build && swift test`.
