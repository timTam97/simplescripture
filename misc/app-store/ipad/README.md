# SimpleScripture iPad screenshots

Seven English App Store marketing screenshots matching the current iPhone set,
with native iPad app captures and a layout composed for the wider display.

## Upload files

Upload the seven numbered PNGs from [2064x2752](2064x2752/) to the
**iPad 13-inch display** slot in App Store Connect, in filename order.

| File | Caption | Feature |
| --- | --- | --- |
| `01-reading.png` | SimpleScripture / A simple Bible reader | KJV reading |
| `02-interlinear.png` | Interlinear Greek / and Hebrew | John 3:16 with its Greek words |
| `03-search.png` | Search the Bible, with / Greek and Hebrew too | Bible search |
| `04-commentary.png` | MHCC Commentary / Included | Matthew Henry's Concise Commentary |
| `05-word-study.png` | Strong's Concordance / Word by Word | Strong's word study |
| `06-dictionary.png` | Greek and Hebrew / Dictionary | The page of ἀγάπη (G26) beside the Greek list |
| `07-library.png` | A library for your / deeper study | Bookmarks, history and dictionary |

Each upload file is a **2064 × 2752 portrait, opaque, 8-bit RGB PNG** with an
embedded sRGB colour profile. This is an accepted size for the required iPad
13-inch group. App Store Connect can scale this set for smaller iPad groups
when the interface is consistent across sizes.

[Preview all seven images](preview-2064x2752.png).
The preview, source captures and manifest are working files; upload only the
seven numbered images in the size folder.

## Artwork and editing

The design uses the same book-cover green (`#173F35`), off-white headlines
(`#FAFCF8`), muted green screen edge (`#8DAB99`) and San Francisco semibold
type as [the iPhone set](../iphone/README.md). The captions retain its current
wording and order. The screen proportions, corner radius, headline size and
spacing are adapted to iPad.

Each composition preserves the full captured app screen at its original
aspect ratio, downscaled to 1686 × 2248 pixels. A subtle edge, shadow and
rounded presentation mask surround it. Headlines sit above the app. The
renderer does not redraw app text or controls.

- [copy.json](copy.json) contains editable captions and ordering.
- [generate.py](generate.py) contains the iPad layout and export validation.
  It imports shared colour, font and image helpers from the adjacent
  [iPhone generator](../iphone/generate.py).
- [sources](sources/) contains the original native iPad captures.
- [capture-metadata.json](sources/capture-metadata.json) records the device,
  app build, capture settings, source hashes and observations.
- [manifest.json](manifest.json) records each export's dimensions, hashes,
  source and layout bounds.

To regenerate on macOS with Pillow installed:

```sh
python3 misc/app-store/ipad/generate.py
```

Use `--output /path/to/directory` for an alternate output location.
The generator requires native 2064 × 2752 sources and verifies output
dimensions, RGB mode, embedded sRGB profile and absence of transparency.
The macOS San Francisco font is used locally; its font file is not
redistributed.

## Capture notes

The sources were captured on 30 December 2026 on an iPad Pro 13-inch (M5)
simulator running iPadOS 27.3, from app 1.2.0 (build 20), in portrait and light
appearance, with the status bar set to 09:41 and full Wi-Fi and battery. The
reading view and the dictionary use Georgia at 24 points, the interlinear view 28,
and commentary and word study 32. Search and Library use the system's type.

At 24 points the commentary shows a raw reference marker, `#1Jo 5:20|`, in its
second entry. At 32 that entry is below the screen.

## Apple guidance

Screenshot specifications checked 30 December 2026, the others 6 November 2026:

- [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications):
  2064 × 2752 is accepted for the required iPad 13-inch display group;
  images cannot contain alpha channels or transparency.
- [App Store asset best practices](https://developer.apple.com/app-store/asset-best-practices/):
  showcase real app use with concise captions and a consistent presentation.
- [Manage your App Store assets](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-your-app-store-assets):
  manage placement and ordering in App Store Connect and preview before publishing.
