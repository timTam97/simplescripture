# The lexicon database

`build_lexicon.py` makes `Resources/PSLexicon.sqlite`: what the dictionary screens list
and search. For each of the 15,824 entries of the app's three lexicons it has the word, its
transliteration, a short meaning, how often the KJV has it, the KJV's words for it, and which
entries refer to it.

The entries themselves are not in it. They stay in `PSContent.sqlite`.

## Running it

It needs Python 3.9 or later and nothing else. From the root of the repository:

```
python3 -I tools/lexicon/build_lexicon.py \
    --content Resources/PSContent.sqlite \
    --interlinear Resources/PSInterlinear.sqlite \
    --output Resources/PSLexicon.sqlite
```

It takes about 30 seconds. Both sources are only read. Every run gives the same file, byte
for byte (another version of SQLite may pack the same content differently). The new file
takes the old one's place in one step.

Build it again when either source changes. `interlinearRevision` in `content_meta` says
which revision of STEPBible's data the interlinear had.

It stops, and writes nothing, if

- a source is of another schema version;
- an entry has no headword, other than the 101 Greek numbers whose whole text is "Not Used";
- an entry has no short meaning, or one of more than 80 characters (100 for a grammar code);
- a grammar code's description has a capital inside a word, or an entry's fields have markup
  in them;
- a transliteration has a Greek letter in it;
- an entry links to one that is missing;
- a section is empty or in pieces, or the letters are out of order;
- an entry's counts contradict each other;
- a line of `meanings.tsv` is not a correction, as under The corrections.

## Licence

