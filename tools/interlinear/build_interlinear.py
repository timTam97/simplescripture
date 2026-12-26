#!/usr/bin/env python3
"""Builds Resources/PSInterlinear.sqlite: the Hebrew, Aramaic and Greek words
behind every verse of the KJV, each with a transliteration, an English gloss,
Strong's numbers and parsing.

    python3 -I build_interlinear.py --source <dir> \\
        --content Resources/PSContent.sqlite --output Resources/PSInterlinear.sqlite

<dir> holds the eight STEPBible-Data files in SOURCES below (README.md has the
download addresses). Python 3.9 or later, standard library only. The output is
the same, byte for byte, every time (with the same SQLite and zlib).

The order of this file: inputs, the KJV, the Old Testament, the New Testament,
parsing codes, the words of Christ, output. README.md says what is changed from the source and why;
ot_corrections.tsv and nt_corrections.tsv, beside this file, list the corrections to
the Hebrew and the Greek.
"""

import argparse
import collections
import hashlib
import html
import itertools
import os
import re
import sqlite3
import sys
import unicodedata
import zlib

SCHEMA_VERSION = '2'
CONTENT_SCHEMA_VERSION = '2'    # of PSContent.sqlite
REVISION = '5de0a47f35f0fc13dfe1430d104e5db8a4285f9c'
OT_CORRECTIONS, NT_CORRECTIONS = 'ot_corrections.tsv', 'nt_corrections.tsv'

SOURCES = {
    'TAHOT Gen-Deu - Translators Amalgamated Hebrew OT - STEPBible.org CC BY.txt':
        '7763ef367bb0e6e1c1a95fb9b652e1d611b2481827611433e82abbf229216d70',
    'TAHOT Jos-Est - Translators Amalgamated Hebrew OT - STEPBible.org CC BY.txt':
        'b79add01a8c95673e31ec3ab8ad86183d2312cd96421ddf21f3d1f74377526a7',
    'TAHOT Job-Sng - Translators Amalgamated Hebrew OT - STEPBible.org CC BY.txt':
        'e0416880bb78f46715bb17ce526b623c3051da0ef83f7bf83beaad350e6272e8',
    'TAHOT Isa-Mal - Translators Amalgamated Hebrew OT - STEPBible.org CC BY.txt':
        'd5a609f5a4b9f7757a2615e55877b07f9f6931a8afccef012c0b4bf662caf540',
    'TAGNT Mat-Jhn - Translators Amalgamated Greek NT - STEPBible.org CC-BY.txt':
        'd4c0c820fdf9f2b450c9f96ce6103d6875028affd2e44094d753f1329ca1fd85',
    'TAGNT Act-Rev - Translators Amalgamated Greek NT - STEPBible.org CC-BY.txt':
        '122040eeeaeba50d6abbf67b39cacaff687211bda69b080e5d53927c830d9968',
    'TEHMC - Translators Expansion of Hebrew Morphology Codes - STEPBible.org CC BY.txt':
        'fe37e62b97e531410159e5f1b1ac8a69db4512c3e8407c03bae38639bd09f97f',
    'TEGMC - Translators Expansion of Greek Morphhology Codes - STEPBible.org CC BY.txt':
        '9e8443fd4759f112253d7a1858c0687a8cf833f4d537e8fda97bfff74ea4c168',
}

OT_BOOKS = ('Gen Exo Lev Num Deu Jos Jdg Rut 1Sa 2Sa 1Ki 2Ki 1Ch 2Ch Ezr Neh Est Job Psa Pro Ecc '
            'Sng Isa Jer Lam Ezk Dan Hos Jol Amo Oba Jon Mic Nam Hab Zep Hag Zec Mal').split()
NT_BOOKS = ('Mat Mrk Luk Jhn Act Rom 1Co 2Co Gal Eph Php Col 1Th 2Th 1Ti 2Ti Tit Phm Heb Jas '
            '1Pe 2Pe 1Jn 2Jn 3Jn Jud Rev').split()

RECORD, FIELD = '\x1e', '\x1f'

# One word of the output. `strongs` is a list of links in the app's own form, and `christs`
# whether the KJV has the word in red.
Word = collections.namedtuple('Word', 'verse original translit gloss strongs parsing christs',
                              defaults=(False,))


class BuildError(Exception):
    """Something in the input is not what this converter was written for."""


# ---------------------------------------------------------------- inputs


def read_sources(directory):
    """{file name: text} of the eight sources, each checked against its SHA-256.

    A file is recognised by its contents, so it may have any name."""
    names = {digest: name for name, digest in SOURCES.items()}
    found = {}
    for entry in sorted(os.listdir(directory)):
        path = os.path.join(directory, entry)
        if not entry.endswith('.txt') or not os.path.isfile(path):
            continue
        with open(path, 'rb') as file:
            data = file.read()
        digest = hashlib.sha256(data).hexdigest()
        if digest not in names:
            raise BuildError('%s is not one of the files this was written for (SHA-256 %s)'
                             % (path, digest))
        found[names[digest]] = data.decode('utf-8-sig')
    missing = sorted(set(SOURCES) - set(found))
    if missing:
        raise BuildError('missing from %s: %s' % (directory, '; '.join(missing)))
    return found


ROW = re.compile(r'^([0-9A-Za-z]{3})\.(\d+)\.(\d+)([^#]*)#(\d+)\w*=(.*)$')

# A word row of either text. `other` is the reference in another versification,
# `kind` the text type (which editions have the word), `f` the columns.
Row = collections.namedtuple('Row', 'book chapter verse other number kind f')


def word_rows(texts, prefix):
    for name in SOURCES:
        if not name.startswith(prefix):
            continue
        for line in texts[name].split('\n'):
            f = line.rstrip('\r').split('\t')
            m = ROW.match(f[0])
            if m:
                yield Row(m[1], int(m[2]), int(m[3]), m[4], int(m[5]), m[6], f)


def table_lines(name, columns):
    """The lines of one of the correction tables, each cut into this many columns."""
    with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), name), encoding='utf-8') as file:
        for line in file:
            if line.strip() and not line.startswith('#'):
                cells = [cell.strip() for cell in line.rstrip('\n').split('\t')]
                if len(cells) > columns:
                    raise BuildError('%s: too many columns: %s' % (name, line))
                yield cells + [''] * (columns - len(cells))


def strongs_numbers(text):
    """The Strong's numbers in a tag such as `G1510`, `H0935G` or `G6029. G4053`."""
    return [int(n) for n in re.findall(r'[GH]0*(\d+)', text)]


def squeeze(text):
    return ' '.join(text.split())


# Slips of the pen in the source's glosses.
SLIPS = {
    'alotment': 'allotment', 'becasue': 'because', 'branche[s]': 'branch[es]', 'comong': 'coming',
    'declaringing': 'declaring', 'foresseeing': 'foreseeing', 'fortold': 'foretold',
    'girdethemselves': 'gird themselves', 'hapening': 'happening', 'icer': 'officer', 'icers': 'officers',
    'icials': 'officials', 'incorruptable': 'incorruptible', 'ofK:': 'of', 'opressors': 'oppressors',
    'posessed': 'possessed', 'quano<s>': 'guano<s>', 'sof uch': 'of such',
    'sorrounding': 'surrounding', 'sp it': 'so it', 'suffe;': 'suffer;', 'thatr': 'that',
    'theythemselves': 'they themselves', 'to iniquire': 'to commit iniquity', 'it had had': 'it had',
    'has has': 'has', 'he he': 'he', 'of of': 'of', 'to to': 'to', '<into> the>': '<into> the',
    '[who [-ever]': '[who-ever]', 'that has been] profaned': '[that has been] profaned'}
SLIP = re.compile(r'(?<!\w)(?:%s)(?!\w)' % '|'.join(map(re.escape, sorted(SLIPS, key=len, reverse=True))))


# The glosses close quotations that they never open (`Amen.’`). An apostrophe stays.
STRAY_QUOTE = re.compile(r"(?<!s)’(?!\w)|’(?=[?.,;])|‘|(?<!\S)'")


def mend_gloss(text):
    text = STRAY_QUOTE.sub('', text).replace('.?', '?').replace('..,', ',')
    text = SLIP.sub(lambda m: SLIPS[m[0]], text).replace('he >will', 'he> will')
    return re.sub(r' (?=[]>,.;:?!])', '', text)


# ---------------------------------------------------------------- the KJV


class KJV:
    """What the app's own content store says: the verses, which Strong's numbers
    the KJV module tags in each, and which numbers its lexicons have."""

    def __init__(self, path):
        db = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
        version, = db.execute("select value from content_meta where key='schemaVersion'").fetchone() or (None,)
        if version != CONTENT_SCHEMA_VERSION:
            raise BuildError('%s has schemaVersion %s, not %s' % (path, version, CONTENT_SCHEMA_VERSION))
        self.books = [row[0] for row in db.execute(
            "select book_osis from chapters where module='KJV' group by book_osis order by min(ordinal)")]
        self.osis = dict(zip(OT_BOOKS + NT_BOOKS, self.books))
        plain = {}
        for first, blob in db.execute(
                "select first_id, blob from plain_texts_chunks where module='KJV'"):
            for offset, record in enumerate(zlib.decompress(blob).decode('utf-8').split(RECORD)):
                plain[first + offset] = record.split(FIELD)
        self.tags = collections.OrderedDict()       # (book, chapter, verse) -> its Strong's tags
        for ref, book, text_id in db.execute(
                "select osis_ref, book_osis, text_id from verses_plain where module='KJV' order by ordinal"):
            chapter, verse = re.search(r' (\d+):(\d+)$', ref).groups()
            fields = plain[text_id]
            self.tags[book, int(chapter), int(verse)] = fields[1] if len(fields) > 1 else ''
        keys = db.execute("select module, key from dict_keys where module like 'StrongsReal%'").fetchall()
        self.lexicon = {'G': {int(k) for m, k in keys if m == 'StrongsRealGreek'},
                        'H': {int(k) for m, k in keys if m == 'StrongsRealHebrew'}}
        self.numbers_of_form = collections.defaultdict(collections.Counter)    # over the New Testament
        for key in self.tags:
            for form, number in self.greek(key):
                self.numbers_of_form[form][number] += 1
        self.robinson = {k for k, in db.execute("select key from dict_keys where module='Robinson'")}
        self.red = {}                               # (book, chapter, verse) -> its Pieces, where any is red
        for book, chapter, blob in db.execute(
                "select book_osis, chapter, blob from chapters where module='KJV'"):
            for verse, record in enumerate(zlib.decompress(blob).decode('utf-8').split('\0')):
                if RED in record:
                    self.red[book, chapter, verse] = pieces(record)
        db.close()
        for name, found in (('verses', self.tags), ('Greek lexicon', self.lexicon['G']),
                            ('Hebrew lexicon', self.lexicon['H']), ('Robinson codes', self.robinson),
                            ('words of Christ', self.red)):
            if not found:
                raise BuildError('%s has no %s' % (path, name))

    def numbers(self, key):
        """The Strong's numbers the KJV tags anywhere in a verse."""
        return set(strongs_numbers(self.tags.get(key, '')))

    def greek(self, key):
        """[(unaccented form, number)] of every Greek word the KJV module tags in a verse,
        whether an English word stands for it or not. Its tags are numbers and then as many
        forms, over and over: `G1161 δε G3588 G2424 ο ιησους`."""
        found = []
        for numbers, forms in re.findall(r'((?:G\d+ ?)+)([^G]+)', self.tags.get(key, '')):
            found += zip(map(plain_greek, forms.split()), strongs_numbers(numbers))
        return found


