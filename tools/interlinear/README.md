# The interlinear database

`build_interlinear.py` makes `Resources/PSInterlinear.sqlite`: for every verse of the
KJV, the Hebrew, Aramaic or Greek words behind it. Each word has a transliteration, a
short English gloss, its Strong's numbers and its parsing, and says whether it is one of
the words of Christ.

It is made from STEPBible's data, and is needed again only to change the database.

## Running it

It needs Python 3.9 or later and nothing else. Put the eight source files in one
directory, then from the root of the repository:

```
python3 -I tools/interlinear/build_interlinear.py \
    --source <directory> \
    --content Resources/PSContent.sqlite \
    --output Resources/PSInterlinear.sqlite
```

It takes about 15 seconds. Every run gives the same file, byte for byte (another version
of SQLite or zlib may pack the same content differently). The new file takes the old one's
place in one step. It stops, and writes nothing, if a source file is not the one it was
written for (it checks each SHA-256), `PSContent.sqlite` is of another schema version or
lacks a lexicon, a verse of the KJV would have no words, a parsing code is not in
STEPBible's tables, a field would be empty or hold a separator, or a line of the
correction tables does not fit the source or changes nothing.

`PSContent.sqlite` is only read: for the KJV's list of verses, the Strong's numbers it
gives each word, the words it has in red, and the numbers the app's lexicons have.

## The source

[STEPBible-Data](https://github.com/STEPBible/STEPBible-Data), revision
`5de0a47f35f0fc13dfe1430d104e5db8a4285f9c`. Do not add the files to this repository:
STEPBible asks that they be posted nowhere else.

The Hebrew Old Testament (TAHOT):

- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAHOT%20Gen-Deu%20-%20Translators%20Amalgamated%20Hebrew%20OT%20-%20STEPBible.org%20CC%20BY.txt>
- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAHOT%20Jos-Est%20-%20Translators%20Amalgamated%20Hebrew%20OT%20-%20STEPBible.org%20CC%20BY.txt>
- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAHOT%20Job-Sng%20-%20Translators%20Amalgamated%20Hebrew%20OT%20-%20STEPBible.org%20CC%20BY.txt>
- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAHOT%20Isa-Mal%20-%20Translators%20Amalgamated%20Hebrew%20OT%20-%20STEPBible.org%20CC%20BY.txt>

The Greek New Testament (TAGNT):

- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAGNT%20Mat-Jhn%20-%20Translators%20Amalgamated%20Greek%20NT%20-%20STEPBible.org%20CC-BY.txt>
- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Translators%20Amalgamated%20OT+NT/TAGNT%20Act-Rev%20-%20Translators%20Amalgamated%20Greek%20NT%20-%20STEPBible.org%20CC-BY.txt>

The parsing codes (TEHMC, TEGMC):

- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Morphology%20codes/TEHMC%20-%20Translators%20Expansion%20of%20Hebrew%20Morphology%20Codes%20-%20STEPBible.org%20CC%20BY.txt>
- <https://raw.githubusercontent.com/STEPBible/STEPBible-Data/5de0a47f35f0fc13dfe1430d104e5db8a4285f9c/Morphology%20codes/TEGMC%20-%20Translators%20Expansion%20of%20Greek%20Morphhology%20Codes%20-%20STEPBible.org%20CC%20BY.txt>

## Licence

The source is licensed under
[Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/), and the
database made from it carries the same terms: credit Tyndale House, Cambridge and
STEPBible.org, link to <https://STEPBible.github.io/STEPBible-Data>, and say what was
changed. The app does this in `Resources/Notices/STEPBible.txt`; keep that file in step
with the next section.

## What is changed from the source

Both testaments:

- Verses are numbered as in the KJV. A Psalm's title is verse 0.
- Paragraph marks and other editorial signs are left out. Prefixes, roots and suffixes
  are joined into one word.
- Each Strong's number is one the app's lexicons have. Where the source lists several for a
  word, the KJV's own number for that word is used. So it is for some words where the source
  lists only another number: about 620 in the New Testament (nearly half are `οἶδα`,
  G1492), and in the Old a few verbs and names, such as "to go" where its first letter is
  not written (H3212, not H1980) and Egypt (H4714). The prefixes and endings of a word have
  none. A word made only of them (`לוֹ`, "to him") has none either, unless the KJV numbers
  it (`בָּהֵן`, "in them", H2004).
- Parsing codes have a short form and an English description, both written here.
- Slips of the pen in the glosses are corrected, and quotation marks are left out.
- `ot_corrections.tsv` and `nt_corrections.tsv` list the corrections to single words, with
  the reason for each kind.

The Old Testament:

- Words that the source restores from the ancient Greek translation are left out: they
  are not in the Hebrew the KJV was made from. Where the Hebrew margin (Qere) differs
  from the text (Ketiv), the source gives the margin, and so does this.
- The transliteration is in plain lower-case letters (`bereshit`, not `be./re.Shit`). For
  about 2% of the words it is made again from the Hebrew vowels, because the source's does
  not match them: it drops letters or a syllable (`yaako` for `ya’akov`) or reads a short
  qamats as `a` (`kadesho` for `kodsho`). In Aramaic a qamats is taken as short only in 16
  words that are known to have one (`sholtan`). Where the source spells one word in two ways,
  the commoner is used, unless the two are parsed differently.
- Some parsing codes are put right by rule:
  - Prepositions and adverbs coded as numerals are what they are, and numerals are numbers in
    every book: the source codes about 2,380 of them as nouns, nearly every one in some
    books and none in others.
  - "One" is masculine where it is `אֶחָד`, which the source calls feminine, and feminine
    where it is `אַחַת`.
  - 74 infinitives absolute that the source codes as constructs, though it glosses them
    `surely <bless>`.
  - "The" given to words that have no article, "with" (`מֵאֵת`) called the mark of the
    object, and Aramaic "his" called "her".
  - Two Aramaic stems have their usual names, Hitpeel and Hitpaal.
- `ot_corrections.tsv` moves the words that the KJV has in another verse (1 Samuel 19:1–2,
  the title of Psalm 18), and gives the Hebrew that the KJV translates in four places where
  the source has it only as another edition's reading (Genesis 25:15, Proverbs 8:16, Isaiah
  27:2, Zephaniah 3:15). It adds two words to Nehemiah 7:67, "and forty and five", which the
  source has only in the next verse. The rest are slips in the vowels, transliteration,
  gloss, Strong's number or parsing of one word. Many are verb forms that can mean "you" or
  "she", parsed as the one where the gloss and the KJV have the other.

