# SimpleScripture iPhone Duo screenshots

Seven English App Store marketing screenshots for each of the iPhone Duo's two
displays, matching the current [iPhone](../iphone/README.md) and
[iPad](../ipad/README.md) sets with native Duo app captures.

## Upload files

Use the numbered PNGs in App Store Connect's **iPhone Duo** screenshot group.
Upload the seven images from each folder in filename order:

| Folder | Portrait dimensions | Display | Preview |
| --- | --- | --- | --- |
| [1398x2034](1398x2034/) | 1398 × 2034 | Outer display | [Preview](preview-1398x2034.png) |
| [2007x2853](2007x2853/) | 2007 × 2853 | Inner display | [Preview](preview-2007x2853.png) |

The files are opaque, 8-bit RGB PNGs with an embedded sRGB colour profile.
These are the dimensions listed in Apple's iPhone Duo screenshot
specifications, checked 30 December 2026.

| File | Caption | Feature |
| --- | --- | --- |
| `01-reading.png` | SimpleScripture / A simple Bible reader | KJV reading |
| `02-interlinear.png` | Interlinear Greek / and Hebrew | John 3:16 with its Greek words |
| `03-search.png` | Search the Bible, with / Greek and Hebrew too | Bible search |
| `04-commentary.png` | MHCC Commentary / Included | Matthew Henry's Concise Commentary |
| `05-word-study.png` | Strong's Concordance / Word by Word | Strong's word study |
| `06-dictionary.png` | Greek and Hebrew / Dictionary | The page of ἀγάπη (G26) |
| `07-library.png` | A library for your / deeper study | Bookmarks, history and dictionary |

Apple allows ten screenshots per device size and does not say whether the two
displays count as one. If App Store Connect stops at ten, leave out some of the
outer display's.

Preview contact sheets, source captures and metadata are working files.
Upload only the numbered images in the size folders.

## Artwork and editing

The design retains the book-cover green (`#173F35`), off-white headlines
(`#FAFCF8`), muted green screen edge (`#8DAB99`) and San Francisco semibold
type from the existing artwork. Headline spacing and screen placement are
adapted from the iPad composition to each Duo display.

Each image uses a native capture of its own display. The complete
screen is fitted at its original aspect ratio, with a subtle shadow, edge
and rounded presentation mask. Headlines sit above the app screen.

| Display | Presented screen size | Screen position |
| --- | --- | --- |
| Outer | 1164 × 1693 | Left 117, top 298 |
| Inner | 1662 × 2363 | Left 172, top 428 |

- [copy.json](copy.json) contains editable captions and ordering.
- [generate.py](generate.py) contains the Duo layout and export validation.
  It imports the existing iPhone generator's colour, font and image helpers.
- [sources/outer](sources/outer/) and [sources/inner](sources/inner/) contain the
  native captures of each display.
- [capture-metadata.json](sources/capture-metadata.json) records the simulator,
  app build, capture settings, source hashes and observations.
- [manifest.json](manifest.json) records output sizes, display assignments,
  source and output hashes, and layout bounds.

To regenerate on macOS with Pillow installed:

```sh
python3 misc/app-store/iphone-duo/generate.py
```

Use `--output /path/to/directory` for an alternate output location, or
`--sources /path/to/sources` for a source folder containing `outer` and `inner`
subfolders. `--display outer` or `--display inner` renders one set, and the
manifest then lists that set alone. The generator checks native source sizes, caption bounds,
output dimensions, RGB mode, embedded sRGB profile and absence of transparency.
The macOS San Francisco font is used locally; its font file is not redistributed.

## Capture notes

Captured on 30 December 2026 from app 1.2.0 (build 20), on iPhone Duo simulators
running iOS 27.3, in light appearance with the status display at 09:41. The outer
display uses Georgia at 18 points, and 16 for the interlinear view and word study.
The inner display uses 24, and 20 for the dictionary. Search and Library use the
system's type.

To capture the inner display, open the device from a UI test with
`XCUIDevice.shared.hinge?.angle = .pi`. Switching screens with
`simctl io screenConfig` or Device Hub left the inner display black and SpringBoard
crashing in November, on iOS 27.2. The app opens there in landscape;
`XCUIDevice.shared.orientation = .landscapeLeft` stands it upright. Take the picture
with `xcrun simctl io <device> screenshot --display=3`, because `XCUIScreen` gives
one a pixel short each way.

## Apple guidance

Screenshot specifications checked 30 December 2026, the others 7 November 2026:

- [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications):
  outer-display sizes are 1398 × 2034 or 2034 × 1398; inner-display sizes are
  2007 × 2853 or 2853 × 2007. PNG and JPEG are accepted; alpha channels and
  transparency are not.
- Apple states Duo screenshots become required in April 2027 for apps using
  the iOS 27.1 SDK or later. Submitting Duo screenshots adds the “Made for
  iPhone Duo” badge to the product page.
- [App Store asset best practices](https://developer.apple.com/app-store/asset-best-practices/):
  show real app use with concise captions and a consistent presentation.
- [Manage your App Store assets](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-your-app-store-assets):
  manage placement and ordering in App Store Connect and preview before publishing.