# A verse of the KJV as PSContent.sqlite stores it: English with tokens in it. Those for a
# Strong's number and for the words of Christ are read here, and the others left out.
STRONGS, RED, BLACK = '\x01', '\x11', '\x12'
TOKEN = re.compile('\x01(.*?)\x02|([\x11\x12])|\x03.*?\x04|\x05.*?\x06|\x07.*?\x08|\x0b.*?\x0c|\x0e.*?\x0f|<.*?>')

# A stretch of a KJV verse's English, the Greek numbers that stand after it, and whether it is red.
Piece = collections.namedtuple('Piece', 'english numbers red')


def pieces(record):
    """A verse of the KJV as [Piece], cut after each run of Strong's numbers and where the
    colour changes."""
    found, red, start = [], False, 0

    def add(english):
        if english or not found or found[-1].red != red:
            found.append(Piece(english, [], red))

    for token in TOKEN.finditer(record):
        if token.start() > start:
            add(html.unescape(record[start:token.start()]))
        start = token.end()
        if token[1]:
            add('')
            found[-1].numbers.extend(strongs_numbers(token[1]))
        elif token[2]:
            red = token[2] == RED
    if record[start:]:
        add(html.unescape(record[start:]))
    return found


def link(letter, number):
    """A number as the app's links spell it: `H07225` (Hebrew keeps a leading 0), `G2316`."""
    return ('H0%d' if letter == 'H' else 'G%d') % number


# ---------------------------------------------------------------- the Old Testament

# Numbers the KJV gives some words that are only a prefix and an ending: the pronoun in
# בָּהֶם, בָּהֵן and בָּהֵנָּה, Aramaic כָּל and מִן, and שֶׁל.
NUMBERS_OF_AFFIXES = {1992, 2004, 2007, 3606, 4481, 7945}

# The number TAHOT gives some words, and the one the KJV has for them, which TAHOT does not list:
# Egypt (H4713 is "Egyptian"), to meet, to live, to rest, Hezekiah, to be ashamed (or dried up).
OTHER_NUMBERS = {4713: 4714, 7122: 7125, 2421: 2425, 5117: 3240, 2396: 3169, 954: 3001}


def bare_letters(hebrew):
    """The letters of a word, less its points and the paragraph mark after it."""
    return re.sub('[^א-ת]', '', hebrew.split('\\')[0])


def hebrew_links(hebrew, own, others, tagged, kjv):
    """The Strong's links of a Hebrew word. `own` are its numbers, `others` those the source
    lists beside them, `tagged` the numbers the KJV has in the verse.

    The KJV's own tagging wins, so that the entry a word opens and "Find all occurrences"
    agree with the KJV's words. Numbers no lexicon has are left out."""
    lexicon = kjv.lexicon['H']
    if own == [853]:
        return [link('H', 853)]     # the mark of the object: seven times H0854, "with", in the KJV
    letters = bare_letters(hebrew)
    if own == [1980] and 'הל' not in letters and 'הול' not in letters:
        own, others = [3212], others + own      # "to go" is H1980 with its first letter, and H3212 without
    if len(own) == 1 and own[0] in OTHER_NUMBERS:
        others = others + [OTHER_NUMBERS[own[0]]]
    if any(n > 9000 for n in own):  # לוֹ, "to him", is a prefix and an ending: neither has a number
        others = others + [3606] if letters == 'כל' else others     # not always listed for כָּל־קֳבֵל
        others = [n for n in others if n in NUMBERS_OF_AFFIXES and n in tagged]
    chosen = [n for n in own if n in tagged and n in lexicon]
    if len(chosen) < len(own):
        listed = [n for n in others if n in tagged and n in lexicon and n not in own]
        if listed and not chosen:
            return [link('H', listed[0])]
        chosen = [n for n in own if n in lexicon] or [n for n in others if n in lexicon][:1]
    return [link('H', n) for n in dict.fromkeys(chosen)]


SECTION_MARKS = {'פ', 'ס', '׆', ''}    # pe and samekh (paragraph marks), inverted nun

# How a row that holds two words is divided, whatever the column: `//`, or a space,
# a maqaf or its code standing between two slashes. 27 rows, nearly all Qere.
TWO_WORDS = re.compile(r'//|/ /|/(?=־/)|/-/|/H9014/')


def old_testament(texts, kjv):
    """{(book, chapter): [Word]} and {parsing code: (abbreviation, description)}."""
    chapters, parsings = collections.OrderedDict(), {}
    expansions = expansion_table(texts, 'TEHMC')
    sounds = {}                         # (chapter, place in it): a corrected transliteration
    for row, sound in corrected_rows(texts, kjv):
        f = row.f
        # X: words the source restores from the Greek, which are not in the Hebrew the
        # KJV translates. An empty word is a Ketiv that is written but not read.
        if row.kind.startswith('X') or not f[1]:
            continue
        book = kjv.osis[row.book]
        tagged = kjv.numbers((book, row.chapter, row.verse or 1))    # a title is in verse 1
        for hebrew, translit, gloss, strongs, grammar in split_hebrew_row(row):
            code, abbreviation, description = hebrew_parsing(row, hebrew, gloss, strongs, grammar, expansions)
            parsings[code] = abbreviation, description
            roots = [n for tag in re.findall(r'\{(.*?)\}', strongs) for n in strongs_numbers(tag)]
            words = chapters.setdefault((book, row.chapter), [])
            if sound:
                sounds[(book, row.chapter), len(words)] = sound
            words.append(Word(
                row.verse, hebrew_text(hebrew), hebrew_translit(hebrew, translit, roots, grammar),
                hebrew_gloss(gloss, grammar),
                hebrew_links(hebrew, roots, strongs_numbers(f[9]), tagged, kjv), code))
    settle_translit(chapters)
    for (chapter, place), sound in sounds.items():
        word = chapters[chapter][place]
        if word.translit == sound:
            raise BuildError('%s: %s %d:%d is %s without a correction'
                             % ((OT_CORRECTIONS,) + chapter + (word.verse, sound)))
        chapters[chapter][place] = word._replace(translit=sound)
    return chapters, parsings


def corrected_rows(texts, kjv):
    """(row, its transliteration if that is corrected) for each row of the TAHOT and each word
    that ot_corrections.tsv adds."""
    corrections = {}
    for name, *cells in table_lines(OT_CORRECTIONS, 7):
        if name in corrections or not any(cells):
            raise BuildError('%s: %s stands twice, or corrects nothing' % (OT_CORRECTIONS, name))
        corrections[name] = cells
    for row in word_rows(texts, 'TAHOT'):
        name = '%s.%d.%d#%02d' % (row.book, row.chapter, row.verse, row.number)
        if name not in corrections:
            yield row, ''
        for added in '', 'a', 'b':
            if name + added in corrections:
                cells = corrections.pop(name + added)
                yield corrected_row(row, name + added, cells, added, kjv), cells[2]
    if corrections:
        raise BuildError('corrections for rows that are not there: %s' % sorted(corrections))


def corrected_row(row, name, cells, added, kjv):
    """A row with the cells of its line in ot_corrections.tsv, each of which must change it."""
    verse, hebrew, _, gloss, strongs, grammar = cells
    f = list(row.f)
    if row.kind.startswith('X') or not f[1]:
        raise BuildError('%s: %s is not in the text' % (OT_CORRECTIONS, name))
    if added and not all((hebrew, gloss, strongs, grammar)):
        raise BuildError('%s: %s is a new word, and needs every column' % (OT_CORRECTIONS, name))
    if not added and (verse == str(row.verse) or hebrew == f[1] or gloss == f[3] or grammar == f[5]
                      or strongs == f[4] and not strongs_numbers(f[9])):
        raise BuildError('%s: %s has what the row has already' % (OT_CORRECTIONS, name))
    if strongs:
        numbers = [n for tag in re.findall(r'\{(.*?)\}', strongs) for n in strongs_numbers(tag)]
        if not numbers or not all(n > 9000 or n in kjv.lexicon['H'] for n in numbers):
            raise BuildError('%s: no {number} the lexicon has in %s' % (OT_CORRECTIONS, name))
        f[9] = ''                                           # and no other number
    f[1], f[3], f[4], f[5] = hebrew or f[1], gloss or f[3], strongs or f[4], grammar or f[5]
    f[2] = '' if added else f[2]                            # made from the Hebrew
    return row._replace(verse=int(verse or row.verse), f=f)


def split_hebrew_row(row):
    """The word or two words of a row: (Hebrew, transliteration, gloss, Strong's, grammar)."""
    f = row.f
    columns = [f[1], f[2], f[3], f[4], f[5]]
    if '//' not in f[5]:
        return [columns]
    parts = [TWO_WORDS.split(column) for column in columns]
    if any(len(p) != 2 for p in parts):
        raise BuildError('cannot divide the two words of %s' % f[0])
    first, second = zip(*parts)
    second = list(second)
    if second[0].startswith('־/'):    # the maqaf belongs to the first word
        first, second[0] = (first[0] + '\\־',) + first[1:], second[0][2:]
    second[4] = f[5][0] + second[4]     # the language letter is written once
    return [list(first), second]


def hebrew_text(hebrew):
    """The word as it is printed: its parts joined, with its maqaf, paseq or sof pasuq."""
    word, *marks = hebrew.split('\\')
    return word.replace('/', '') + ''.join(m for m in marks if m.strip() not in SECTION_MARKS)


def hebrew_gloss(gloss, grammar):
    # `Rd` before a suffix is only the vowel of the preposition (lakhem, "to you"):
    # there is no article in the word, though the source glosses one.
    if re.search(r'Rd/S', grammar):
        gloss = gloss.replace(' <the>', '')
    parts = [squeeze(part) for part in gloss.split('/')]
    question = '¿' in parts             # the prefix that makes a question
    text = ' '.join(p for p in parts if p and p != '¿')
    text = mend_gloss(text)
    return text + '?' if question and '?' not in text else text


# Transliteration. The source's own is a pronunciation guide: `be./re.Shit`. It is
# printed here as plain lower-case words, `bereshit`. About 2% of its words do not
# match the pointed Hebrew (letters or a syllable are dropped, a short qamats is read a, or
# it spells the Ketiv beside the Qere's Hebrew): those are made afresh from the pointing, by the
# same scheme.

