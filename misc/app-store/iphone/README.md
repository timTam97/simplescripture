# SimpleScripture iPhone screenshots

Seven English App Store marketing screenshots. The repository README's
pictures are the same captures, made smaller.

## Upload files

Upload the seven numbered PNGs from each folder to its matching device-size slot,
in filename order:

| Folder | Portrait dimensions | App Store Connect device group |
| --- | --- | --- |
| [1206x2622](1206x2622/) | 1206 × 2622 | iPhone with Dynamic Island (medium display) |
| [1320x2868](1320x2868/) | 1320 × 2868 | iPhone with Dynamic Island (large display) |

Both sets are opaque, 8-bit RGB PNGs with an embedded sRGB colour profile.
The medium-display set covers Apple's currently required iPhone screenshot
group. The large-display set provides the corresponding larger presentation.
The seven files in each folder are the same sequence, composed for that size.

1. **SimpleScripture — A simple Bible reader** — KJV reading.
2. **Interlinear Greek and Hebrew** — John 3:16 with its Greek words.
3. **Search the Bible, with Greek and Hebrew too** — Bible search.
4. **MHCC Commentary Included** — Matthew Henry's Concise Commentary.
5. **Strong's Concordance — Word by Word** — Strong's word study.
6. **Greek and Hebrew Dictionary** — the page of ἀγάπη (G26).
7. **A library for your deeper study** — bookmarks, history and dictionary.

[Preview the medium set](preview-1206x2622.png) or
[preview the large set](preview-1320x2868.png).
Preview contact sheets, source captures, and the manifest are working files;
upload only the numbered images in the size folders.

## Artwork and editing

The design keeps the green background from the app's book icon and uses
San Francisco semibold headlines for a modern Apple-style presentation.
Each image contains just its headline and a large app screen, without
additional branding, a decorative bookmark, or subtitles. The screen is about
12% larger in each dimension than the initial design. Headlines sit above
the screen so they do not cover controls, search results, or Bible text.

| Role | Colour |
| --- | --- |
| Book-cover background | `#173F35` |
| Headline | `#FAFCF8` |
| Screen edge | `#8DAB99` |

- [copy.json](copy.json) contains the editable captions and ordering.
- [generate.py](generate.py) contains the layout, typography and colours.
- [sources](sources/) contains the native app captures used in the artwork.
- [capture-metadata.json](sources/capture-metadata.json) records the device,
  app build, capture settings, source hashes and observations.
- [manifest.json](manifest.json) records export sizes, colour mode, file hashes,
  source hashes and layout bounds.

The sources were captured on 30 December 2026 on an iPhone 18 Pro simulator
running iOS 27.3, from app 1.2.0 (build 20) in light appearance with Georgia at
18 points. All are native 1206 × 2622 images. `sources/library-entry.png` is not
used: it is a dictionary entry as app 0.1.1 showed it.

The renderer converts the captures to sRGB, fits the complete screen at its
original aspect ratio, and adds a rounded presentation mask. It does not redraw
or alter the app's text, controls, or search results. Both export sizes render
directly from the native captures; no enlarged README thumbnails are used.

To regenerate on macOS with Pillow installed:

```sh
python3 misc/app-store/iphone/generate.py
```

The script uses the macOS-installed San Francisco system font; font
files are not redistributed. It verifies each output's dimensions, RGB mode,
ICC profile and absence of transparency. Use `--output /path/to/directory` for
an alternate output location.

## Apple guidance

Screenshot specifications checked 30 December 2026, the others 6 November 2026:

- [Screenshot specifications](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications):
  accepted dimensions above, PNG/JPEG formats, no alpha channel, and up to
  ten screenshots per device size.
- [App Store asset best practices](https://developer.apple.com/app-store/asset-best-practices/):
  show real app use, lead with core benefits, use short readable captions, and
  keep a consistent visual style.
- [Manage your App Store assets](https://developer.apple.com/help/app-store-connect/manage-app-information/manage-your-app-store-assets):
  manage screenshot placement and order through Product Page Information or
  Media Manager; use App Store Connect's preview before publishing.