The New Testament:

- The source lists the words of many Greek editions. This keeps only the Greek behind the
  KJV: the words, spellings and order marked `TR` or `KJV`.
- Those marks are wrong or missing in some places. A word, its form (`ἀλλ᾽` or `ἀλλὰ`), a
  reading or an order is corrected where two other texts of the KJV's Greek agree against
  the source: the Greek in CrossWire's KJV module, and Scrivener's edition of 1894 from
  <https://github.com/byztxt/greektext-scrivener>.
- The source says that its `TR` is Scrivener's edition, but where that differs from
  Stephanus's of 1550 the mark is often on Stephanus's reading. Scrivener's is used where
  the KJV's English follows it (James 2:18, "without thy works"). Where the English fits
  both, the source's is kept.
- So this is not Scrivener's edition letter for letter. It keeps some of the source's
  spellings, the words the source marks `KJV` where the English goes beyond the `TR`, and
  Stephanus's reading in about twenty verses.
- The other lines of `nt_corrections.tsv` correct slips in spelling, accents, glosses and
  parsing, or divide words the source gives in one row.
- Some parsing codes are put right by rule:
  - "Second" is left out for about 170 verbs that are not second aorists, perfects or the like
    (`ἔγραψα`, `ἐγενήθη`), and added for `φαγεῖν`, "to eat" (88).
  - `ἵνα`, `ὅπου`, `ὅτε`, `ὅταν` and `ὅθεν` are always conjunctions, and `ὡσεί` and `ὅμως`
    adverbs: the source calls 127 of them prepositions.
  - `ἐμοῦ`, "of me", is the pronoun (109 times), and "my" only after an article.
  - `οἶδα` is a perfect everywhere: the source calls 38 of its forms presents.
  - `Ἰερουσαλήμ` is a feminine singular everywhere.
- Punctuation and accents are settled again where the words around a word have changed.
- The transliteration is made afresh for every word, by the source's own scheme.
- Each word says whether it is one of the words of Christ, which the source does not. They
  are the ones that CrossWire's KJV module has in red.

## The words of Christ

The KJV has red letters in 2,028 verses. In 1,401 the whole verse is red, and so is all of
its Greek. The other 627 have a narrator or another speaker as well. `words_of_christ` cuts
the Greek of those into the same runs as the English, where the cuts put the fewest words in
a run of the other colour than the KJV's word of the same Strong's number. An article goes
with the word after it, and `δέ` or `γάρ` with the word before.

`ὅτι` that only opens the speech ("he said that") is the narrator's, unless the KJV has a red
"That" for it (Luke 6:5).

The 627 verses were also labelled by reading them, without sight of these results, and every
word came out the same (2026-12-27; AI readers, one to a verse). So there is no table of corrections. Read the verses
again if the rule or the Greek changes: 32,836 words are marked.

## The database

| Table | Columns |
| --- | --- |
| `content_meta` | `key`, `value`: the schema version, the source and its revision, word counts |
| `chapters` | `book_osis` and `chapter` as in `PSContent.sqlite`, `raw_size`, `blob` |
| `parsings` | `code`, `abbreviation` (`V-AAI-3S`, `Prep-b \| N-fs`), `description` |

A `blob` is zlib with its header, and `raw_size` its size when opened: UTF-8 text with
one record a word, in reading order. U+001E divides the records and U+001F the fields:

1. the verse, 0 for a Psalm's title
2. the Hebrew, Aramaic or Greek
3. the transliteration
4. the gloss. `[ ]` marks a word supplied in English, `< >` one best left untranslated
5. Strong's numbers as the app's links spell them (`H07225`, `G2316`), divided by spaces;
   may be empty
6. the parsing code, a key of `parsings`
7. `1` for one of the words of Christ, and otherwise empty

`PSInterlinearStore.swift` reads it, and refuses another `schemaVersion`.