QAMATS, SHORT_QAMATS, HOLAM, SHEVA, DAGESH, METEG = '\u05b8', '\u05c7', '\u05b9', '\u05b0', '\u05bc', '\u05bd'
SHORT_VOWELS = {'\u05b7': 'a', '\u05b6': 'e', '\u05b4': 'i', '\u05bb': 'u', SHORT_QAMATS: 'o'}
LONG_VOWELS = {QAMATS: 'a', '\u05b5': 'e', HOLAM: 'o', '\u05ba': 'o'}
HATAF_VOWELS = {'\u05b2': 'a', '\u05b1': 'e', '\u05b3': 'o'}
VOWELS = {**SHORT_VOWELS, **LONG_VOWELS, **HATAF_VOWELS}
# With two sounds, the first is the one with a dagesh.
CONSONANTS = {
    'א': "'", 'ב': ('b', 'v'), 'ג': 'g', 'ד': 'd', 'ה': 'h', 'ו': 'v', 'ז': 'z', 'ח': 'ch', 'ט': 't',
    'י': 'y', 'כ': ('k', 'kh'), 'ך': ('k', 'kh'), 'ל': 'l', 'מ': 'm', 'ם': 'm', 'נ': 'n', 'ן': 'n',
    'ס': 's', 'ע': "'", 'פ': ('p', 'f'), 'ף': ('p', 'f'), 'צ': 'tz', 'ץ': 'tz', 'ק': 'k', 'ר': 'r',
    'ש': 'sh', 'ת': 't'}
MARKS = '\u0591-\u05bd\u05bf\u05c1\u05c2\u05c4\u05c5\u05c7'


class Letter:
    """A Hebrew letter with what its points say."""

    def __init__(self, letter, marks):
        self.letter, self.marks = letter, marks
        self.vowel = next((VOWELS[m] for m in marks if m in VOWELS), None)
        self.length = next(('short' if m in SHORT_VOWELS else 'long' if m in LONG_VOWELS else 'hataf'
                            for m in marks if m in VOWELS), None)
        self.sheva, self.dagesh = SHEVA in marks, DAGESH in marks


def pointed_letters(word):
    """The letters of a word, less each vav that only writes the vowel before it."""
    word = word.replace(SHEVA + QAMATS, '\u05b3')           # a hataf qamats in two characters
    letters = [Letter(c, m) for c, m in re.findall('([א-ת])([%s]*)' % MARKS, word)]
    kept = []
    for letter in letters:
        before = kept[-1] if kept else None
        if letter.letter == 'ו' and before and before.vowel is None and not before.sheva:
            others = [m for m in letter.marks if m in VOWELS and m != HOLAM]
            if HOLAM in letter.marks and others:            # holam for the letter before, and its own vowel
                before.vowel, before.length = 'o', 'long'
                letter.vowel = VOWELS[others[0]]
            elif letter.vowel == 'o' and not letter.dagesh:
                before.vowel, before.length = 'o', 'long'
                continue
            elif letter.vowel is None and letter.dagesh and not letter.sheva:
                before.vowel, before.length = 'u', 'long'
                continue
        kept.append(letter)
    return kept


def pronounce(word):
    """The transliteration of a pointed word, or None where the points do not settle it."""
    letters, out, before = pointed_letters(word), '', None
    for i, letter in enumerate(letters):
        c, vowel, first, last = letter.letter, letter.vowel, i == 0, i == len(letters) - 1
        silent = vowel is None and not letter.sheva and not letter.dagesh
        if first and c == 'ו' and letter.dagesh and vowel is None and not letter.sheva:
            out, before = 'u', 'long'                       # "and", as u-
            continue
        if silent and not first:
            if c == 'א' or c == 'ו' and out[-1:] in ('o', 'u') and letters[i - 1].letter != 'י':
                continue
            if c == 'י':                                    # yod that lengthens a vowel
                out += '' if out.endswith('i') else 'i'
                before = 'long' if before == 'short' else before
                continue
            if c == 'ה':
                out += 'h'
                continue
            if not last and c not in 'וש':
                return None
        sound = CONSONANTS[c]
        if c == 'ש' and '\u05c2' in letter.marks:
            sound = 's'
        if c == 'ש' and silent and not last:                # Issachar: the second sin is not said
            continue
        if isinstance(sound, tuple):
            sound = sound[0 if letter.dagesh else 1]
        if last and not first and c in 'חעה' and vowel == 'a' and letter.length == 'short' and before:
            out += ('' if out.endswith('a') else 'a') + sound       # ruach, not rucha
            continue
        if last and c == 'ו' and out.endswith('ai'):
            out = out[:-1]                                  # -av, not -aiv
        out += sound
        if vowel:
            out, before = out + vowel, letter.length
        elif letter.sheva:
            following = letters[i + 1] if not last else None
            closes = (following is None or i + 2 == len(letters) and (following.sheva or following.letter == 'א'
                                                                      and following.vowel is None)
                      or not first and following.dagesh and following.letter in 'בגדכפת')
            if not closes and (first or before in ('long', 'hataf', None)
                               or letter.dagesh and before == 'short' or following.letter == c):
                out, before = out + 'e', 'sheva'
            else:
                before = None
        else:
            before = None
    if out.endswith('oi'):
        out = out[:-1] + 'y'
    if re.search('הִ[%s]*וא[%s]*$' % (MARKS, MARKS), word):    # written hiv', read hi'
        out = re.sub("iv'?$", 'i', out)
    if re.search('[כּ]ּ?ָ[%s]*ל$' % MARKS, word) and len(re.findall('[א-ת]', word)) <= 5:
        out = re.sub('(kh?)al$', r'\1ol', out)               # kol, "all"
    return re.sub('rushal[aie]*m', 'rushalayim', out)


# Names, and two gems, whose qamats is long though the next letter has a sheva: Daryavesh.
LONG_NAMES = {'דריוש', 'צרתן', 'דברת', 'יאתרי', 'צרפת', 'ישפה', 'ברקת'}

# In Aramaic it is long in most words of that shape (amerin, "saying"). These have it short,
# by Strong's number: Osnapar, osparna, chokhmah, kolhon, korse, nogha, honchat, ofyeh, folchan,
# lekovel, sokhletanu, sholtan, Shomrayin, shorshohi, hotkenat, tokpa.
SHORT_ARAMAIC = {620, 629, 2452, 3606, 3764, 5053, 5182, 6074, 6402, 6903, 7924, 7985, 8115, 8330, 8627, 8632}


def mark_short_qamats(hebrew, roots, grammar):
    """The pointed word, its short qamats written as U+05C7. A qamats is short, o, in a
    closed syllable that is not stressed: chokhmah, kodsho. That is one with no meteg, before
    a letter with a sheva, in a noun, an adjective, a Qal infinitive or imperative, or the
    first syllable of a Hophal. It is long before the endings -kha (yadekha; but chokkha,
    ozekha) and -ah, "towards" (artzah)."""
    parts, codes = hebrew.split('\\')[0].split('/'), grammar[1:].split('/')
    if grammar[0] == 'A' and SHORT_ARAMAIC.intersection(roots):
        return re.sub('%s(?=[^א-ת]*[א-ת][^א-ת]*%s)' % (QAMATS, SHEVA), SHORT_QAMATS, ''.join(parts), count=1)
    if len(parts) != len(codes) or grammar[0] == 'A' or 'Sd' in codes:
        return ''.join(parts)
    for i, code in enumerate(codes):
        hophal = code[:2] in ('VH', 'Vu')
        if not (code[0] in 'NA' or code[:3] in ('Vqc', 'Vqv') or hophal):
            continue
        letters = re.findall('[א-ת][^א-ת]*', parts[i])
        bare = ''.join(c[0] for c in letters)
        if bare in LONG_NAMES:
            continue
        for n in range(1 if hophal or bare in ('חק', 'עז') else len(letters) - 2):
            if (QAMATS in letters[n] and METEG not in letters[n] and SHEVA in letters[n + 1]
                    and letters[n + 1][0] not in 'יו'):
                letters[n] = letters[n].replace(QAMATS, SHORT_QAMATS)
        parts[i] = ''.join(letters)
    return ''.join(parts)


def tidy_apostrophes(text):
    """An aleph or ayin is only marked between a letter and a vowel: `re'eh`, `amar`."""
    return re.sub(r"(?<![a-z])'|'(?![aeiou])", '', text)


def sound_key(text):
    """What two transliterations must share to be of the same word. The schemes differ
    in e for a sheva, o for a short qamats, and i for y."""
    text = re.sub("[e']", '', text).replace('o', 'a').replace('y', 'i')
    return text.replace('ii', 'i')


# A sheva that ends its syllable, as the next letter's dagesh shows: yada'ti, not yada'eti.
CLOSED = re.compile('%s[^א-ת]*[בגדכפת][^א-ת]*%s' % (SHEVA, DAGESH))

SYLLABLES = re.compile('[ae]i|[aeiou]')


def syllables(pointed):
    """The fewest and the most syllables of a pointed word: one for each vowel and for "and"
    written u-, and for a sheva perhaps one, but surely at the start (or after u-) and surely not
    at the end."""
    letters, and_u = pointed_letters(pointed), pointed.startswith('ו' + DAGESH)
    vowels = sum(1 for letter in letters if letter.vowel) + and_u
    shevas = [letter.sheva for letter in letters]
    while shevas and shevas[-1]:
        shevas.pop()
    return vowels + any(shevas[:1 + and_u]), vowels + sum(shevas)


def hebrew_translit(hebrew, source, roots, grammar):
    pointed = mark_short_qamats(hebrew, roots, grammar)
    text = unicodedata.normalize('NFC', source).lower()
    text = text.replace('ă', 'a').replace('ō', 'o').replace(HOLAM, '')
    text = re.sub(r'[./·]', '', text).strip('- ').replace('aiy', 'ay').replace('eiy', 'ey')
    text = tidy_apostrophes(text)
    if re.sub('[^א-ת]', '', pointed).endswith('יהוה'):      # twice `hashem` in the source
        prefix = pointed[:pointed.index('י')]
        return (pronounce(prefix) if prefix else '') + 'yahweh'
    if '-' in text:                                         # Kedor-laomer
        return text.replace('-', '').replace("'", '’')
    text = text.replace('rushalim', 'rushalayim')
    if grammar[1:4] in ('Td/', 'Rd/') and QAMATS in hebrew.split('/')[0]:
        text = re.sub('^([hblk]h?)o', r'\1a', text)         # the article, or a preposition with its vowel
    made = pronounce(pointed)
    if made is None or tidy_apostrophes(made) == text:
        return text.replace("'", '’')
    made = tidy_apostrophes(made)
    if 'ך' in pointed:
        text = re.sub('cha$', 'kha', text)
    if HOLAM in pointed:
        text = text.replace('oo', 'o')
    fewest, most = syllables(pointed)
    if sound_key(text) != sound_key(made) or not fewest <= len(SYLLABLES.findall(text)) <= most:
        text = made
    elif LAST_VOWEL.findall(text) == ['o'] and LAST_VOWEL.findall(made) == ['a']:
        kept = 'o' if ends_in_short_qamats(hebrew, grammar) else 'a'
        text, made = LAST_VOWEL.sub(kept, text), LAST_VOWEL.sub(kept, made)
    if (text.replace("'", '') == made.replace("'", '') or SHORT_QAMATS in pointed
            or CLOSED.search(pointed) or HOLAM in pointed and 'o' not in text):
        text = made
    return text.replace("'", '’')


# Nouns and adjectives whose qamats is short, o, before a maqaf: chok, rov, tom ...
SHORT_BEFORE_MAQAF = re.compile('[ובלכה]*(חק|רב|תם|עז|מר|טהר|גדל|סבך)')
KOL = re.compile('[ושבלכמה]*כל')
LAST_VOWEL = re.compile('[aeiou](?=[^aeiou]*$)')