These come from STEPBible's data by way of `PSInterlinear.sqlite`: the transliterations of a
word's forms in `names` and `forms`, `original_verses` and `search_verses`, the grammar codes'
descriptions, the choice and order of 66 short meanings, and whether a "not" belongs to a word
or to its neighbour. That data is licensed under
[Creative Commons Attribution 4.0](https://creativecommons.org/licenses/by/4.0/). See
`tools/interlinear/README.md` for what the licence asks. The app credits it in
`Resources/Notices/STEPBible.txt`.

A grammar code that STEPBible does not have is described from Robinson's own entry. Those
descriptions, as Robinson's text, are under Creative Commons Attribution-ShareAlike 3.0
(`Resources/Notices/Robinson.txt`).

## What is in it

`content_meta`: `schemaVersion`, `module` (the Bible that was counted), `entryCount`,
`entryCount.<module>` and `interlinearRevision`.

`entries`, one row for each entry:

| Column | What it holds |
|---|---|
| `id` | From 1: the Greek lexicon, the Hebrew one, then Robinson's grammar codes, each in its own order. |
| `module` | 0 `StrongsRealGreek`, 1 `StrongsRealHebrew`, 2 `Robinson`. |
| `key` | As in `PSContent.sqlite`: `00026`, `V-PAI-3S`. |
| `headword`, `translit` | What `PSInfoPopupContent.parseStrongsLexeme` reads in the entry, so that a list and the entry it opens agree. A grammar code's headword is the code. |
| `gloss` | The short meaning. |
| `names`, `forms` | Search text. |
| `occurrences` | How many times the KJV is tagged with the number. |
| `kjv_verses` | In how many verses. |
| `original_verses` | How many verses have the word in the interlinear. A Psalm's title counts as verse 1. |
| `search_verses` | How many verses are in either: what Find all occurrences lists. |
| `section` | `sections.id`, or NULL for the 101 unused Greek numbers, which no list shows. |

`sections`: the letters, or for the grammar codes the parts of speech, in the order to show
them.

`renderings`: the KJV's words for an entry (`text`) with how often each is used (`count`),
the commonest first (`rank`), at most twelve, and their search text (`search`). Their
counts can add up to less than `occurrences`, for the reasons below.

`links`: which entries (`source`) have a link to which (`target`), other than to themselves.

`definitions`: a full-text index of the definitions: a Strong's entry from after its
pronunciation, and a grammar code's description. Its `rowid` is `entries.id`, and the 101 unused
numbers have none. It holds no text, so it answers only `MATCH`, and only for single words and
beginnings of words.

## The KJV's words

`PSContent.sqlite` has, for each verse, its phrases and the Strong's numbers each is tagged
with. Not all of them belong to the number: "that cannot be condemned" is tagged with G176
alone, which is "cannot be condemned". `Renderings` decides which do.

**Strong's own list decides most of it.** An entry ends with the KJV's translations of its
word, after `:--`: `receive sight`, `be (make) whole`. `translations_listed` reads them
and `Listed` finds them in the phrases. 96% of the uses that are counted have one. Nine
entries have no list.

- Only the last clause of a phrase counts. A tag follows its words, so what stands before a
  comma belongs to no number.
- A phrase keeps the words from the first to the last of the translation it has: "received his
  sight" for ἀναβλέπω.
- It also keeps the words with a meaning that stand beside them. Where the number's commonest
  word is in 20 of its phrases or more, one that is in less than a twentieth as many is
  dropped.
- Function words are dropped at both ends, unless the translation needs them: "of the love" is
  "love", and "under the earth" stays. A phrase with nothing else in it keeps the word that
  this number has more often than others do. "Unto him" is "him" for αὐτός.
- Two phrases with one translation between them are one: "hath made" and "whole", with "thee"
  between them, are "made whole". They have to be within four phrases of each other. This
  joins 930 phrases to another, and each pair is counted once.
- A verb keeps its particle: "go out", "cut down" (from "cut it down").
- "Not", "no" and "without" stay where Strong's list has them, and where the original has no
  word of its own for them: ἀγνοέω is "know not", ἀκατάγνωστος "cannot be condemned". Where
  the original has one, they are that word's.
- A phrase tagged with ὁ (G3588) or אֵת (H853) and another number is the other number's. If it
  has "the" in it, that "the" is counted for ὁ. For most of its other uses ὁ has no word at
  all in the KJV.
- Where Hebrew doubles a verb ("surely die"), the adverb is not counted.
- A function word that is neither in Strong's list nor in the definition is left out if it is
  less than a tenth of the uses of a word with a meaning of its own, or less than a fiftieth
  of the uses of any other. It is a neighbour's: "neither" for καί.
- A word that the KJV spells in two ways is counted as one and shown in the commoner spelling:
  Judæa and Judaea, highway and "high way". `search` has both.
- Phrases are counted whatever their capitals and shown with the commonest ones. A capital
  that only starts a sentence is dropped if the KJV or Strong's entry has the word without
  one. So is one that Strong's entry does without: UNKNOWN is "unknown", and the Red sea
  "red". The KJV's other capitals stay: Lamb, Saviour, Godhead. The divine name is shown as
  the KJV prints it: LORD, GOD.

So the counts of an entry's renderings can add up to less than `occurrences`. They do as well
where a number is among a verse's numbers and none of its phrases is tagged with it, which is
so of 2,775 uses of 177 numbers.

## The short meanings

Up to three of a word's renderings, the commonest first.

- One that Strong's list has comes in from 15 uses in 10,000. One that it lacks has to be
  common: a fiftieth of the uses, and more if they are few. A function word, and any word for
  a number that is mostly function words, needs more.
- Strong's marks an idiom of the Hebrew with X and a translation of several words together
  with +. A translation under either sign comes in only if it is 15% of the uses, and at least
  three of them, or there is nothing else.
- One that only repeats another is left out: another form of it ("loved" after "love"), or a
  phrase around it. Of two that are as common as each other, the fuller is taken: "would to
  God", not "would".
- A word is shown in the form that Strong's list or a dictionary has, if one use in twenty has
  that form: "create", "foot", "disciple", but "judges" and "lips". A plural that Strong's
  list does not have in the singular needs one in four.
- It has no capital if a quarter of its uses have none: πατήρ is "father".
- Phrases tagged with two numbers count only if Strong's list has them and the number's other
  phrases lack the commonest one, or any that it lists: "heretofore" for שִׁלְשׁוֹם.

Some numbers have no rendering that says what they mean:

- **66 numbers, of those in at least 20 verses, that the KJV leaves untagged in more than
  half of them.** כֹּל, "all", is tagged in 24 verses of 4,241. The few tagged ones say little,
  so the words are those that Strong's entry lists as the KJV's, and the single words of its few
  phrases, ordered by their use in the interlinear's glosses.
- **45 numbers without a rendering.** 40 of them are never tagged in the KJV. The other five
  are under Faults in the source. Their meaning is the first part of the definition that says
  what the word means, and not where it comes from. G933 is "a palace".
- **12 numbers whose phrases have only function words, none of them a whole translation in
  Strong's list**: "it" and "be" for ἐνδέχεται. Their meaning is the first translation in that
  list that is under no sign ("can be"), or the definition's where there is none.
- **H6240**, the "-teen" of a number, is tagged together with another number in 332 of its
  335 phrases. Its meaning is the definition's.
- **H853**, the sign of the object, is in no English word. Its meaning is written in the
  converter.

### The corrections

The KJV's phrases are cut where its own numbers fall, and a rule cannot always tell what is the
word's from what is the verse's: "keep not silence" for a word that means silence, "summer" for
one that means cooling off. So `meanings.tsv` has the meanings of 545 entries, 251 Greek and 294 Hebrew, which take
the place of the ones the rules make. It is a number, a tab and the meaning on each line.

They come from reading. All of the meanings that the rules make were read against their
entries by AI agents (2026-12-29), a second agent checked each fault that was reported against
the verses, and what it upheld is in the table.

A correction can use only words of the entry or of the verses that have its number, and has to
differ from what the rules make. So one that a change to the rules has overtaken is found.

## The grammar codes

964 of Robinson's 1,526 codes have a description in `PSInterlinear.sqlite`, and it is used, so
that the two never differ. 151 are numbers (`G5627`) that stand for another code, and have
its description. The other 411 are put together from their entry's own fields in the same
words. Put together that way, the 964 come out as `PSInterlinear.sqlite` has them but for
one: it leaves "comparative" out of `N-APF-C`.

The source's text of `N-OI-IRR` is damaged ("Indeclinable PebffJver Noun"). It is given as
"Indeclinable noun of another type, irregular or impure form". 37 codes have "poSessive
pronoun", which is given as "Possessive pronoun".

## The search text

`fold` is `PSSearchQuery.foldForIndex` (no accents, no points, lower case), after a maqaf,
which is Hebrew's hyphen and which that takes for a point, is made a space. Then: final
letters as the others, no apostrophes or signs for a breathing, an aleph or an ayin, and one
space for anything else that is not a letter or a digit. `PSLexiconQuery.fold` does the same
to what the reader types. Change one, change the other.

A column is ` one | two words | `, so `LIKE '% x%'` finds a word that starts with x and
`LIKE '% x %'` a whole word.

- `names` has the headword, Strong's transliteration, and the interlinear's transliteration
  of every use that has the headword's own letters, or those of one word of a headword of
  several. A headword with a maqaf is there in one
  word too. It has them again with "iy" as "i" in Hebrew, and with "y" and "u" in each
  other's place in Greek (kyrios, kurios), except in "ou", "eu" and "au". A grammar code is
  there folded and closed up: ` v pai 3s | vpai3s | `.
- `forms` has the interlinear's other transliterations, the twelve commonest.
- `renderings.search` has the translation (`wifes mother` for "wife’s mother"), a hyphenated
  one in one word too (` beth lehem | bethlehem | `), and either with "ae" for "æ".

## The sections

Strong's order is the alphabet's but for 23 words that stand among those of another letter:
שׂכר is spelled with a Samekh as well, and οὐ μή follows μή. They stay where they are, under
their neighbours' letter, because every section is one unbroken run. `letter_sections` finds
the runs with the fewest such words.

## Faults in the source

- 302 Hebrew transliterations have `ώ` where the letter is Sin (`‛âώâh` for עשׂה). It is read
  as "ś", as the app shows it (`PSLexiconText.repairedHebrewTransliteration`).
- H5019 (Nebuchadrezzar) has no `translit`: its brackets hold Hebrew. `names` has the
  transliteration that the entry gives in another place.
- The Hebrew entries lost their commas. Most have braces around the word before each one, and
  a "6" stands for 131. They are read as commas, as the app shows them
  (`HebrewLexiconCommas`).
- G287, G1327, G2031, G2229 and G4101 are among the numbers of their verses, but no phrase
  anywhere is tagged with them. They have a count and no renderings.