def ends_in_short_qamats(hebrew, grammar):
    """The source reads o for the qamats of many last syllables. It is right only in kol,
    before a maqaf in some nouns and verb forms, and in a verb after "and": vayakom."""
    letters = bare_letters(hebrew)
    maqaf, verb = '־' in hebrew, re.search('V[A-Za-z]([a-z])', grammar)
    if verb:
        return maqaf and verb[1] in 'icjuvw' or letters[0] == 'ו' and verb[1] in 'juw'
    return KOL.fullmatch(letters) or maqaf and SHORT_BEFORE_MAQAF.fullmatch(letters)


def settle_translit(chapters):
    """Where the source transliterates one pointed word in two ways, the commoner is used. A word
    parsed otherwise is another word: shomrah is "guard!" and shamerah "she has guarded"."""
    def points(word):
        return re.sub('[^\u05b0-\u05bc\u05be\u05c1\u05c2\u05c7א-ת]', '', word.original), word.parsing
    ways = collections.defaultdict(collections.Counter)
    for words in chapters.values():
        for word in words:
            ways[points(word)][word.translit] += 1
    for words in chapters.values():
        for i, word in enumerate(words):
            found = ways[points(word)]
            best = max(found, key=lambda way: (found[way], way))
            if found[best] > found[word.translit]:
                words[i] = word._replace(translit=best)


# Hebrew parsing. A code is a language letter (H or A for Aramaic) and a part for
# each prefix, root and suffix: `HR/Ncfsa`. In the output each preposition's part
# carries its letter (`HRb/Ncfsa`) and a few parts are put right (below), so a code
# there says all that its abbreviation does.

PREFIX_LETTERS = {'H9003': 'b', 'H9004': 'k', 'H9005': 'l', 'H9006': 'm'}

# The source parses every "numeral adjective" as `Ac`, and with it words that are not
# numerals at all. By Strong's number, what they are.
NOT_NUMERALS = {}
NOT_NUMERALS.update(dict.fromkeys(
    ('H0310A', 'H0996G', 'H0996H', 'H1004A', 'H1107', 'H1157', 'H5048', 'H5227'), 'R'))
NOT_NUMERALS.update(dict.fromkeys(
    ('H0383', 'H2962', 'H3426', 'H3966', 'H4295', 'H4605', 'H5750', 'H6941', 'H7317'), 'D'))
NOT_NUMERALS.update(dict.fromkeys(('H2270', 'H3520A', 'H3795', 'H7946', 'H8602A'), 'Aa'))

# And in some books it parses the numerals as nouns, `Nc`. One, two ... ten, eleven (H6249), twenty
# ... ninety, seventyfold (H7659), hundred, thousand and ten thousand.
NUMERALS = set('H0259 H8147 H7969 H0702 H2568 H8337 H7651 H8083 H8672 H6240 H6249 H6242 H7970 H0705 H2572 '
               'H8346 H7657 H8084 H8673 H7659 H3967 H0505G H7239'.split())

GENDERS = {'m': 'masculine', 'f': 'feminine', 'b': 'common', 'c': 'common'}
NUMBERS = {'s': 'singular', 'p': 'plural', 'd': 'dual'}
STATES = {'a': 'absolute', 'c': 'construct', 'd': 'definite'}
PERSONS = {'1': '1st person', '2': '2nd person', '3': '3rd person'}

# The source's tables of codes name some Aramaic stems after Hebrew ones. These are the
# usual names: the passives are Hitpeel (הִתְקְטֵל) and Hitpaal (הִתְקַטַּל).
STEMS = {
    'H': dict(q='Qal', N='Niphal', p='Piel', P='Pual', h='Hiphil', H='Hophal', t='Hithpael',
              D='Nithpael', c='Tiphil', u='Hothpaal', v='Hishtaphel'),
    'A': dict(q='Peal', Q='Peil', p='Pael', h='Haphel', a='Aphel', e='Shaphel', H='Hophal',
              P='Hitpaal', M='Hitpaal', i='Hitpeel', u='Hitpeel', v='Ishtaphel')}
VERB_FORMS = {
    'p': ('Perf', 'perfect'), 'q': ('ConsecPerf', 'consecutive perfect'),
    'i': ('Imperf', 'imperfect'), 'w': ('ConsecImperf', 'consecutive imperfect'),
    'u': ('ConjImperf', 'conjunctive imperfect'), 'j': ('Jus', 'jussive'), 'c': ('Cohort', 'cohortative'),
    'v': ('Imp', 'imperative'), 'r': ('Prtcpl', 'participle'), 's': ('PassPrtcpl', 'passive participle')}

# Parts that say nothing beyond themselves.
FIXED_PARTS = {
    'c': ('Conj-w', 'conjunction'), 'Cw': ('Conj-w', 'conjunction'), 'C': ('Conj', 'conjunction'),
    'Tc': ('Conj', 'conjunction'), 'D': ('Adv', 'adverb'), 'R': ('Prep', 'preposition'),
    'Td': ('Art', 'article'), 'Ta': ('Art', 'article'), 'To': ('DirObjM', 'direct object marker'),
    'Tr': ('Pro-r', 'relative pronoun'), 'Tm': ('Pro-dem', 'demonstrative pronoun'),
    'Ti': ('Interrog', 'interrogative particle'), 'Pi': ('Interrog', 'interrogative pronoun'),
    'Tj': ('Interj', 'interjection'), 'Tn': ('Adv-NegPrt', 'negative particle'),
    'Sd': ('Dir-h', 'directional he'), 'Sh': ('Parag-h', 'paragogic he'), 'Sn': ('Parag-n', 'paragogic nun'),
    'Npm': ('N-proper-ms', 'proper noun, masculine'), 'Npf': ('N-proper-fs', 'proper noun, feminine'),
    'Npl': ('N-proper', 'proper noun, place'), 'Npt': ('N-proper', 'proper noun, title')}


def is_absolute(letters, gloss, grammar):
    """True for an infinitive absolute that the source parses as a construct. Its gloss tells:
    `surely <bless>` stresses the same verb beside it, and a construct is `<of> to walk`. Three
    have the form of a construct, and stay one."""
    return (re.fullmatch('H(?:(?:C|c|Ti)/)?V[A-Za-z]cc', grammar) and re.match(r'\w[^<]*<', gloss.split('/')[-1].strip())
            and letters not in ('חבל', 'היות', 'נגלות'))


def hebrew_parsing(row, hebrew, gloss, strongs, grammar, expansions):
    """(code, abbreviation, description) of a whole word."""
    language, parts, letters = grammar[0], grammar[1:].split('/'), bare_letters(hebrew)
    tags = re.sub(r'[{}+ ]', '', strongs.split('\\')[0]).split('/')
    if len(parts) != len(tags):
        raise BuildError('grammar and Strong\'s do not match in %s' % row.f[0])
    for part in parts:
        if (language + part) not in expansions:
            raise BuildError('no expansion for %s%s in %s' % (language, part, row.f[0]))
    parts = [settled_part(p, t, parts[i + 1] if i + 1 < len(parts) else '')
             for i, (p, t) in enumerate(zip(parts, tags))]
    if is_absolute(letters, gloss, grammar):
        parts[-1] = parts[-1][:2] + 'aa'
    if tags[-1] == 'H0259' and letters.endswith('אחד'):
        parts[-1] = parts[-1].replace('f', 'm')             # אֶחָד is masculine; אַחַת is the feminine
    if language == 'A' and parts[-1] == 'Sp3fs' and ARAMAIC_HIS.search(hebrew.split('\\')[0]):
        parts[-1] = 'Sp3ms'
    named = [hebrew_part(language, part) for part in parts]
    # Prefixes are one group, `Conj-w, Prep-l, Art | N-ms`, as in printed interlinears.
    prefix_count = 0
    while prefix_count < len(parts) - 1 and tags[prefix_count] in PREFIX_TAGS:
        prefix_count += 1
    groups = [', '.join(a for a, _ in named[:prefix_count])] if prefix_count else []
    groups += [a for a, _ in named[prefix_count:]]
    description = ' + '.join(d for _, d in named)
    description = 'Aramaic ' + description if language == 'A' else description[0].upper() + description[1:]
    return language + '/'.join(parts), ' | '.join(groups), description


ARAMAIC_HIS = re.compile('\u05b5[^א-ת]*ה[^א-ת]*\u05bc[^א-ת]*$')     # ־ֵהּ is "his", ־ַהּ "her"
PREFIX_TAGS = {'H900%d' % n for n in range(1, 10)}


def settled_part(part, tag, following):
    """One part of the grammar, put right where the prefix's own Strong's code or the
    word shows it to be another thing, and with a preposition's letter added."""
    if tag == 'H9008':
        return 'Ti'                                         # the interrogative he, twice called an article
    if tag in PREFIX_LETTERS and part in ('R', 'Rd', 'Td'):
        article = part != 'R' and not following.startswith('S')
        return 'R' + PREFIX_LETTERS[tag] + ('d' if article else '')
    if part == 'Rd':
        return 'R'
    if part == 'C' and tag in ('H9001', 'H9002'):
        return 'Cw'
    if part == 'To' and tag.startswith('H0854'):
        return 'R'                                          # "with": מֵאֵת, "from with"
    if part.startswith('Nc') and tag in NUMERALS:
        return 'A' + part[1:]
    if part.startswith('Ac') and tag in NOT_NUMERALS:
        kind = NOT_NUMERALS[tag]
        return kind + part[2:] if kind == 'Aa' else kind
    return part


def hebrew_part(language, part):
    """(abbreviation, description) of one part."""
    if part in FIXED_PARTS:
        return FIXED_PARTS[part]
    if part[0] == 'R':
        article = part.endswith('d')
        return ('Prep-' + part[1] + (', Art' if article else ''),
                'preposition' + (' + article' if article else ''))
    if part[0] in 'PS' and part[1] == 'p':
        person, gender, number = part[2:5]
        gender = 'b' if person == '1' else gender           # the first person has no gender
        short = person + ('c' if gender == 'b' else gender) + number
        words = '%s %s %s' % (PERSONS[person], GENDERS[gender], NUMBERS[number])
        return ('Pro-' + short, 'personal pronoun, ' + words) if part[0] == 'P' else (short, 'suffix, ' + words)
    if part[0] in 'NA':
        kind = part[:2]
        name, words = {'Nc': ('N', 'noun'), 'Ng': ('N', 'noun'), 'Nt': ('N', 'noun'), 'Aa': ('Adj', 'adjective'),
                       'Ac': ('Number', 'number'), 'Ao': ('Number', 'ordinal number')}[kind]
        short, long = gender_number_state(part[2:5])
        extra = {'Ng': ', name of a people', 'Nt': ', title'}.get(kind, '')
        return '%s-%s%s' % (name, 'o' if kind == 'Ao' else '', short), '%s, %s%s' % (words, long, extra)
    if part[0] == 'V':
        stem, form, rest = STEMS[language][part[1]], part[2], part[3:]
        if part[2:] in ('cc', 'aa'):
            name, words = {'cc': ('Inf', 'infinitive construct'), 'aa': ('InfAbs', 'infinitive absolute')}[part[2:]]
            return 'V-%s-%s' % (stem, name), 'verb, %s %s' % (stem, words)
        name, words = VERB_FORMS[form]
        if form in 'rs':
            short, long = gender_number_state(rest)
            return 'V-%s-%s-%s' % (stem, name, short), 'verb, %s %s, %s' % (stem, words, long)
        person, gender, number = rest
        return ('V-%s-%s-%s' % (stem, name, rest),
                'verb, %s %s, %s %s %s' % (stem, words, PERSONS[person], GENDERS[gender], NUMBERS[number]))
    raise BuildError('no abbreviation for the Hebrew grammar part %s' % part)


def gender_number_state(code):
    gender, number, state = code
    return (('c' if gender == 'b' else gender) + number + ('' if state == 'a' else state),
            '%s %s %s' % (GENDERS[gender], NUMBERS[number], STATES[state]))


# ---------------------------------------------------------------- the New Testament

# Column 5 lists the editions that have a row's main reading (`NA28+Tyn+TR+Byz`) and
# column 6 the readings of the others (`<Greek> (t=<translit>) <gloss> - <tags> in: TR+Byz`,
# several divided by a broken bar). `KJV` is the source's mark for the places where the
# English follows other Greek than the edition it calls TR (Scrivener's, of 1894).
KJV_TEXT = ('KJV', 'TR')
READING = re.compile(r'^(?P<greek>.*?) \((?:[A-Za-z]=)?.*?\) (?P<gloss>.*?) - '
                     r'(?P<tags>[GH]\d+\S*=\S+(?: \+ [GH]\d+\S*=\S+)*) in: (?P<editions>\S+)$')
TRAILING = re.compile(r'(?: —|[.,;:·!?])+$')
ACUTE, GRAVE, CIRCUMFLEX = '\u0301', '\u0300', '\u0342'
ACCENTS = ACUTE, GRAVE, CIRCUMFLEX
SYLLABLE = re.compile('(?:[αεου]ι|[αεοη]υ|[αεηιουω])(?![\u0300-\u036f]*\u0308)[\u0300-\u036f]*|[ιυ][\u0300-\u036f]*', re.I)

# A row can say that an edition has its word in another place: `TR»3` is three rows
# further on, `TR«3` three rows further back. `»1` also stands where the edition writes
# the word and the next as one (`μή γε`, μήγε). Those are left as two, in place.
WRITTEN_AS_ONE = {('μη', 'γε'), ('μη', 'πωσ'), ('ει', 'πωσ'), ('αρα', 'γε'), ('ει', 'γε'), ('τα', 'νυν'), ('απ', 'αρτι')}
TENS = ('εικοσι', 'εβδομηκοντα', 'ογδοηκοντα', 'ενενηκοντα')

# Words that lean on the one before, which then keeps or gains an acute at its end. This is all
# of them, whether or not the text needs each.
ENCLITICS = {
    'μου', 'μοι', 'με', 'σου', 'σοι', 'σε', 'τε', 'γε', 'τοι', 'περ', 'ποτε', 'που', 'πωσ', 'πω',
    'ειμι', 'εστιν', 'εστι', 'εσμεν', 'εστε', 'εισιν', 'εισι', 'φημι', 'φησιν', 'φησι', 'φασιν',
    'τισ', 'τι', 'τινοσ', 'τινι', 'τινα', 'τινεσ', 'τινων', 'τισιν', 'τινασ'}

LETTERS = {
    'α': 'a', 'β': 'b', 'γ': 'g', 'δ': 'd', 'ε': 'e', 'ζ': 'z', 'η': 'ē', 'θ': 'th', 'ι': 'i', 'κ': 'k',
    'λ': 'l', 'μ': 'm', 'ν': 'n', 'ξ': 'x', 'ο': 'o', 'π': 'p', 'ρ': 'r', 'σ': 's', 'ς': 's', 'τ': 't',
    'υ': 'u', 'φ': 'ph', 'χ': 'ch', 'ψ': 'ps', 'ω': 'ō'}


class GreekWord:
    """A word of the KJV's Greek while its verse is put together. `at` is where it stands,
    in rows; `tags` its `G1510=V-PAI-3S`, more than one where two words are written as one."""

    def __init__(self, number, at, verse, greek, gloss, tags, alternatives, own_text):
        self.number, self.at, self.verse = number, at, verse
        self.greek, self.gloss, self.tags, self.alternatives = greek, gloss, tags, alternatives
        self.own_text = own_text        # False if not in the main text (NA28) at this row
        self.untouched, self.next_row = False, None     # as in the main text, and the row after it there


def plain_greek(text):
    """Letters only, unaccented, for comparing."""
    text = unicodedata.normalize('NFD', text.lower())
    return ''.join(c for c in text if 'α' <= c <= 'ω').replace('ς', 'σ')


def tidy_greek(text):
    """NFC, less the source's editorial signs (paragraph ¶, doubtful passages [[ ]], ¬)."""
    return squeeze(unicodedata.normalize('NFC', re.sub(r'[¶¬\[\]]', '', text)))


def main_greek(row):
    """Column 1 is `λόγου (logou)`."""
    return tidy_greek(re.match(r'^(.*) \(.*\)$', row.f[1])[1])


def tidy_gloss(text):
    """Less the verse number some glosses begin with: `[11] Cretans`, `{14.24} To Him`."""
    return mend_gloss(squeeze(re.sub(r'^(\[[\d.]+\]|\(\d+\)|\{[\d.]+\}) ', '', text)))


def split_trailing(text):
    m = TRAILING.search(text)
    return (text[:m.start()], m[0]) if m else (text, '')


def editions(text):
    """{edition: None, or (direction, places)} for `NA28+TR»2+Byz`."""
    found = {}
    for item in text.split('+'):
        m = re.match(r'^([^»«]+)(?:([»«])([\d.]+))?', item)
        if m:
            found[m[1]] = (m[2], m[3]) if m[2] else None
    return found


def of_kjv(listed):
    """Where the KJV's text has the word: (True, its move or None), or (False, None)."""
    present = [e for e in ('TR', 'KJV') if e in listed]
    return (True, next((listed[e] for e in present if listed[e]), None)) if present else (False, None)


def kjv_reading(row):
    """(Greek, gloss, tags, move) of the word this row gives the KJV's text, or None."""
    f = row.f
    listed = editions(f[5])
    present, move = of_kjv(listed)
    if present:
        # `K` only in brackets, and the word moved forward: it is there, but as the first
        # part of the next row's TR reading (διὰ before διαπαντός). It is not a word more.
        outside = re.sub(r'\([^)]*\)', '', row.kind).lower()
        if 'k' not in outside and 'k' in row.kind.lower() and move and move[0] == '»':
            return None
        greek, gloss, tags = main_greek(row), tidy_gloss(f[2]), f[3]
    else:
        for text in f[6].split('¦'):
            m = READING.match(text.strip())
            present, move = of_kjv(editions(m['editions'])) if m else (False, None)
            if present:
                break
        else:
            return None
        greek = tidy_greek(m['greek']) + split_trailing(main_greek(row))[1]
        gloss, tags = tidy_gloss(m['gloss']), m['tags']
        if not TRAILING.search(gloss):
            gloss += split_trailing(tidy_gloss(f[2]))[1]
    # Column 7: another spelling of the same word (`TR+Byz: εὐθέως ;`).
    for text in f[7].split(' ; '):
        who, colon, spelling = text.partition(': ')
        present, spelled_move = of_kjv(editions(who.strip().lstrip('+'))) if colon else (False, None)
        if present:
            greek = tidy_greek(spelling.strip(' ;')) + split_trailing(greek)[1]
            move = move or spelled_move
    # Ἱεροσόλυμα is a neuter plural, G2414; the other form of the name is neither. The source
    # mostly has that with a smooth breathing.
    if plain_greek(greek) == 'ιερουσαλημ':
        greek = greek.replace('Ἱ', 'Ἰ')
        tags = re.sub(r'G24(?:14|19)=N-([AD])PN', r'G2419=N-\1SF', tags)
    return greek, gloss, tags, move


# What each action of nt_corrections.tsv needs: how many rows, and which of the Greek (g), the
# gloss (e) and the tags (t) it must have (capitals) and may have.
ACTIONS = {'order': ('many', ''), 'drop': ('any', ''), 'include': ('any', ''), 'replace': ('one', 'get'),
           'verse': ('any', 'G'), 'add': ('one', 'GET'), 'spell': ('none', 'GE'), 'split': ('one', 'gEt')}


def greek_corrections():
    """{file verse: [(action, place, Greek, gloss, tags)]} from nt_corrections.tsv."""
    corrections = collections.OrderedDict()
    for cells in table_lines(NT_CORRECTIONS, 6):
        verse, action, place, *columns = [unicodedata.normalize('NFC', cell) for cell in cells]
        if action not in ACTIONS:
            raise BuildError('%s: %s is not an action' % (NT_CORRECTIONS, action))
        rows, needs = ACTIONS[action]
        place = [int(n) for n in place.split()]
        have = ''.join(name for name, cell in zip('get', columns) if cell)
        if (not {'none': len(place) == 0, 'one': len(place) == 1, 'any': place, 'many': len(place) > 1}[rows]
                or len(set(place)) < len(place) or (verse == '*') != (action == 'spell')
                or not set(have) <= set(needs.lower()) or not {n.lower() for n in needs if n.isupper()} <= set(have)
                or action == 'replace' and not have):
            raise BuildError('%s: a line with too much or too little: %s' % (NT_CORRECTIONS, ' '.join(cells)))
        corrections.setdefault(verse, []).append((action, place) + tuple(columns))
    return corrections


def corrected_verse(rows, corrections):
    """The words of one verse of the file, once each of its corrections has been shown to
    change them."""
    def said(words):
        return [(w.verse, w.greek, w.gloss, w.tags, w.alternatives) for w in words]
    words = greek_verse(rows, corrections)
    for i, correction in enumerate(corrections):
        try:
            without = greek_verse(rows, corrections[:i] + corrections[i + 1:])
        except BuildError:                                  # the others need this one
            continue
        if said(without) == said(words):
            raise BuildError('%s: %s changes nothing: %s' % (NT_CORRECTIONS, rows[0].f[0], (correction,)))
    return words


def greek_verse(rows, corrections):
    """The KJV's Greek words of one verse of the file, in the KJV's order."""
    by = collections.defaultdict(dict)
    for action, place, greek, gloss, tags in corrections:
        if action in ('order', 'add'):
            continue
        for number in place:
            if any(number in by[other] and {action, other} != {'include', 'replace'} for other in list(by)):
                raise BuildError('%s: two corrections to row %d' % (rows[0].f[0], number))
            by[action][number] = greek, gloss, tags
    known = {row.number for row in rows}
    for action, place, *_ in corrections:
        if not set(place) <= known | {0}:
            raise BuildError('%s: a correction names a row that is not there: %s' % (rows[0].f[0], place))

    words = []
    for row in rows:
        f = row.f
        reading = kjv_reading(row)
        if row.number in by['include']:
            if reading and reading[0] == main_greek(row):
                raise BuildError('%s: nothing to include' % f[0])
            reading = main_greek(row), tidy_gloss(f[2]), f[3], None
        if not reading and any(row.number in by[action] for action in ('drop', 'replace', 'verse', 'split')):
            raise BuildError('%s: a correction to a row that is not in the text' % f[0])
        if row.number in by['drop'] or not reading:
            hand_on_punctuation(words, row, rows)
            continue
        greek, gloss, tags, move = reading
        alternatives = strongs_numbers(f[12])
        if row.number in by['replace']:
            new = by['replace'][row.number]
            greek, gloss, tags = new[0] or greek, new[1] or gloss, new[2] or tags
            if new[2]:
                alternatives = []
        m = re.search(r'\[(\d+)\.(\d+)\]', row.other)       # the KJV's own verse number
        verse = (int(m[1]), int(m[2])) if m else (row.chapter, row.verse)
        if row.number in by['verse']:
            verse = tuple(int(n) for n in by['verse'][row.number][0].split('.'))
        word = GreekWord(row.number, place_of(row.number, move), verse, greek, gloss, tags.split(' + '),
                         alternatives, 'NA28' in editions(f[5]))
        word.untouched = word.own_text and greek == main_greek(row)
        word.next_row = next((r.number for r in rows if r.number > row.number and 'NA28' in editions(r.f[5])), None)
        words.append(word)

    for word, following in zip(words, words[1:]):
        pair = plain_greek(word.greek), plain_greek(following.greek)
        if word.at == word.number + 1.5 and following.number == word.number + 1 and (
                pair in WRITTEN_AS_ONE or pair[0] in TENS and pair[1][:2] in ('εν', 'τε', 'εξ', 'πε')):
            word.at = word.number
    in_file_order = list(words)
    words.sort(key=lambda w: (w.at, w.number))
    for action, place, *_ in corrections:
        if action == 'order':                               # these rows, in the places they hold between them
            named = {w.number: w for w in words}
            slots = [i for i, w in enumerate(words) if w.number in place]
            if len(slots) != len(place):
                raise BuildError('%s: an order names a row that is not in the text' % rows[0].f[0])
            for slot, number in zip(slots, place):
                words[slot] = named[number]
    settle_punctuation(in_file_order, words)

    for number, (greek, glosses, tags) in by['split'].items():
        at = next(i for i, w in enumerate(words) if w.number == number)
        words[at:at + 1] = split_word(words[at], greek, glosses, tags)
    after = {}
    for action, place, greek, gloss, tags in corrections:
        if action == 'add':
            anchor = after.get(place[0])
            if place[0] and not anchor:
                anchor = next((w for w in reversed(words) if w.number == place[0]), None)
            if place[0] and not anchor:
                raise BuildError('%s: a word to add after row %d, which is not in the text' % (rows[0].f[0], place[0]))
            verse = anchor.verse if anchor else words[0].verse
            word = GreekWord(0, 0, verse, greek, gloss, tags.split(' + '), [], False)
            words.insert(words.index(anchor) + 1 if anchor else 0, word)
            after[place[0]] = word
    for word in words:
        if ' ' in word.greek and word.number not in by['split']:
            raise BuildError('%s: "%s" is several words, and no correction divides it' % (rows[0].f[0], word.greek))
    return words


def place_of(number, move):
    """Where a word stands, in rows, given its `»n` or `«n`: after the row it moves past.
    `«1` is just before the word it follows in the file."""
    if not move:
        return number
    if move[1] == '1' and move[0] == '«':
        return number - 1.25
    return number + (1 if move[0] == '»' else -1) * int(move[1]) + 0.5


def split_word(word, greek, glosses, tags):
    """The separate words of a reading that has several. The correction gives each its
    gloss, and its tags where the source has them in another order."""
    core, punctuation = split_trailing(greek or word.greek)
    parts, glosses = core.split(' '), [g.strip() for g in glosses.split('|')]
    tags = [t.strip() for t in tags.split('|')] if tags else word.tags
    if len(glosses) == 1:                                   # one word to the reader: ὅ τι
        return [GreekWord(word.number, word.at, word.verse, greek or word.greek, glosses[0],
                          tags, word.alternatives, word.own_text)]
    if not len(parts) == len(glosses) == len(tags):
        raise BuildError('cannot divide %s' % word.greek)
    parts[-1] += punctuation
    return [GreekWord(word.number, word.at, word.verse, p, g, [t], word.alternatives, word.own_text)
            for p, g, t in zip(parts, glosses, tags)]


def hand_on_punctuation(words, row, rows):
    """A word of the main text that is not in the KJV's takes its full stop or comma with
    it. The word before gets it, unless the KJV has another word here."""
    if not words or 'NA28' not in editions(row.f[5]) or not words[-1].own_text:
        return
    mark = split_trailing(main_greek(row))[1]
    following = next((r for r in rows if r.number > row.number and kjv_reading(r)), None)
    if not mark or following and 'NA28' not in editions(following.f[5]):
        return
    before = words[-1]
    core, had = split_trailing(before.greek)
    if not had or had == ',':
        before.greek = with_accent(core, ACUTE) + mark
        before.gloss = split_trailing(before.gloss)[0] + (split_trailing(tidy_gloss(row.f[2]))[1] or mark.replace('·', ';'))


def settle_punctuation(before, after):
    """Words that change places leave their punctuation where it was. In each shortest run
    of words that only changes order within itself, what followed the last word of the old
    order follows the last of the new."""
    position = {id(w): i for i, w in enumerate(after)}
    start = furthest = 0
    for i, word in enumerate(before):
        furthest = max(furthest, position[id(word)])
        if furthest == i:
            old, new = before[i], after[i]
            if old is not new and start < i:
                (old_core, old_mark), (new_core, new_mark) = split_trailing(old.greek), split_trailing(new.greek)
                if old_mark:
                    old_gloss, old_end = split_trailing(old.gloss)
                    new_gloss, new_end = split_trailing(new.gloss)
                    old.greek, old.gloss = old_core + new_mark, old_gloss + new_end
                    new.greek, new.gloss = new_core + old_mark, new_gloss + old_end
            start = i + 1


def with_accent(core, accent):
    """The word with this accent, acute or grave, on its last syllable, if it has either
    there. A second accent (ἰσχυρότερός μου) is dropped where it would be grave."""
    text = unicodedata.normalize('NFD', core)
    vowels = [i for i, c in enumerate(text) if c.lower() in 'αεηιουω']
    if not vowels:
        return core
    head, tail = text[:vowels[-1]], text[vowels[-1]:]
    if accent == GRAVE and any(a in head for a in ACCENTS):
        accent = ''
    return unicodedata.normalize('NFC', head + tail.replace(ACUTE, accent).replace(GRAVE, accent))


def with_second_accent(core):
    """ἄνθρωπος before τις is ἄνθρωπός, and οὗτος before ἐστιν is οὗτός: a word gains an
    acute on its last syllable if its own accent is an acute two syllables before that one,
    or a circumflex on the syllable before it."""
    text = unicodedata.normalize('NFD', core)
    syllables = list(SYLLABLE.finditer(text))
    accents = [next((a for a in ACCENTS if a in s[0]), '') for s in syllables[-3:]]
    if accents == [ACUTE, '', ''] or accents[-2:] == [CIRCUMFLEX, '']:
        at = syllables[-1].end()
        return unicodedata.normalize('NFC', text[:at] + ACUTE + text[at:])
    return core


def without_last_accent(greek):
    core, mark = split_trailing(greek)
    return with_accent(core, '') + mark


def is_enclitic(word):
    """`τί`, "what", is not one: its tag is I-, not X-."""
    return plain_greek(word.greek) in ENCLITICS and not word.tags[0].split('=')[1].startswith('I')


def has_accent(greek):
    return any(a in unicodedata.normalize('NFD', greek) for a in ACCENTS)


def settle_accents(words):
    """An accent on the last syllable is grave in running text and acute at a stop or
    before an enclitic. Reordering and other readings change which. Neighbours that stand
    as they do in the file keep what it gives them."""
    for before, word, following, third in zip([None] + words, words, words[1:] + [None], words[2:] + [None, None]):
        core, mark = split_trailing(word.greek)
        plain = plain_greek(core)
        accents = [c for c in unicodedata.normalize('NFD', core.split(' ')[-1]) if c in ACCENTS]    # Μαρὰν ἀθά
        if core.endswith('᾽') or not accents:
            continue
        if mark:
            word.greek = with_accent(core, ACUTE if len(accents) < 2 else '') + mark
        elif word.untouched and (following is None or following.untouched and word.next_row == following.number):
            continue
        elif following is None:
            word.greek = with_accent(core, ACUTE if len(accents) < 2 else '')
        elif plain in ('τισ', 'τι') and with_accent(core, GRAVE) != core:
            continue                                        # τίς and τί, "who" and "what", keep theirs
        elif is_enclitic(following) and (not has_accent(following.greek) or with_accent(core, GRAVE) != core):
            word.greek = with_second_accent(with_accent(core, ACUTE))
            if not (third and is_enclitic(third)):          # οἶκόν ἐστίν before τι: οἶκόν ἐστιν
                following.greek = without_last_accent(following.greek)
        else:
            article = plain in ('ο', 'η', 'οι', 'αι') and word.tags[0].split('=')[1][0] == 'T'
            bare = article or plain in ('ει', 'ωσ', 'ου', 'ουκ', 'ουχ')     # οἵ τε, but οἱ δὲ
            bare = bare or is_enclitic(word) and before and with_accent(before.greek, GRAVE) != before.greek
            word.greek = with_accent(core, '' if bare else GRAVE)


def new_testament(texts, kjv):
    """{(book, chapter): [Word]} and {parsing code: (abbreviation, description)}."""
    corrections = greek_corrections()
    expansions = expansion_table(texts, 'TEGMC')
    file_verses = collections.OrderedDict()
    for row in word_rows(texts, 'TAGNT'):
        file_verses.setdefault((row.book, row.chapter, row.verse), []).append(row)
    spellings = corrections.pop('*', [])
    spelling = {wrong: right for _, _, wrong, right, _ in spellings}
    if len(spelling) < len(spellings) or any(wrong == right for wrong, right in spelling.items()):
        raise BuildError('%s: a slip that stands twice, or is no slip' % NT_CORRECTIONS)
    unused = set(corrections) - {'%s.%d.%d' % key for key in file_verses}
    if unused:
        raise BuildError('corrections for verses that are not there: %s' % sorted(unused))

    verses = collections.OrderedDict()                      # by the KJV's own numbers
    for (book, chapter, verse), rows in file_verses.items():
        for word in corrected_verse(rows, corrections.get('%s.%d.%d' % (book, chapter, verse), [])):
            verses.setdefault((kjv.osis[book],) + word.verse, []).append(word)

    chapters, parsings, used = collections.OrderedDict(), {}, set()
    for key in sorted(verses, key=lambda k: (kjv.books.index(k[0]), k[1], k[2])):
        words = verses[key]
        for word in words:
            core, mark = split_trailing(word.greek)
            if core in spelling:
                word.greek, word.untouched = spelling[core] + mark, False
                used.add(core)
        settle_accents(words)
        tagged = kjv.greek(key)
        for before, word, following in zip([None] + words, words, words[1:] + [None]):
            code, abbreviation, description = greek_parsing(before, word, kjv, expansions)
            parsings[code] = abbreviation, description
            chapters.setdefault(key[:2], []).append(Word(
                key[2], word.greek, greek_translit(word.greek), word.gloss,
                greek_links(before, word, following, tagged, kjv), code))
        if key in kjv.red:
            chapter = chapters[key[:2]]
            chapter[-len(words):] = words_of_christ(kjv.red[key], chapter[-len(words):])
    if used != set(spelling):
        raise BuildError('slips that are not in the text: %s' % sorted(set(spelling) - used))
    return chapters, parsings


def greek_translit(greek):
    """The source's own scheme (`ho logos`, `angelos`), applied to every word, because the
    source leaves it out for some readings and drops the h of ἵνα and others."""
    letters = []                                            # [letter, has a rough breathing]
    for c in unicodedata.normalize('NFD', greek):
        if c == '\u0314' and letters:
            letters[-1][1] = True
        elif not unicodedata.combining(c):
            letters.append([c, False])
    out = ''
    for i, (c, rough) in enumerate(letters):
        low = c.lower()
        if low not in LETTERS:
            elided = c == '᾽' and letters[i - 1][0] != 'ς'     # not the sign after a numeral
            out += '’' if elided else ' ' if c == ' ' else ''
            continue
        sound = LETTERS[low]
        if low == 'γ' and i + 1 < len(letters) and letters[i + 1][0].lower() in 'γκξχ':
            sound = 'n'
        elif low == 'ρ' and rough and i == 0:
            sound = 'rh'
        out += sound if c == low else sound[0].upper() + sound[1:]
    if any(rough and c.lower() != 'ρ' for c, rough in letters):
        out = 'H' + out[0].lower() + out[1:] if out[0].isupper() else 'h' + out
    return out


# Numbers the KJV gives these forms. The source has them on some rows only.
FORM_NUMBERS = {'μονον': 3440, 'τουτων': 5130, 'αρα': 687, 'ερεισ': 2046, 'περισσοτερον': 4053,
                'πρωτον': 4412, 'ιουδα': 2448}


def greek_links(before, word, following, tagged, kjv):
    """The Strong's links of a word, given its neighbours and the KJV module's Greek of
    the verse (`tagged`).

    The KJV's own tagging wins, so that the entry a word opens and "Find all occurrences"
    agree with the KJV's words. But only the number it gives this very form: here, or if
    it has not the form here, elsewhere. The source lists other numbers beside a word's
    own (G3778, "this", for αὐτοῦ, "of him"), and the verse may have one of them for
    another word."""
    form, lexicon = plain_greek(word.greek), kjv.lexicon['G']
    primary = [strongs_numbers(tag)[0] for tag in word.tags]
    others = [n for tag in word.tags for n in strongs_numbers(tag.rsplit('=', 1)[0])[1:]] + word.alternatives
    others += [FORM_NUMBERS[form]] if form in FORM_NUMBERS else []
    own = [n for n in (primary if len(primary) == 1 else []) + others if n in lexicon]
    here = {number for tagged_form, number in tagged if tagged_form == form}
    # The KJV module may write the word as one with its neighbour: μήπως for μή πως.
    joined = [plain_greek(before.greek) + form] if before else []
    joined += [form + plain_greek(following.greek)] if following else []
    joined = {number for tagged_form, number in tagged if tagged_form in joined}
    elsewhere = kjv.numbers_of_form[form]
    for numbers in here, joined, elsewhere:
        for number in own:
            if number in numbers:
                return [link('G', number)]
    # The source numbers some words as the KJV never does: οἶδα is G6063 there, which no
    # lexicon has, and G1492 in the KJV. So with two words written as one: κἀγώ is G2504.
    if elsewhere:
        number, places = elsewhere.most_common(1)[0]
        if (places >= 0.9 * sum(elsewhere.values()) and number not in primary
                and (number in here or not {n for _, n in tagged} & set(primary))):
            return [link('G', number)]
    if len(primary) > 1 and own:
        return [link('G', own[0])]                          # ἱνατί, which the KJV has as two
    if not lexicon.issuperset(primary):
        raise BuildError('no entry for %s (%s)' % (word.greek, ' + '.join(word.tags)))
    return [link('G', n) for n in primary]


# Greek parsing. The codes are Robinson's, with the source's additions.

CASES = {'N': 'nominative', 'G': 'genitive', 'D': 'dative', 'A': 'accusative', 'V': 'vocative'}
GREEK_KINDS = {
    'N': 'noun', 'A': 'adjective', 'T': 'article', 'P': 'personal pronoun', 'S': 'possessive pronoun',
    'R': 'relative pronoun', 'D': 'demonstrative pronoun', 'C': 'reciprocal pronoun',
    'F': 'reflexive pronoun', 'I': 'interrogative pronoun', 'K': 'correlative pronoun',
    'Q': 'correlative or interrogative pronoun', 'X': 'indefinite pronoun', 'ADV': 'adverb',
    'CONJ': 'conjunction', 'COND': 'conditional conjunction', 'PREP': 'preposition', 'PRT': 'particle',
    'INJ': 'interjection'}
TENSES = {'P': 'present', 'I': 'imperfect', 'F': 'future', 'A': 'aorist', 'R': 'perfect', 'L': 'pluperfect'}
VOICES = {'A': 'active', 'M': 'middle', 'P': 'passive', 'E': 'middle or passive', 'D': 'middle deponent',
          'O': 'passive deponent', 'N': 'middle or passive deponent'}
MOODS = {'I': 'indicative', 'S': 'subjunctive', 'O': 'optative', 'M': 'imperative'}
# The part after the inflection. Names first: the source marks what kind a name is.
ENDINGS = {
    'P': 'name of a person', 'L': 'name of a place', 'T': 'title', 'LG': 'name of a people',
    'PG': 'name of a people', 'C': 'comparative', 'S': 'superlative',
    'N': 'negative', 'I': 'interrogative', 'ATT': 'Attic form', 'ABB': 'written in numerals',
    'LI': 'name of a letter', 'HEB': 'Hebrew word', 'ARAM': 'Aramaic word', 'K': 'joined with καί'}

# Verb forms the source calls "second" aorists, perfects or, once, a "second" present, where
# neither other text of the KJV's Greek does: they are formed like ἔλυσα and ἐλύθην.
NOT_SECOND = set(
    'εγνωσθη εσπαρμενον επεγνωσθην καθελω κατειληφθη κατηχθημεν οψησθε '
    'αναστησασ ανεστρεψεν ανεωγμενασ ανεωγμενησ ανεωγμενον ανεωγμενοσ απεδωκεν απενεχθηναι απεστησεν '
    'απεστρεψεν αφαιρησει εγενηθη εγενηθημεν εγενηθησαν εγενηθητε εγραψα εγραψαν εγραψατε εγραψεν '
    'εισενεγκησ εκρυψα εκρυψαν εκρυψεν εξαπεστειλαν εξαπεστειλεν επεθηκαν επεθηκεν επεστρεψα '
    'επεστρεψαν επεστρεψατε επεστρεψεν εστησεν εστρεψεν ευρεθεισ ευρεθημεν ευρεθην ευρεθηναι '
    'ευρεθησαν ηνοιξεν ηρπασεν ηρπασθη κατεαξαν παραστησαι παραστησατε παρειναι παρεισεδυσαν '
    'περιετμηθητε προεγραψα προσεθηκεν προσενεγκασ προσενεγκη προσενεχθεισ υπεταξασ υπεταξεν '
    'υποταξαι υποταξαντα υποταξαντι υποταξαντοσ'.split())

# Two words written as one, by the tags of their parts: the code of the whole.
WHOLE_WORDS = {
    'P-1NS + CONJ': 'P-1NS-K', 'P-1DS + CONJ': 'P-1DS-K', 'P-1AS + CONJ': 'P-1AS-K', 'D-NPM + CONJ': 'D-NPM-K',
    'CONJ + ADV': 'ADV-K', 'CONJ + COND': 'COND-K', 'PRT-N + ADV': 'ADV-N', 'PRT-N + PRT': 'ADV-N',
    'PRT + ADV': 'ADV', 'PREP + ADV': 'ADV', 'PREP + PREP + ADV': 'ADV', 'PREP + A-APF': 'ADV',
    'CONJ + I-NSN': 'ADV-I', 'COND + CONJ': 'COND', 'CONJ + PRT': 'CONJ', 'CONJ + PRT + PRT': 'CONJ',
    'PREP + N-ASN': 'N-ASN', 'A-NUI + A-NPM': 'A-NPM'}


# Words the source sometimes parses as prepositions, which they never are, by Strong's number:
# ἵνα, ὅπου, ὅτε, ὅταν, ὅθεν; ὡσεί and ὅμως.
NOT_PREPOSITIONS = {2443: 'CONJ', 3699: 'CONJ', 3753: 'CONJ', 3752: 'CONJ', 3606: 'CONJ', 5616: 'ADV', 3676: 'ADV'}


def greek_code(before, word):
    """The one code of a word, given the word before it."""
    form = plain_greek(word.greek)
    codes = [tag.rsplit('=', 1)[1] for tag in word.tags]
    if len(codes) == 1:
        number = strongs_numbers(word.tags[0])[0]
        if codes[0] == 'PREP' and number in NOT_PREPOSITIONS:
            return NOT_PREPOSITIONS[number]
        if number == 5315 and codes[0].startswith('V-A'):
            return 'V-2' + codes[0][2:]                     # φαγεῖν is a second aorist
        if form in NOT_SECOND and codes[0].startswith('V-2'):
            return 'V-' + codes[0][3:]
        if codes[0] == 'S-1SGSN' and form == 'εμου' and not (before and before.tags[-1].startswith('G3588=')):
            return 'P-1GS'                                  # "of me": the pronoun, not τοῦ ἐμοῦ, "my"
        if word.tags[0].startswith('G6063=V-P'):
            return 'V-R' + codes[0][3:]                     # οἶδα is a perfect, as the source mostly says
        return codes[0]
    joined = ' + '.join(codes)
    if joined in WHOLE_WORDS:
        return WHOLE_WORDS[joined]
    if codes[0] == 'CONJ' and codes[1].startswith(('D-', 'P-')):
        return codes[1] + '-K'
    if codes[0] == 'PREP' and codes[1].startswith('V-'):
        return codes[1]
    raise BuildError('no one parsing for %s (%s)' % (word.greek, joined))


def greek_parsing(before, word, kjv, expansions):
    """(code, abbreviation, description)."""
    for tag in word.tags:
        if tag.rsplit('=', 1)[1] not in expansions:
            raise BuildError('no expansion for %s (%s)' % (tag, word.greek))
    code = greek_code(before, word)
    return code, robinson_code(code, kjv), describe_greek(code)


def robinson_code(code, kjv):
    """The code as the KJV module writes it: Robinson's, without what the source adds."""
    if code.endswith('-K'):
        return code[:-1] + 'C'                              # contracted: κἀγώ is P-1NS-C there
    if code.endswith(('-HEB', '-ARAM')) and code[0] not in 'N' or code.endswith('-ARAM'):
        return code.rsplit('-', 1)[1]
    if code.endswith('-ABB'):
        return 'A-NUI-ABB'
    if code.endswith('-LI'):
        return 'N-LI'
    if re.fullmatch(r'S-\d[SP][NGDAV][SP][MFN]', code):
        code = code[:3] + code[4:]                          # the source adds the possessor's number
    if code in kjv.robinson:
        return code
    return re.sub(r'-(P|L|T|LG|PG|C|HEB)$', '', code) if code[0] in 'NA' else code


def describe_greek(code):
    parts = code.split('-')
    kind, rest = parts[0], parts[1:]
    if kind == 'V':
        words = describe_verb(rest[0], rest[1] if len(rest) > 1 else '')
        rest = rest[2:] if len(rest) > 1 else []
    elif kind in GREEK_KINDS:
        words = GREEK_KINDS[kind]
        if rest and len(kind) == 1:
            inflection = rest.pop(0)
            if inflection == 'NUI':
                words = 'numeral, indeclinable'
            else:
                words += ', ' + describe_inflection(inflection)
    else:
        raise BuildError('no description for %s' % code)
    for ending in rest:
        if not (kind == 'N' and ending == 'C'):             # πρεσβύτερος is a noun here, not "older"
            words += ', ' + ENDINGS[ending]
    return words[0].upper() + words[1:]


def describe_inflection(code):
    """`NSM`, `1NS`, `3ASM`, or a possessive's `1SGSN` (whose, then case, number, gender)."""
    words = []
    if code[0].isdigit():
        words.append(PERSONS[code[0]])
        code = code[1:]
        if len(code) == 4:
            words[0] += ' ' + NUMBERS[code[0].lower()]
            code = code[1:]
    case, number, gender = code[0], code[1], code[2:]
    words.append(' '.join([CASES[case], NUMBERS[number.lower()]] + ([GREEK_GENDERS[gender]] if gender else [])))
    return ', '.join(words)


GREEK_GENDERS = {'M': 'masculine', 'F': 'feminine', 'N': 'neuter'}


def describe_verb(form, inflection):
    """`2AAI` + `3S`, `PAP` + `NSM`, `AAN`."""
    second = 'second ' if form[0] == '2' else ''
    tense, voice, mood = form.lstrip('2')
    words = 'verb, %s%s %s ' % (second, TENSES[tense], VOICES[voice])
    if mood == 'N':
        return words + 'infinitive'
    if mood == 'P':
        return words + 'participle, ' + describe_inflection(inflection)
    return words + '%s, %s %s' % (MOODS[mood], PERSONS[inflection[0]], NUMBERS[inflection[1].lower()])


# ---------------------------------------------------------------- parsing codes


# Codes that only the corrections use: Jeremiah 44:25, Proverbs 27:15 and Revelation 16:5.
CORRECTED_CODES = 'HVhi2fp', 'HVDp3fs', 'V-FDP-NSM'


def expansion_table(texts, name):
    """{code: its expansion} from the source's table of parsing codes. Only used to prove
    that every code is known: the descriptions here are composed from the code itself."""
    text = next(t for n, t in texts.items() if n.startswith(name))
    table = {}
    for line in text.split('\n'):
        f = line.rstrip('\r').split('\t')
        if len(f) > 1 and 'Function=' in f[1]:
            table.setdefault(f[0].strip(), f[1].strip())
    for code in CORRECTED_CODES:
        table.setdefault(code, 'in a correction')
    return table


# ---------------------------------------------------------------- the words of Christ

ARTICLE, THAT = 3588, 3754
# δέ, γάρ, οὖν, μέν and τε are never the first word of what is said.
NEVER_FIRST = {1161, 1063, 3767, 3303, 5037}


def words_of_christ(verse, words):
    """A verse's Words, with those marked that are Christ's in the KJV's red letters. `verse`
    is its [Piece].

    A verse is mostly one of three things: all red, a narrator and then Christ, or that and
    the narrator again. The Greek is cut into the same runs, where the cuts leave the fewest
    words in a run of the other colour than the KJV's word of the same number."""
    runs = []                                               # the colours of the KJV's runs
    for red, run in itertools.groupby(
            (piece for piece in verse if re.search(r'\w', piece.english)), key=lambda piece: piece.red):
        # English with no Greek behind it (`saith he`, Acts 1:4) is a run of nothing here.
        if any(piece.numbers for piece in run) and runs[-1:] != [red]:
            runs.append(red)
    numbers = [strongs_numbers(' '.join(word.strongs)) for word in words]
    against = colour_evidence(verse, numbers)

    def cut(at):
        """What it costs to change colour before this word."""
        return (0.6 * (words[at - 1].original[-1] not in '.,;·')
                + 1.2 * (ARTICLE in numbers[at - 1]) + 1.2 * bool(NEVER_FIRST & set(numbers[at])))

    # best[r]: the cheapest way to colour the words so far, the last of them in run r.
    best = {0: (0, [])}
    for at in range(len(words)):
        following = {}
        for run, (cost, colours) in best.items():
            for next_run in (run, run + 1) if at else (0,):
                if next_run < len(runs):
                    red = runs[next_run]
                    total = cost + against[at][red] + (cut(at) if next_run != run else 0)
                    if next_run not in following or total < following[next_run][0]:
                        following[next_run] = total, colours + [red]
        best = following
    if len(runs) - 1 not in best:
        raise BuildError('fewer words than changes of colour: %s' % ' '.join(word.original for word in words))
    colours = best[len(runs) - 1][1]

    # "He said that": the narrator's, unless the KJV has it as Christ's first word (Luke 6:5).
    # It can stand first, where the KJV's `Saying` is in the Greek of the verse before (Mark 10:33).
    if (any(not piece.red and re.search(r'\w', piece.english) for piece in verse)
            and not any(piece.red and THAT in piece.numbers and piece.english.strip().lower() == 'that'
                        for piece in verse)):
        for at, word in enumerate(words):
            if (colours[at] and not (at and colours[at - 1]) and THAT in numbers[at]
                    and word.gloss.rstrip(':') == 'that'):
                colours[at] = False
    return [word._replace(christs=red) for word, red in zip(words, colours)]


def colour_evidence(verse, numbers):
    """For each word, {colour: how much the KJV's words of its number are against it}."""
    red_of = collections.defaultdict(list)                  # number -> the colour of each of its tags
    for piece in verse:
        for number in piece.numbers:
            red_of[number].append(piece.red)
    places = collections.defaultdict(list)
    for at, own in enumerate(numbers):
        for number in own:
            places[number].append(at)
    against = [{True: 0, False: 0} for _ in numbers]
    for number, found in places.items():
        colours = red_of.get(number, [])
        if not colours:
            continue
        if len(set(colours)) == 1:
            # With more words than tags, which of them the tags are for is not known.
            weight = 1 if len(found) <= len(colours) else 0.5
            for at in found:
                against[at][not colours[0]] += weight
        elif len(found) == len(colours):
            for at, red in zip(found, colours):
                against[at][not red] += 0.8                 # in the same order, most often
    return against


# ---------------------------------------------------------------- output


def check(chapters, parsings, kjv):
    """Refuses a result with a hole in it."""
    have = {(book, chapter, word.verse) for (book, chapter), words in chapters.items() for word in words}
    without = [key for key in kjv.tags if key not in have]
    if without:
        raise BuildError('%d verses have no words: %s' % (len(without), without[:5]))
    extra = [key for key in have if key not in kjv.tags and not (key[0] == 'Ps' and key[2] == 0)]
    if extra:
        raise BuildError('words for verses the KJV does not have: %s' % extra[:5])
    for (book, chapter), words in chapters.items():
        for word in words:
            where = '%s %d:%d %s' % (book, chapter, word.verse, word.original)
            if not word.original or not word.translit or not word.gloss:
                raise BuildError('an empty field at ' + where)
            if word.parsing not in parsings or not all(parsings[word.parsing]):
                raise BuildError('no expansion for %s at %s' % (word.parsing, where))
            if any(ord(c) < 32 or c in '\\/' for field in word[1:4] + tuple(word.strongs) for c in field):
                raise BuildError('a separator inside a field at ' + where)


def write(path, chapters, parsings, kjv):
    """Writes the database beside its final name, then moves it there."""
    ot = {kjv.osis[book] for book in OT_BOOKS}
    count = {key: len(words) for key, words in chapters.items()}
    longest = max(count, key=lambda k: (count[k], k))
    old = sum(n for (book, _), n in count.items() if book in ot)
    total = sum(count.values())
    meta = {
        'schemaVersion': SCHEMA_VERSION, 'module': 'KJV', 'source': 'STEPBible-Data',
        'sourceRevision': REVISION, 'sourceLicence': 'CC BY 4.0, STEPBible.org',
        'wordCount': total, 'wordCount.OT': old, 'wordCount.NT': total - old,
        'chapterCount': len(chapters), 'longestChapter': '%s %d' % longest,
        'longestChapter.wordCount': count[longest], 'parsingCount': len(parsings)}

    temporary = path + '.new'
    if os.path.exists(temporary):
        os.remove(temporary)
    db = sqlite3.connect(temporary, isolation_level=None)
    db.execute('PRAGMA page_size = 1024')              # a chapter is about 7 KB: small pages waste less
    db.execute('PRAGMA journal_mode = DELETE')
    db.execute('BEGIN')
    db.execute('CREATE TABLE content_meta(key TEXT PRIMARY KEY, value TEXT)')
    db.execute('CREATE TABLE chapters(book_osis TEXT, chapter INTEGER, raw_size INTEGER, blob BLOB, '
               'PRIMARY KEY(book_osis, chapter)) WITHOUT ROWID')
    db.execute('CREATE TABLE parsings(code TEXT PRIMARY KEY, abbreviation TEXT, description TEXT) WITHOUT ROWID')
    db.executemany('INSERT INTO content_meta VALUES(?, ?)', sorted((k, str(v)) for k, v in meta.items()))
    for (book, chapter), words in sorted(chapters.items()):
        raw = RECORD.join(FIELD.join(
            (str(w.verse), w.original, w.translit, w.gloss, ' '.join(w.strongs), w.parsing,
             '1' if w.christs else '')) for w in words)
        raw = raw.encode('utf-8')
        db.execute('INSERT INTO chapters VALUES(?, ?, ?, ?)', (book, chapter, len(raw), zlib.compress(raw, 9)))
    db.executemany('INSERT INTO parsings VALUES(?, ?, ?)', sorted((c,) + p for c, p in parsings.items()))
    db.execute('COMMIT')
    db.execute('VACUUM')
    db.close()
    os.replace(temporary, path)
    return meta


def build(source, content):
    """({(book, chapter): [Word]}, {code: (abbreviation, description)}, KJV), checked."""
    texts = read_sources(source)
    kjv = KJV(content)
    chapters, parsings = old_testament(texts, kjv)
    greek, greek_parsings = new_testament(texts, kjv)
    if set(parsings) & set(greek_parsings):
        raise BuildError('a Hebrew and a Greek parsing code are spelled the same')
    chapters.update(greek)
    parsings.update(greek_parsings)
    check(chapters, parsings, kjv)
    return chapters, parsings, kjv


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--source', required=True, help='directory with the eight STEPBible-Data files')
    parser.add_argument('--content', required=True, help='Resources/PSContent.sqlite (only read)')
    parser.add_argument('--output', required=True, help='the database to write')
    arguments = parser.parse_args()
    try:
        chapters, parsings, kjv = build(arguments.source, arguments.content)
        meta = write(arguments.output, chapters, parsings, kjv)
    except (BuildError, OSError, sqlite3.Error) as error:
        sys.exit('build_interlinear: %s' % error)
    for key in sorted(meta):
        print('%-26s %s' % (key, meta[key]))
    print('%-26s %d bytes' % (arguments.output, os.path.getsize(arguments.output)))


if __name__ == '__main__':
    main()
