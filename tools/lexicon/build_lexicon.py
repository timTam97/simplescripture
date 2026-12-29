#!/usr/bin/env python3
"""Builds Resources/PSLexicon.sqlite: what the dictionary screens list and search. For every
entry of the app's three lexicons it has the word, its transliteration, a short meaning, how
often the KJV has it, the KJV's words for it, and the entries that refer to it.

    python3 -I build_lexicon.py --content Resources/PSContent.sqlite \\
        --interlinear Resources/PSInterlinear.sqlite --output Resources/PSLexicon.sqlite

The entries themselves stay in PSContent.sqlite. Both sources are only read. meanings.tsv,
beside this file, has the short meanings that were put right by hand. Python 3.9 or
later, standard library only. The output is the same, byte for byte, every time (with the
same SQLite).

The order of this file: inputs, an entry's text, English, the KJV's words, short meanings,
Robinson's codes, search text, sections, output. README.md says what each column holds and
which rules made it.
"""

import argparse
import collections
import html
import math
import os
import re
import sqlite3
import sys
import unicodedata
import zlib

SCHEMA_VERSION = '1'
CONTENT_SCHEMA_VERSION = '2'        # of PSContent.sqlite
INTERLINEAR_SCHEMA_VERSION = '2'    # of PSInterlinear.sqlite

GREEK, HEBREW, ROBINSON = 'StrongsRealGreek', 'StrongsRealHebrew', 'Robinson'
MODULES = GREEK, HEBREW, ROBINSON
LETTER = {GREEK: 'G', HEBREW: 'H'}

RECORD, FIELD = '\x1e', '\x1f'

RENDERING_LIMIT = 12
FORM_LIMIT = 12
GLOSS_LIMIT = 80            # of a Greek or Hebrew entry
DESCRIPTION_LIMIT = 100     # of a Robinson code, which is a list of grammatical terms
DEFINITION_GLOSS = 60       # what a meaning taken from the definition is cut to
CORRECTIONS = os.path.join(os.path.dirname(os.path.abspath(__file__)), 'meanings.tsv')
UNDERTAGGED_FROM = 20       # verses a number is in, before the KJV is said to leave it out

NOT_USED = 'Not Used'       # the whole text of 101 Greek entries

# The two numbers that mark another word: the Greek article and the Hebrew sign of the object.
# The KJV's lines give them together with the word they mark ("God" for ὁ θεός).
ARTICLE, OBJECT_MARK = 'G3588', 'H853'
PARTICLES = ARTICLE, OBJECT_MARK
# The sign of the object is in no English word, so neither the KJV nor Strong's has one for it.
OBJECT_MARK_GLOSS = 'marks the object of a verb, not translated'


class BuildError(Exception):
    """Something in the input is not what this converter was written for."""


# ---------------------------------------------------------------- inputs


def open_source(path, version):
    """A source database, only for reading, and its content_meta."""
    db = sqlite3.connect('file:%s?mode=ro' % path, uri=True)
    meta = dict(db.execute('select key, value from content_meta'))
    if meta.get('schemaVersion') != version:
        raise BuildError('%s has schemaVersion %s, not %s' % (path, meta.get('schemaVersion'), version))
    return db, meta


def inflate(blob):
    return zlib.decompress(blob).decode('utf-8')


# A verse of the KJV: its place (book, chapter, verse), its text, the Strong's numbers it is
# tagged with (one for each time), and its tagged lines, [(English, [numbers])].
Verse = collections.namedtuple('Verse', 'place text tags lines')


def number(tag):
    """`H0430` or `G26` as `H430`, `G26`, and None for the bare spelling `H430`, which stands
    beside every padded one, and for a Greek word."""
    if re.fullmatch(r'H0\d+', tag) or re.fullmatch(r'G[1-9]\d*', tag):
        return tag[0] + str(int(tag[1:]))
    if re.match(r'[GH]\d', tag) and not re.fullmatch(r'H[1-9]\d*', tag):
        raise BuildError('a number in another spelling: ' + tag)
    return None


def numbers_in(text):
    return [n for n in map(number, text.split(' ')) if n]


class Content:
    """PSContent.sqlite: the three lexicons and the tagged KJV."""

    def __init__(self, path):
        db, meta = open_source(path, CONTENT_SCHEMA_VERSION)
        self.entries = collections.OrderedDict()        # module -> {key: its text}, in the module's order
        for module in MODULES:
            chunks = {i: inflate(blob).split(RECORD) for i, blob in db.execute(
                'select chunk_id, blob from dict_chunks where module=?', (module,))}
            self.entries[module] = collections.OrderedDict(
                (key, chunks[chunk][slot]) for key, chunk, slot in db.execute(
                    'select key, chunk_id, slot from dict_keys where module=? order by chunk_id, slot', (module,)))
            if not self.entries[module]:
                raise BuildError('%s has no %s' % (path, module))
        # Strong's writes the letter Sin as "ś", which the module has as an omega with an accent.
        # The app puts it right in the same way: `PSLexiconText.repairedHebrewTransliteration`.
        for key, entry in self.entries[HEBREW].items():
            self.entries[HEBREW][key] = entry.replace('&#974;', '&#347;')
        self.definitions = {LETTER[module] + str(int(key)): definition_of(entry, module)
                            for module in (GREEK, HEBREW) for key, entry in self.entries[module].items()}
        plain = {}
        for first, blob in db.execute("select first_id, blob from plain_texts_chunks where module='KJV'"):
            for offset, record in enumerate(inflate(blob).split(RECORD)):
                plain[first + offset] = record.split(FIELD)
        self.verses = []
        for reference, book, text_id in db.execute(
                "select osis_ref, book_osis, text_id from verses_plain where module='KJV' order by ordinal"):
            chapter, verse = re.search(r' (\d+):(\d+)$', reference).groups()
            if len(plain[text_id]) != 3:
                raise BuildError('%s is not a text, its numbers and its words' % reference)
            text, lemmas, word_map = plain[text_id]
            self.verses.append(Verse((book, int(chapter), int(verse)), text, numbers_in(lemmas),
                                     tagged_lines(word_map)))
        db.close()
        if not self.verses:
            raise BuildError('%s has no verses' % path)


def tagged_lines(word_map):
    """[(English, [numbers])] of a verse's word map, as `PSWordMapLine.lines` reads it, but with
    the divine name in the capitals the KJV prints it in: LORD, which is H3068, is not Lord."""
    lines = []
    for line in word_map.split('\n'):
        english, tab, tags = line.partition('\t')
        english = re.sub(r'<divineName>(.*?)</divineName>', lambda m: m[1].upper(), english)
        english = re.sub(r'<[^>]*>', '', english)
        found = list(collections.OrderedDict.fromkeys(numbers_in(tags)))
        if tab and english and found:
            lines.append((english, found))
    return lines


class Glosses:
    """The words of the interlinear's English, counted once for each original word."""

    def __init__(self):
        self.words = collections.Counter()
        self.of = collections.defaultdict(collections.Counter)          # number -> {the words of a gloss: times}
        self.count_of = collections.Counter()                           # number -> its glosses
        self.total = 0

    def add(self, n, gloss):
        plain = re.sub(r'<[^>]*>|\[[^\]]*\]', ' ', gloss.lower())       # untranslated, and supplied
        words = frozenset(re.findall('[a-z]+', plain))
        self.words.update(words)
        self.of[n][words] += 1
        self.count_of[n] += 1
        self.total += 1


class Interlinear:
    """PSInterlinear.sqlite: which verses have a number in their original words, how those words
    are spelled in English letters, and what the parsing codes mean."""

    def __init__(self, path):
        db, meta = open_source(path, INTERLINEAR_SCHEMA_VERSION)
        self.revision = meta['sourceRevision']
        self.verses = collections.defaultdict(set)                      # number -> places
        self.spellings = collections.defaultdict(collections.Counter)   # number -> {(word, translit): times}
        self.glosses = Glosses()
        self.negatives = collections.Counter()                          # place -> how many of its words mean "not"
        for book, chapter, blob in db.execute('select book_osis, chapter, blob from chapters'):
            for record in inflate(blob).split(RECORD):
                verse, original, translit, gloss, tags, _, _ = record.split(FIELD)
                place = book, chapter, max(int(verse), 1)               # a Psalm's title counts as verse 1
                found = numbers_in(tags)
                for n in found:
                    self.verses[n].add(place)
                    self.spellings[n][original, translit] += 1
                    self.glosses.add(n, gloss)
                self.negatives[place] += any(n in NEGATIVE_NUMBERS for n in found)
        self.descriptions = dict(db.execute('select code, description from parsings'))
        db.close()
        if not self.verses or not self.descriptions:
            raise BuildError('%s has no words' % path)


# ---------------------------------------------------------------- an entry's text

# What NSRegularExpression's \s matches.
SPACE = '[\t\n\f\r \u00a0\u1680\u2000-\u200a\u2028\u2029\u202f\u205f\u3000]'
SUPERSCRIPT = re.compile('<sup><font size="-1"><i>([^<]*)</i></font></sup>')
# The end of an entry's first lines: the pronunciation between backslashes. Two entries have it
# in a tag instead, H5019 as well as and H6220 instead of the backslashes.
PRONUNCIATION = re.compile(r'\\<i>([^<]*)</i>\\')
PRONUNCIATION_TAG = re.compile(r'<pronunciation>(.*?)</pronunciation>')


def is_mark(character):
    return unicodedata.category(character)[0] == 'M'


def characters(text):
    """A text as Swift's Characters, as far as the lexicons need it: a letter with its marks."""
    found = []
    for scalar in text:
        if found and is_mark(scalar):
            found[-1] += scalar
        else:
            found.append(scalar)
    return found


def decode_entities(text):
    """`decodingHTMLEntities`: the six named entities and the numbered ones."""
    for entity, character in (('&nbsp;', ' '), ('&amp;', '&'), ('&lt;', '<'), ('&gt;', '>'),
                              ('&quot;', '"'), ('&apos;', "'")):
        text = text.replace(entity, character)
    return re.sub(r'&#(x?)([0-9A-Fa-f]+);', lambda m: chr(int(m[2], 16 if m[1] else 10)), text)


def parse_lexeme(entry):
    """(lemma, transliteration) of a Strong's entry, '' for each that it has not. This is
    `PSInfoPopupContent.parseStrongsLexeme`, step for step, so that a row and the entry it
    opens never differ."""
    body = decode_entities(re.sub('<[^>]+>', ' ', SUPERSCRIPT.sub(r'\1', entry)))
    body = re.sub(SPACE + '+', ' ', body).strip()
    body = characters(re.sub(r'^\d+' + SPACE + '*', '', body).strip())
    if '[' not in body:
        return '', ''
    bracket = body.index('[')
    lemma = []
    for character in body[:bracket]:
        if character.isascii() and character.isalpha():
            break
        lemma.append(character)
    lemma = ''.join(lemma).strip()
    if (not lemma or len(characters(lemma)) > 40
            or not any(c > '\x7f' and unicodedata.category(c)[0] in 'LM' for c in lemma)):
        return '', ''
    depth, close = 0, None
    for index in range(bracket, len(body)):
        depth += {'[': 1, ']': -1}.get(body[index], 0)
        if body[index] == ']' and depth == 0:
            close = index
            break
    if close is None:
        return lemma, ''
    after = ''.join(body[close + 1:]).lstrip(' ')
    if after.startswith('{') and '}' in after:
        return lemma, after[1:after.index('}')].strip()
    inside = ''.join(body[bracket + 1:close]).strip()
    return lemma, inside if any(c.islower() for c in inside) else ''


def restored_commas(text):
    """Hebrew entries lost their commas: `{chief} (fore-)` is `chief, (fore-)`, and in 131
    places a "6" stands for one, `<i>select</i>6<br /><i>feed</i>`. A comma goes after a bracket
    that closes there. The app shows them so (`HebrewLexiconCommas`)."""
    text = re.sub(r'\{([^{}]*)\}(\)*)', r'\1\2,', text)
    return re.sub(r'([A-GI-Za-z)]|</\w+>)6(?!\d)(?:<br />)?(\)*)', r'\1\2, ', text)


def definition_of(entry, module):
    """The entry's text from after its first lines, without tags or braces."""
    found = PRONUNCIATION.search(entry) or PRONUNCIATION_TAG.search(entry)
    text = entry[found.end():] if found else ''
    text = SUPERSCRIPT.sub(r'\1', text)
    text = re.sub(r'(</i>)6(?=<br|</|\W|$)', r'\1', text)       # a stray 6 follows some italic words
    return plain_text(restored_commas(text) if module == HEBREW else text)


def plain_text(markup):
    text = re.sub(r'<[^>]+>', '', re.sub(r'<br ?/>', ' ', markup))
    return re.sub(r'\s+', ' ', html.unescape(text)).strip()


# What stands between an entry's definition and its list of the KJV's words.
LIST = re.compile(r':\s*-+|;\s*--')
# A word of a translation that Strong's entry lists: its spellings, whether it stands outside
# the brackets, which bracket, or part of one, it is in, and whether it has one of Strong's
# signs: X for an idiom of the Hebrew, + for a translation of several words together.
ListedWord = collections.namedtuple('ListedWord', 'spellings needed bracket signed')


def translations_listed(definition):
    """The KJV's words for a number as Strong's entry lists them after its definition, each as
    [ListedWord]: `fight against God` or `be (make) whole`. A piece of a word is another
    spelling of the one beside it: `(be-)love(-ed)`."""
    parts = LIST.split(definition)
    if len(parts) < 2:
        return []
    text = re.split(r'\.\s+(?=[A-Z(\[])', parts[-1])[0]       # then "Compare 3904."
    phrases, front, depth, bracket, sign = [[]], '', 0, 0, None        # the depth a sign stands at
    for token in re.findall(r"[(\[\])]|[,;+]|-?[A-Za-z]+(?:['-][A-Za-z]+)*-?", text):
        if token in '([,;)]':
            bracket += 1
            if token in ',;' or token in ')]' and sign == depth:
                sign = None
        if token in '([':
            depth += 1
        elif token in ')]':
            depth = max(depth - 1, 0)
        elif token in ',;':
            front = ''
            if depth == 0 and any(w.needed for w in phrases[-1]):       # else it goes with the next
                phrases.append([])
        elif token.startswith('-'):
            end, beside = token.strip('-'), phrases[-1][-1:]
            if beside and not beside[0].needed:         # `there (where) -fore`
                beside = beside + [w for w in phrases[-1] if w.needed][-1:]
            for word in beside:
                first = word.spellings[0]
                word.spellings.extend(first[:len(first) - cut] + end for cut in range(5) if len(first) - cut > 1)
        elif token.endswith('-'):
            front = token[:-1]
        elif token in 'X+':
            sign = depth
        else:
            phrases[-1].append(ListedWord([token] + [front + token] * bool(front), depth == 0, bracket, sign is not None))
            front = ''
    return [phrase for phrase in phrases if phrase]


def words_listed(definition):
    """The words of those translations, without the pieces."""
    return [word.spellings[0] for phrase in translations_listed(definition) for word in phrase]


# ---------------------------------------------------------------- English

# Words that say how a word stands in its sentence, not what it means. A phrase of the KJV
# loses them at both ends. A phrase with nothing else in it is one of them (`strongest`).
PREPOSITIONS = set('''
    of in to unto into on upon by with from at over under above below before after against among amongst amidst
    between betwixt through throughout toward towards about beside besides beyond within without behind
    concerning according touching off up down out near nigh'''.split())
FUNCTION_WORDS = PREPOSITIONS | set('''
    a an the o oh
    and but or nor for because if when while whiles whilst that as than lest though although until till unless
    except whether since so then therefore wherefore thus yet also even moreover furthermore now save either
    be is am are was were been being art wast wert have hath has had hast hadst having do doth does doeth did didst
    dost doest shall shalt will wilt would wouldest should shouldest may mayest might mightest can canst cannot
    could couldest must let ought
    i me my mine myself thou thee thy thine thyself he him his himself she her hers herself it its itself we us
    our ours ourselves ye you your yours yourselves they them their theirs themselves who whom whose which what
    whoso whosoever whatsoever whomsoever this these those such some any every each all both other others
    another one ones own same self selves aught
    there here where hither thither whither when why how wherein whereby whereof whereon whereunto whereto
    wherewith whereupon therein thereof thereon thereby thereto thereunto therewith thereupon hereby herein
    ever never not no none neither nay nothing again away forth back
    man men thing things'''.split())

# Those that can be what an adverb means, where its definition has them: `thus` for כֹּה.
MODIFIERS = set('''
    so then therefore wherefore thus yet also even now there here where hither thither whither when why how'''.split())

# Words that turn the meaning round. They stay in a phrase where the original has no word of
# its own for them: ἀγνοέω is "know not".
NEGATIVES = {'not', 'no', 'none', 'never', 'nothing', 'without', 'cannot'}
# The words for "not", "none" and "without". The KJV's lines give most of the Hebrew ones no
# line of their own, so "knew not" there may stand for two words.
NEGATIVE_NUMBERS = set((
    'H369 H370 H371 H408 H409 H657 H1077 H1097 H1115 H1991 H3808 H3809 '
    'G427 G817 G3361 G3364 G3365 G3366 G3367 G3368 G3371 G3378 G3380 G3381 G3383 G3385 G3756 G3760 G3761 G3762 G3763 '
    'G3764 G3765 G3768 G3777 G3780 G5565').split())

# These belong to the verb before them: "go out", "rise up", "turn again".
VERB_PARTICLES = {'up', 'down', 'out', 'off', 'away', 'forth', 'back', 'again', 'aside', 'asunder', 'abroad', 'together'}
# These may: "pass over", but also "reigned over Israel". They do where the word is often so used.
VERB_PREPOSITIONS = {'over', 'in', 'on', 'through', 'by', 'under', 'upon', 'with', 'of', 'for', 'after', 'against', 'about'}
OBJECTS = {'me', 'thee', 'him', 'her', 'it', 'us', 'you', 'them', 'himself', 'themselves', 'myself', 'thyself', 'itself',
           'yourselves', 'ourselves', 'herself', 'he', 'she', 'they', 'i', 'we', 'ye', 'thou'}

# Verbs that make another word a verb: "have mercy", "do well", "let go".
VERBS = set('have hath has had hast hadst having do does did didst done doing let would'.split())

# Function words that can be a whole translation but for its brackets: `so (great, long, many, much)`.
LEADING = VERBS | MODIFIERS | {'what', 'i'}

# Function words that mean something of their own before these words.
IDIOMS = {('for', 'ever'), ('for', 'evermore'), ('for', 'nought'), ('with', 'child'), ('at', 'hand'), ('in', 'vain'), ('at', 'ease'),
          ('let', 'go'), ('let', 'alone'), ('let', 'down'), ('let', 'loose'), ('let', 'out'), ('by', 'course'),
          ('of', 'old'), ('on', 'foot'), ('at', 'variance'), ('from', 'being'), ('beyond', 'measure'), ('above', 'measure'),
          ('beyond', 'sea'), ('over', 'against')}
# Two function words that say one thing.
PAIRS = {('according', 'to'), ('because', 'of'), ('out', 'of'), ('instead', 'of')}
# "do" is the verb itself before these: "do good", but "did eat".
IDIOMS |= {(do, what) for do in ('do', 'did', 'doeth', 'doest', 'doth', 'didst') for what in (
    'good', 'evil', 'well', 'wickedly', 'wrong', 'wrongfully', 'foolishly', 'corruptly', 'right', 'violence', 'service',
    'sacrifice', 'despite', 'justice', 'wisely', 'perversely', 'business')}

# Two parts of a phrase with one of these between them are one: "came to pass", "men of war",
# "made an end". With anything else they are not: "came the word", "came and told".
JOINS = set('a an to of in into on upon by with from at under for my thy his her its our your their as not no one'.split())

# With "of" these are prepositions: "by reason of the cold".
LINKS = {'instead', 'reason', 'means', 'charge'}

# These stand before a noun and say whose it is or which.
DETERMINERS = set('a an the my thy his her its our your their'.split())

IRREGULAR = {form: line.split()[0] for line in '''
    be am is are was were art wast wert been being|have has hath had hast hadst having|do does doth doest dost did didst doeth done doing
    say said saith saidst|go went gone wentest goeth goest going goings|come came camest|give gave given gavest|take took taken tookest
    make made madest|see saw seen sawest|know knew known knewest|bring brought broughtest|speak spake spoken spakest spoke
    stand stood stoodest|understand understood|withstand withstood|eat ate eaten|drink drank drunk drunken|find found foundest
    build built|send sent sentest|bear bare born borne barest bore|beget begat begotten begettest|slay slew slain slewest
    smite smote smitten smotest|write wrote written|keep kept|hold held holden|lay laid laidst|lie lain lying lien|sit sat
    rise rose risen|arise arose arisen|fall fell fallen fellest|flee fled fleddest|fight fought|forsake forsook forsaken
    forget forgat forgotten forgot|forgive forgave forgiven|get gat gotten got|buy bought|sell sold|seek sought|teach taught
    think thought|catch caught|tell told|hear heard heardest|leave left|lose lost|meet met|lead led leddest|feed fed|pay paid
    swear sware sworn swore|wear wore worn|tear tare torn|break brake broken brakest|wake waked|awake awoke awaked
    drive drave driven drove|draw drew drawn|grow grew grown|blow blew blown|throw threw thrown|fly flew|shew shewn show shown
    sow sown|hew hewn|choose chose chosen|weave wove woven|bind bound|grind ground|sing sang sung|ring rang|spring sprang sprung
    sink sank sunk|shrink shrank|begin began begun|run ran|win won|strike struck stricken|stick stuck|cleave clave cleft cloven
    dig digged|dwell dwelt|weep wept|sleep slept|sweep swept|creep crept|burn burnt|spill spilt|gird girt|bend bent|lend lent
    rend rent|spend spent|shoot shot|hide hid hidden hiddest|ride rode ridden|strive strove striven|abide abode|bid bade bidden
    bite bit bitten|chide chode|tread trode trodden|steal stole stolen|shake shook shaken|swell swollen|help holpen|melt molten
    clothe clad|work wrought|can could canst couldest cannot|may might mayest mightest|will would wilt|shall should shalt
    beseech besought|become became|overcome overcame|shine shone|spit spat|deal dealt|feel felt|wax waxed waxen waxeth|beat beaten
    stink stank|wring wrung|sling slung|die died dying|evening|morning|light lit|hang hung hanged|swim swam|stride strode
    man men|woman women|child children|brother brethren|foot feet|tooth teeth|ox oxen|mouse mice|louse lice
    knife knives|wife wives|life lives|calf calves|wolf wolves|loaf loaves|thief thieves|staff staves|half halves
    hoof hoofs|sheaf sheaves|self selves|coney conies|leaf leaves|always alway|enquire inquire|mean meant|judas
    good better best|evil worse worst|much more most|little less least'''.replace('\n', '|').split('|')
             if line.strip() for form in line.split()}
PLURALS = set('''men women children brethren feet teeth oxen mice lice knives wives lives calves wolves loaves thieves
              staves halves sheaves selves'''.split())

# Function words that are what a number means where Strong's entry lists them: "save" for σώζω.
MEANINGS = set('save man men thing things own again away back forth nothing never ever'.split())

# Those that a translation may end with: "have compassion one of another".
LAST_WORDS = MEANINGS | set('another other others one all be yet'.split())

# Words that English puts before a translation: "like a leopard", "behold a ladder". The first
# of them are no meaning in a gloss either.
QUALIFIERS = set('like more most much very only too'.split())
FILLERS = QUALIFIERS | set('''
    behold likewise moreover nevertheless surely became become suffer thence instead reason'''.split())

# One pronoun's forms repeat one another.
PRONOUNS = {form: line.split()[0] for line in (
    'i me my mine myself', 'thou thee thy thine thyself', 'he him his himself', 'she her hers herself', 'it its itself',
    'we us our ours ourselves', 'ye you your yours yourselves', 'they them their theirs themselves',
    'who whom whose', 'this these', 'that those', 'whosoever whoso whomsoever', 'other others another')
    for form in line.split()}


class English:
    """The KJV's words, by which a word's own form is known: `loveth` is a form of `love`
    because the KJV has `love`."""

    def __init__(self, verses, definitions):
        self.spelled = collections.Counter(w for verse in verses for w in re.findall(r"[^\W\d_]+", verse.text))
        self.inside = collections.Counter(          # those with no stop before them, so no sentence starts there
            w for verse in verses for w in re.findall(r"(?<=[^\W\d_] )[^\W\d_]+", verse.text))
        self.words = {w.lower() for w in self.spelled}
        self.uncapitalised = {w for text in definitions.values() for w in re.findall(r"(?<![\w-])[a-z]+(?![\w-])", text)}
        forms = collections.Counter(w[:-len(end)] for w in self.words for end in ('eth', 'ed', 'ing')
                                    if w.endswith(end) and len(w) - len(end) >= 3)
        self.stems = {stem for stem, times in forms.items() if times > 1}      # `puff` of puffed and puffeth
        self.lemmas = {}

    def is_name(self, word):
        """Whether the KJV has the word with a capital, inside a sentence, as often as without."""
        return self.inside[word.capitalize()] >= max(self.spelled[word.lower()], 1)

    def is_common(self, word):
        """Whether a word with a capital has it only for starting a sentence: `Create`, `Alas` and
        `Blotting`, but not `Mark`."""
        lower = word.lower()
        return self.spelled[lower] >= self.inside[word] and (
            lower in self.uncapitalised or lower in self.spelled or self.lemma(lower) in self.spelled)

    def without(self, word, endings, least=3):
        """The word without one of these endings, if the KJV has what is left."""
        for ending, instead in endings:
            if word.endswith(ending) and len(word) - len(ending) >= least - 1:
                stem = word[:-len(ending)]
                doubled = [stem[:-1]] if len(stem) > 3 and stem[-1] == stem[-2] and stem[-1] not in 'aeiou' else []
                for candidate in [stem + tail for tail in instead] + doubled:
                    if len(candidate) >= least and candidate in self.words:
                        return candidate
        return None

    def lemma(self, word):
        """The form a dictionary has: `came`, `cometh` and `coming` are `come`."""
        word = bare(word).lower()
        if word not in self.lemmas:
            self.lemmas[word] = word        # for a word that would lead back to itself
            shorter = IRREGULAR.get(word) or self.compound(word) or self.without(word, (
                ('ies', ('y',)), ('ied', ('y',)), ('ieth', ('y',)), ('iest', ('y',)), ('ying', ('y', 'ie')),
                ('eth', ('e', '')), ('edst', ('e', '')), ('est', ('e', '')), ('ed', ('e', '')), ('ing', ('e', '')),
                ('es', ('e', '')), ('s', ('',)))) or next(
                    (word[:-len(end)] for end in ('eth', 'ed', 'ing')
                     if word.endswith(end) and word[:-len(end)] in self.stems), None)
            if shorter and shorter != word:
                self.lemmas[word] = self.lemma(shorter)
        return self.lemmas[word]

    def compound(self, word):
        """`overtook` goes as `took` does."""
        for front in ('over', 'under', 'with', 'fore', 'for', 'out', 'up', 'un', 'be', 'par'):
            ending = IRREGULAR.get(word[len(front):])
            if word.startswith(front) and ending and (front + ending in self.words or front == 'out'):
                return front + ending
        return None

    @staticmethod
    def stem(word):
        """The word without its endings, whether or not the KJV has what is left."""
        shorter = re.sub(r'(?<=...)(ieth|iest|ings?|eth|edst|est|ied|ies|[eo]rs?|ed|es|en|[sey])$', '', word)
        return shorter if shorter == word else English.stem(shorter)

    def root(self, word):
        """The word it is made from as well: `creator` repeats `create`, `wickedness` `wicked`."""
        lemma = self.lemma(word)
        shorter = self.without(lemma, (('iness', ('y',)), ('ness', ('',)), ('ily', ('y',)), ('ly', ('', 'e')),
                                       ('er', ('e', '')), ('or', ('e', ''))), least=4)
        return self.root(shorter) if shorter and shorter != lemma else lemma


# ---------------------------------------------------------------- the KJV's words

WORD = re.compile(r"[^\W\d_]+(?:[’–-][^\W\d_]+)*’?")
ENDS_CLAUSE = re.compile(r'[,;:.!?()]')


def bare(word):
    """A word without its possessive ending: `LORD` of `LORD’s`."""
    return re.sub('’[sS]?$', '', word)


class Phrase:
    """What one line of the KJV gives a number: the words of its last clause. `firm` says of
    each whether its capital, if it has one, is its own and not the start of a sentence."""

    def __init__(self, words, firm):
        self.words, self.firm = words, firm
        # `On`, `So` and `No` are a city, a king and a city where they need no capital. `The` is not.
        self.lower = [w if own and re.fullmatch('[A-Z][a-z]+', w) and w.lower() in FUNCTION_WORDS - {'a', 'the'}
                      else bare(w).lower() for w, own in zip(words, firm)]
        self.has_content = any(w not in FUNCTION_WORDS for w in self.lower)


# What a match of a phrase with a listed translation found: {index in the phrase: ListedWord},
# how many of those words have a meaning of their own, and whether every word outside brackets
# is among them.
Match = collections.namedtuple('Match', 'words content complete')
NO_MATCH = Match({}, 0, False)


class Listed:
    """The translations that Strong's entries list, and where a phrase of the KJV has one."""

    def __init__(self, definitions, english):
        self.english = english
        self.phrases = {n: translations_listed(definition) for n, definition in definitions.items()}
        self.places, self.matches = {}, {}
        # number -> those of MEANINGS that are a whole translation of it, but for its brackets.
        self.meanings = {n: {p[0].spellings[0].lower() for p in phrases if sum(w.needed for w in p) == 1 and p[0].needed}
                         & MEANINGS for n, phrases in self.phrases.items()}

    def of(self, n):
        return self.phrases.get(n, ())

    def has_meaning(self, n, word):
        """Whether a word says something by itself, where it stands for this number."""
        return word not in FUNCTION_WORDS or not {word, self.english.lemma(word)}.isdisjoint(self.meanings.get(n, ()))

    def same(self, word, spelling):
        """Whether a word of the KJV is a form of a listed one."""
        word, spelling = word.replace('-', ''), re.sub("-|'s?$", '', spelling.lower())
        if spelling in ('self', 'selves'):
            return word.endswith(('self', 'selves'))
        if 'not' in (word, spelling) and 'cannot' in (word, spelling):
            return True
        english = self.english
        return word == spelling or english.root(word) == english.root(spelling) or (
            word not in FUNCTION_WORDS and english.stem(word) == english.stem(spelling))

    def places_of(self, n, word):
        """[(translation, place in it)] of a word."""
        if (n, word) not in self.places:
            self.places[n, word] = [
                (p, j) for p, phrase in enumerate(self.of(n)) for j, listed in enumerate(phrase)
                if any(self.same(word, spelling) for spelling in listed.spellings)]
        return self.places[n, word]

    def match(self, n, words):
        """The Match of a phrase with the translation that has the most of its words, in order."""
        key = n, tuple(words)
        if key not in self.matches:
            self.matches[key] = self.find(n, words)
        return self.matches[key]

    def has(self, n, rendering):
        """Whether a rendering is one of the translations, or a part of one: a word from outside
        its brackets, or all of the words in one bracket. A rendering of nothing but function
        words has to be a whole one."""
        words = rendering.split()
        match = self.match(n, words)
        if not any(self.has_meaning(n, w) for w in words):
            return match.complete
        found = {id(w): w for w in match.words.values()}.values()
        beside = collections.Counter(w.bracket for phrase in self.of(n) for w in phrase)
        return match.content > 0 and (any(w.needed for w in found) or any(
            times == beside[bracket] > 1 for bracket, times in collections.Counter(w.bracket for w in found).items()))

    def is_signed(self, n, rendering):
        """Whether each of its words that a translation has is under one of Strong's signs."""
        return all(w.signed for w in self.match(n, rendering.split()).words.values())

    def whole(self, n):
        """The first translation with no sign, without the words in brackets, or ''."""
        phrases = (' '.join(w.spellings[0] for w in p if w.needed) for p in self.of(n)
                   if not any(w.signed and w.needed for w in p))
        return next(phrases, '')

    def spelled(self, n):
        """The words of the translations as the entry spells them."""
        return {w.spellings[0] for phrase in self.of(n) for w in phrase}

    def find(self, n, words):
        """What `match` returns. Of each translation it looks for the longest chain of words that
        are in the phrase in the same order, none more than five words after the last."""
        found = collections.defaultdict(list)       # translation -> [(index, place in it, first index)]
        for i, word in enumerate(words):
            for p, j in self.places_of(n, word):
                found[p].append((i, j, i))
            for p, phrase in enumerate(self.of(n) if i else ()):
                for j, listed in enumerate(phrase):
                    if words[i - 1] + word == listed.spellings[0].lower().replace('-', ''):     # "a while" is "awhile"
                        found[p].append((i, j, i - 1))
        best, best_key = NO_MATCH, (0, False, 0, 0, 0)
        for p, pairs in sorted(found.items()):
            chains = []         # the best that ends with each pair: (score, first index, {index: ListedWord})
            for i, j, first in pairs:
                score, start, chain = max(
                    (c for c, (i_, j_, _) in zip(chains, pairs) if i_ < first <= i_ + 5 and j_ < j),
                    key=lambda c: c[:2], default=(0, first, {}))
                chain = dict(chain)
                chain.update(dict.fromkeys(range(first, i + 1), self.phrases[n][p][j]))
                chains.append((score + 100 * (self.has_meaning(n, words[i]) or first < i) + 1, start, chain))
            score, start, chain = max(chains, key=lambda c: c[:2])
            complete = all(any(w is listed for w in chain.values()) for listed in self.phrases[n][p] if listed.needed)
            key = score // 100, complete, score % 100, start - max(chain), start
            if key > best_key:
                best, best_key = Match(chain, score // 100, complete), key
        return best


def phrase_of(english, opens_clause):
    """The Phrase of a line. A marker follows the words it is for, so what stands before a
    comma in the line belongs to no number: `me! many`, `it, he created`."""
    clauses = [WORD.findall(clause.replace('–', '-')) for clause in ENDS_CLAUSE.split(english)]
    clauses = [(words, bool(i) or opens_clause) for i, words in enumerate(clauses) if words]
    if not clauses:
        return None
    phrases = [Phrase(words, [not opens] + [True] * (len(words) - 1)) for words, opens in clauses]
    return next((p for p in reversed(phrases) if p.has_content), phrases[-1])


def is_adverb(phrase):
    """Whether a phrase only says how: `surely`, `shall greatly`."""
    return all(w in FUNCTION_WORDS or w.endswith('ly') for w in phrase.lower)


# A tagged line of a verse. `shared` with another number; at `start` in the verse's text, or -1.
Line = collections.namedtuple('Line', 'phrase numbers shared start end')


class Renderings:
    """The KJV's words for each Strong's number."""

    def __init__(self, content, interlinear):
        self.english = English(content.verses, content.definitions)
        self.listed = Listed(content.definitions, self.english)
        # The words of the definitions, without their lists, that have no capital.
        self.uncapitalised = {n: set(re.findall(r'(?<![^\W\d_])[a-z]+', LIST.split(definition)[0]))
                              for n, definition in content.definitions.items()}
        self.lines = []                     # of each verse: [Line]
        self.words = collections.Counter()                          # function word -> lines with it
        self.words_of = collections.defaultdict(collections.Counter)    # number -> the same, of its lines
        self.lemmas_of = collections.defaultdict(collections.Counter)   # number -> {dictionary form: lines}
        self.count_of = collections.Counter()                       # number -> its lines
        self.article = 0                    # times "the" stands in a line the article shares
        for verse in content.verses:
            self.lines.append(self.read(verse))
        self.found = collections.defaultdict(collections.Counter)       # number -> {rendering: times}
        self.alone = collections.defaultdict(collections.Counter)       # the same, without shared lines
        self.casing = collections.defaultdict(collections.Counter)      # (number, rendering) -> {spelling: times}
        self.with_content = collections.Counter()                       # number -> its phrases that have content
        self.negative = self.negatives_of_their_own(content.verses, interlinear)
        for verse, lines in zip(content.verses, self.lines):
            self.collect(verse.text, lines)
        self.drop_strays()
        self.other_spellings = {}           # (number, rendering) -> the KJV's rarer spellings of it
        self.join_spellings()
        self.found[ARTICLE]['the'] += self.article
        self.alone[ARTICLE]['the'] += self.article
        self.casing[ARTICLE, 'the']['the'] += self.article

    def read(self, verse):
        """The lines of a verse, with what they say about the numbers added to the counts."""
        lines, cursor = [], 0
        for english, numbers in verse.lines:
            start = verse.text.find(english, cursor)
            if start >= 0:
                cursor = start + len(english)
            before = verse.text[:start].rstrip()[-1:] if start > 0 else ''
            phrase = phrase_of(english, not before.isalpha())
            own = [n for n in numbers if n not in PARTICLES] or numbers[:1]
            if phrase is None:
                continue
            if ARTICLE in numbers and ARTICLE not in own:
                self.article += 'the' in phrase.lower
            lines.append(Line(phrase, own, len(own) > 1, start, start + len(english)))
            present = set(phrase.lower)
            self.words.update(present)
            for n in own:
                self.count_of[n] += 1
                self.words_of[n].update(present)
                self.lemmas_of[n].update({self.english.lemma(w) for w in present if w not in FUNCTION_WORDS})
        self.total = sum(self.count_of.values())
        return lines

    def negatives_of_their_own(self, verses, interlinear):
        """{(number, "not")} where that word is part of what the number means. It is where the
        original of the verse has no other word for it (that the KJV gives no line of its own),
        in half of the number's phrases with it at least: `without cause` for חִנָּם."""
        own, all_ = collections.Counter(), collections.Counter()
        for verse, lines in zip(verses, self.lines):
            tagged = sum(any(n in NEGATIVE_NUMBERS for n in line.numbers) for line in lines)
            for phrase, numbers, _, _, _ in lines:
                for word in NEGATIVES.intersection(phrase.lower):
                    all_.update((n, word) for n in numbers)
                    if interlinear.negatives[verse.place] <= tagged:
                        own.update((n, word) for n in numbers)
        return {key for key, times in all_.items() if own[key] * 2 >= times}

    def collect(self, text, lines):
        """Counts the words of a verse's lines for their numbers."""
        uses = collections.OrderedDict()
        for index, line in enumerate(lines):
            for n in line.numbers:
                uses.setdefault(n, []).append((index, line.phrase, line.shared, None))
        for n, theirs in uses.items():
            theirs = self.joined(n, theirs, text, lines)
            for index, phrase, shared, chosen in theirs:
                near = [other for i, other, _, _ in theirs if other is not phrase and abs(i - index) <= 4]
                if self.has_content(phrase, n):
                    # "shall surely" "die": Hebrew doubles the verb, and the first is no word for it.
                    if is_adverb(phrase) and any(self.has_content(p, n) and not is_adverb(p) for p in near):
                        continue
                    # "many" "generations": Hebrew says the word twice.
                    if not self.listed.match(n, phrase.lower).content and any(
                            self.listed.match(n, p.lower).content for p in near):
                        continue
                    chosen = chosen or self.content(phrase, n)
                elif any(self.has_content(p, n) for p in near):
                    continue        # one word in two lines: "the" Holy "Ghost", "should" not "perish"
                else:
                    match = self.listed.match(n, phrase.lower)
                    chosen = sorted(match.words) if match.complete and len(match.words) > 1 else self.strongest(phrase, n)
                spelling = ' '.join([phrase.words[i] for i in chosen[:-1]] + [bare(phrase.words[chosen[-1]])])
                rendering = spelling.lower()
                self.found[n][rendering] += 1
                self.alone[n][rendering] += not shared
                if self.has_content(phrase, n):
                    self.with_content[n] += 1
                    self.casing[n, rendering][spelling] += 1000 if phrase.firm[chosen[0]] or spelling == rendering else 1
                else:
                    self.casing[n, rendering][re.sub(r'\b[io]\b', lambda m: m[0].upper(), rendering)] += 1000

    def has_content(self, phrase, n):
        """Whether a phrase has more than function words for a number."""
        return (phrase.has_content or any(self.listed.has_meaning(n, w) for w in phrase.lower)
                or self.listed.match(n, phrase.lower).content > 0)       # "a while" is "awhile"

    def joined(self, n, uses, text, lines):
        """A number's lines in a verse, with those that have one translation between them made
        one: "hath made" and "whole" are "made whole", because Strong's entry lists
        `be (make) whole`. Each is (index, Phrase, shared, the words to keep or None)."""
        if len(uses) < 2 or n not in self.listed.phrases:
            return uses
        joined = uses[:1]
        for use in uses[1:]:
            (at, first, shared, _), (index, second, also_shared, _) = joined[-1], use
            placed = min(lines[at].start, lines[index].start) >= 0
            between = WORD.findall(text[lines[at].end:lines[index].start]) if placed else []
            seam, after = len(first.words), len(first.words) + len(between)
            both = Phrase(first.words + between + second.words, first.firm + [True] * len(between) + second.firm)
            match = self.listed.match(n, both.lower)
            one, other = self.listed.match(n, first.lower), self.listed.match(n, second.lower)
            sides = [[i for i in match.words if i < seam], [i for i in match.words if i >= after]]
            # Near one another, with more of the translation together than either has, and with a
            # word of it that says something in each.
            if (index - at <= 4 and match.content and all(sides) and not (one.complete and other.complete)
                    and len(sides[0] + sides[1]) > max(len(one.words), len(other.words))
                    and all(any(self.listed.has_meaning(n, both.lower[i]) or not phrase.has_content
                                and both.lower[i] in PREPOSITIONS | VERB_PARTICLES | LEADING for i in side)
                            for phrase, side in zip((first, second), sides))):
                start = min(sides[1])       # what stands between is left out, but not of "hold their peace"
                joined[-1] = index, both, shared or also_shared, [
                    i for i in self.trimmed(both, n, match) if i in match.words or not max(sides[0]) < i < start
                    or i == start - 1 and both.lower[i] in DETERMINERS and both.lower[start] == 'peace']
            else:
                joined.append(use)
        return joined

    def weight(self, n, word):
        """How many lines of the number have the word in one of its forms."""
        return self.lemmas_of[n][self.english.lemma(word)] if word not in FUNCTION_WORDS else 0

    def trimmed(self, phrase, n, match):
        """The words of a phrase from the first to the last that a listed translation has, but
        for those at its ends that say how it stands in the sentence: "that cannot be
        condemned" is "cannot be condemned", and "under the earth" stays."""
        words, found = phrase.lower, sorted(match.words)
        most = max(self.weight(n, words[i]) for i in found)

        def stays(i, rest):
            """Whether the word at one end is part of the translation, `rest` being the others."""
            word, listed = words[i], match.words[i]
            needed = listed.needed or not self.listed.has_meaning(n, word) and any(     # "(have fellowship) with"
                match.words[k].bracket == listed.bracket and self.listed.has_meaning(n, words[k]) for k in rest)
            if word in NEGATIVES:
                return True
            if not self.listed.has_meaning(n, word) and not any(self.listed.same(word, s) for s in listed.spellings):
                return needed       # half of a word that Strong's entry writes as one
            if self.listed.has_meaning(n, word):
                return needed or most < 20 or self.weight(n, word) >= 0.05 * most
            if word in LEADING and listed.needed and not any(match.words[k].needed for k in rest):
                return True         # "would to God", listed as `would (to God)`
            if not needed or i == found[0] and (word == 'of' or word == 'to' and words[i + 1] != 'the'
                                                or words[i + 1] == 'been'):
                return False
            if i == found[-1] and (word in LAST_WORDS or word.endswith(('self', 'selves'))):
                return True         # "quit you like men", "refresh himself"
            return (word in PREPOSITIONS | VERB_PARTICLES | VERBS
                    and not self.listed.match(n, [words[k] for k in rest]).complete)

        while len(found) > 1 and not stays(found[0], found[1:]):
            found = found[1:]
        while len(found) > 1 and not stays(found[-1], found[:-1]):
            found = found[:-1]
        # "lead him by the hand" is "lead by the hand", and "lie not in wait" is "lie in wait".
        return [i for i in range(found[0], found[-1] + 1) if i in match.words or words[i] not in OBJECTS and (
            words[i] not in NEGATIVES or (n, words[i]) in self.negative)]

    def content(self, phrase, n):
        """Which words of a phrase to keep, as indexes: those that carry its meaning, and those
        of the translation it has of the ones that Strong's entry lists."""
        match = self.listed.match(n, phrase.lower)
        found = self.trimmed(phrase, n, match) if match.content else []
        if not any(self.listed.has_meaning(n, w) for w in phrase.lower):
            return found
        run = self.run(phrase, n)
        if not found:
            # "came to pass after": the entry lists "after", and few of the number's lines have the rest.
            few = max(self.weight(n, phrase.lower[i]) for i in run) < 0.2 * self.count_of[n]
            return sorted(match.words) if match.complete and few else run
        if match.complete and all(phrase.firm[i] and phrase.words[i][0].isupper() and self.english.is_name(phrase.words[i])
                                  for i in found):
            return found        # "the son of Dekar"
        if match.complete and phrase.lower[run[0]] in FILLERS:      # "suffer a witch", "like a leopard"
            while run and run[0] < found[0] and phrase.lower[run[0]] in FILLERS | FUNCTION_WORDS:
                run = run[1:]
        if not run or found[0] > run[-1] + 1 or run[0] > found[-1] + 1:
            return found
        # Both, with the word between them if there is one.
        return sorted(set(found) | set(run) | set(range(found[-1] + 1, run[0])) | set(range(run[-1] + 1, found[0])))

    @staticmethod
    def before_objects(words, i):
        """The index of the last word before this one that is no pronoun, or -1."""
        i -= 1
        while i >= 0 and words[i] in OBJECTS:
            i -= 1
        return i

    def run(self, phrase, n):
        """The same without that list: the words with a meaning that stand together, and among
        several such runs the one with the number's commonest word."""
        words, kept, dropped, verb_of = phrase.lower, set(), set(), {}
        for i, word in enumerate(words):
            following = words[i + 1] if i + 1 < len(words) else ''
            if ((word, following) in IDIOMS or i and (words[i - 1], word) in IDIOMS
                    or word == 'as' and 'as' in (words[i + 2:i + 3] + words[max(i - 2, 0):max(i - 1, 0)])
                    or words[max(i - 2, 0):i + 1] == ['to', 'and', 'fro']
                    or word in ('to', 'and') and 'fro' in words[i + 1:i + 3]):
                kept.add(i)
                continue
            if word in VERB_PARTICLES or word in VERB_PREPOSITIONS:
                j = self.before_objects(words, i)
                if j in kept and words[j] not in NEGATIVES and (word in VERB_PARTICLES or j == i - 1 and (
                        self.count_of[n] >= 4 and self.words_of[n][word] >= 0.25 * self.count_of[n]
                        and all(w in FUNCTION_WORDS for w in words[i + 1:]))):
                    kept.add(i)
                    verb_of[i] = verb_of.get(j, j)
                    dropped.update(range(j + 1, i))         # "cut it down" is "cut down"
            if self.listed.has_meaning(n, word) or word in NEGATIVES and (n, word) in self.negative:
                kept.add(i)
                j = self.before_objects(words, i)
                if word in NEGATIVES and j in kept:
                    dropped.update(range(j + 1, i))         # "know ye not" is "know not"

        def weight(i):
            return self.weight(n, words[verb_of.get(i, i)])

        listed = self.listed.match(n, words).complete
        runs, gap = [], []
        for i in (i for i in range(len(words)) if i not in dropped):
            if i not in kept:
                gap.append(i)
                continue
            if runs and (not gap or len(gap) == 1 and words[gap[0]] in JOINS
                         or len(gap) == 2 and words[gap[0]] == 'of' and words[gap[1]] in DETERMINERS and not listed
                         and words[runs[-1][-1]] not in LINKS or all(words[k] in NEGATIVES for k in runs[-1])):
                runs[-1] += gap + [i]
            else:
                runs.append([i])
            gap = []
        run = max(enumerate(runs), key=lambda r: (max(map(weight, r[1])), r[0]))[1]

        # A word the number hardly ever has besides its own is one the English puts beside it.
        most = max(map(weight, run))

        def stands(i):
            if i not in kept:
                return False
            return most < 20 or weight(i) >= 0.05 * most or words[i] in FUNCTION_WORDS and i not in verb_of

        while len(run) > 1 and (not stands(run[0]) or run[0] in verb_of and verb_of[run[0]] not in run):
            run = run[1:]
        while len(run) > 1 and not stands(run[-1]):
            run = run[:-1]
        return run

    def strongest(self, phrase, n):
        """Which words of a phrase of nothing but function words to keep: those the number has
        more than other numbers do. "unto him" is "him" for αὐτός."""
        weak = {'and', 'but', 'or', 'now', 'a', 'an'} | ({'the'} if n != ARTICLE else set())

        def strength(word):
            times = self.words_of[n][word]
            return times * math.log(times / self.count_of[n] / (self.words[word] / self.total))

        strengths = [strength(w) for w in phrase.lower]
        best = max(range(len(strengths)), key=lambda i: (phrase.lower[i] not in weak, strengths[i], i))
        first = last = best

        def goes_with_it(i, other):
            """`out of`, `so that` and `these things`, but not `of men` or `unto them`."""
            if not 0 <= i < len(strengths) or phrase.lower[i] in weak or not strengths[i] > 0.5 * strengths[best] > 0:
                return False
            word, beside = phrase.lower[i], phrase.lower[other]
            return word not in OBJECTS and (word in PREPOSITIONS) <= (beside in PREPOSITIONS)

        while goes_with_it(first - 1, first):
            first -= 1
        while goes_with_it(last + 1, last):
            last += 1
        if tuple(phrase.lower[last:last + 2]) in PAIRS:
            last += 1
        return list(range(first, last + 1))

    def spelling(self, n, rendering):
        """With its commonest capitals, but for those that only start a sentence, and those that
        Strong's entry does without: UNKNOWN is `unknown` there, and the Red sea `red`."""
        spellings = self.casing[n, rendering]
        words = min(spellings, key=lambda s: (-spellings[s], s.swapcase())).split()
        starts_sentence = spellings[' '.join(words)] < 1000     # and is seen nowhere else
        listed, english = self.listed.spelled(n), self.english
        uncapitalised = self.uncapitalised.get(n, frozenset())

        def is_word(word):
            """Whether Strong's list has it, or a form of it, only without a capital. If the KJV
            has it as a name, the definition has to have it so too."""
            small = word.lower()
            return word not in listed and (
                small in listed and small in uncapitalised
                or not english.is_name(word) and any(self.listed.same(small, w) for w in listed if w.islower()))

        capitals = [i for i, word in enumerate(words) if word[0].isupper()]
        if rendering not in spellings and all(is_word(words[i]) for i in capitals):
            return rendering
        if capitals[:1] == [0] and starts_sentence and english.is_common(words[0]) and words[0] not in listed:
            words[0] = words[0].lower()
        return ' '.join(words)

    def spelling_in_a_gloss(self, n, rendering):
        """The same, but without a capital that a quarter of its uses do without: πατήρ is
        "Father" more often than "father", and means both."""
        spellings = self.casing[n, rendering]
        if spellings[rendering] * 4 >= sum(spellings.values()):
            return rendering
        return self.spelling(n, rendering)

    def drop_strays(self):
        """Leaves out function words that Strong's entry has neither in its list nor in its
        definition, where they are few: `neither` for καί. Few is less for a number that means a
        function word."""
        for n, counts in self.found.items():
            lines = sum(counts.values())
            defined = MODIFIERS & self.uncapitalised.get(n, frozenset())
            few = lines * (0.1 if self.with_content[n] >= 0.5 * lines else 0.02)
            for rendering in [r for r, times in counts.items() if times < few and len(counts) > 1
                              and not any(self.listed.has_meaning(n, w) for w in r.split())
                              and not self.listed.has(n, r) and r not in defined]:
                del counts[rendering]
                self.alone[n].pop(rendering, None)

    def join_spellings(self):
        """Counts a word that the KJV spells in two ways as one, under the commoner spelling:
        Judæa and Judaea, highway and high way."""
        for n, counts in self.found.items():
            alike = collections.defaultdict(list)
            for rendering in counts:
                alike[re.sub('[-– ]', '', rendering.replace('æ', 'ae'))].append(rendering)
            for spellings in alike.values():
                kept, *others = sorted(spellings, key=lambda r: (-counts[r], r))
                for other in others:
                    counts[kept] += counts.pop(other)
                    self.alone[n][kept] += self.alone[n].pop(other, 0)
                if others:
                    self.other_spellings[n, kept] = others

    def ranked(self, n):
        """[(text, times, other spellings)] of the commonest."""
        ranked = sorted(self.found[n].items(), key=lambda item: (-item[1], item[0]))[:RENDERING_LIMIT]
        return [(self.spelling(n, rendering), times, self.other_spellings.get((n, rendering), []))
                for rendering, times in ranked]

    def gloss(self, n):
        """Up to three renderings that differ, commonest first, or '' when there are none. Those
        of lines with another number count only if Strong's entry lists them, and the number's own
        lines have none that it lists, or not the commonest: "heretofore" for שִׁלְשׁוֹם."""
        found, alone = self.found[n], +self.alone[n]
        listed = {r: times for r, times in found.items() if self.listed.match(n, r.split()).complete}
        commonest = min(found, key=lambda r: (-found[r], r), default='')
        if not any(self.listed.has(n, r) for r in alone):
            alone = listed or alone or found
        elif commonest in listed and commonest not in alone:
            alone = dict(alone, **listed)
        return ', '.join(self.different(n, alone))

    def is_functional(self, n, rendering):
        """Whether a rendering has nothing but function words and "like", "more" and "very"."""
        return not any(self.listed.has_meaning(n, w) and w not in QUALIFIERS for w in rendering.split())

    def meant(self, n, counts):
        """The renderings to take a gloss from: those that Strong's entry lists, and others that
        are common enough, which takes less of one that shares a word with the list. Of a number
        with a meaning of its own no other function word counts, however common."""
        total = sum(counts.values())
        lexical = self.with_content[n] * 2 >= total
        # "ye" in "ye are" is no word for ἐστέ. "him" is one for αὐτός, whose list has `[him-] self`.
        own = {PRONOUNS.get(s.lower()) for phrase in self.listed.of(n) for w in phrase for s in w.spellings}
        any_pronoun = not {'self', 'selves'}.isdisjoint(self.listed.spelled(n))

        def is_meant(rendering, times):
            if self.listed.has(n, rendering):
                return True
            if self.is_functional(n, rendering):
                return (not lexical and (any_pronoun or PRONOUNS.get(rendering) in own | {None})
                        and (times >= 0.2 * total or times >= 3 and times >= 0.1 * total))
            return (times >= 0.2 * total or times >= 2 and times >= 0.1 * total or times >= 3 and times >= 0.02 * total
                    or times >= 2 and self.listed.match(n, rendering.split()).content > 0)

        meant = {r: times for r, times in counts.items() if is_meant(r, times)} or counts
        # "sore" in "wept sore" is a word for no word of the Hebrew, and Strong's entry marks it so.
        meant = {r: times for r, times in meant.items() if times >= 3 and times >= 0.15 * total
                 or not self.listed.has(n, r) or not self.listed.is_signed(n, r)} or meant
        if n in NEGATIVE_NUMBERS and not lexical:       # οὐδέπω is "not yet", and "yet" beside a "never"
            meant = {r: times for r, times in meant.items()
                     if (NEGATIVES | {'neither', 'nor', 'lest', 'nay'}).intersection(r.split())} or meant
        return meant

    def key_of(self, n, rendering):
        """(whether it is a name, its dictionary form), by which its forms are counted together:
        "opened the mouth" and "openeth his mouth" are one."""
        first, words = self.spelling_in_a_gloss(n, rendering).split()[0], rendering.split()
        words = words[:1] + [w for w in words[1:-1] if w not in DETERMINERS] + words[1:][-1:]
        return (first[0].isupper() and self.english.is_name(first),
                PRONOUNS.get(rendering) or ' '.join(map(self.english.lemma, words)))

    def different(self, n, counts, chosen=()):
        """Up to three renderings, those `chosen` before among them, of which none repeats another."""
        counts = self.meant(n, counts)
        groups = collections.defaultdict(collections.Counter)       # key_of -> {rendering: times}
        for rendering, times in counts.items():
            if times:
                groups[self.key_of(n, rendering)][rendering] = times
        total = sum(counts.values())
        chosen = [(text, self.roots(text), None) for text in chosen]
        lexical = self.with_content[n] * 4 >= total         # the number is no mere pronoun or preposition
        for key, group in sorted(groups.items(), key=lambda item: (-sum(item[1].values()), item[0][1], item[0][0])):
            times = sum(group.values())
            if len(chosen) == 3:
                break
            functional = self.is_functional(n, key[1])
            if chosen and key[1] in {'a', 'an', 'the', 'and'} | ({'be', 'have', 'do'} if lexical else set()):
                continue
            if chosen and times < total * (0.04 if functional else 0.0015 if lexical else 0.02):
                continue
            text = self.spelling_in_a_gloss(n, self.shown_form(n, key[1], group))
            roots, words, before = self.roots(text), set(text.split()), chosen
            if chosen and chosen[-1][2] == times and self.adds_to(n, text, chosen[-1][0]):
                before = chosen[:-1]        # "would to God" is as common as "would", and says more
            if (len(', '.join([said for said, _, _ in before] + [text])) <= GLOSS_LIMIT
                    and not any(self.repeats(roots, others, times / total) or words <= set(said.split())
                                or words >= set(said.split()) for said, others, _ in before)):
                chosen = before + [(text, roots, times)]
        return [text for text, _, _ in chosen]

    def adds_to(self, n, text, said):
        """Whether a rendering is another and more words of the same listed translation."""
        words, match = text.split(), self.listed.match(n, text.lower().split())
        return set(words) > set(said.split()) and match.complete and all(
            i in match.words and not match.words[i].signed for i, w in enumerate(words) if w not in FUNCTION_WORDS)

    def is_only_in_company(self, n):
        """Whether the words are those of two numbers together, and no one of them prevails:
        "twelve", "fifteen" and "eighteen" for עשׂר, which is ten."""
        lines, own = sum(self.found[n].values()), sum(self.alone[n].values())
        return lines >= 20 and own * 20 < lines and max(self.found[n].values()) * 2 < lines

    def says_nothing(self, n):
        """Whether the KJV's lines have only function words for a number, and none that Strong's
        entry lists: `it` and `be` for ἐνδέχεται, "can be"."""
        return not any(self.listed.has(n, r) for r in self.found[n]) and not any(
            self.listed.has_meaning(n, w) for r in +self.alone[n] or self.found[n] for w in r.split())

    def gloss_by_the_original(self, n, listed, glosses):
        """The gloss of a number that the KJV's lines leave out of most of its verses (כֹּל, "all",
        has 24 of 4,241). Those few lines say little, so the words are the ones Strong's entry
        lists as the KJV's (`listed`), in the order of their use in the interlinear glosses."""
        candidates = {w.lower() for w in listed} | {r for r in self.found[n] if ' ' not in r}
        candidates -= {'a', 'an', 'the', 'and', 'o'} | {w for w in candidates if self.english.lemma(w) in candidates - {w}}
        chosen, strongest = [], 0
        while len(chosen) < 3:
            strength = {}
            for word in candidates:
                # "from before" says nothing of "from" once "before" is taken.
                times = sum(t for words, t in glosses.of[n].items() if word in words and words.isdisjoint(chosen))
                if times:
                    strength[word] = times * math.log(times / glosses.count_of[n] / (glosses.words[word] / glosses.total))
            best = min(strength, key=lambda w: (-strength[w], w), default=None)
            strongest = strongest or strength.get(best, 0)
            if best is None or strength[best] <= 0.03 * strongest:
                break
            candidates.remove(best)
            if not any(self.repeats(self.roots(best), self.roots(other), 0) for other in chosen):
                chosen.append(best)
        chosen = [word.upper() if word in 'io' else word for word in chosen]
        least = 5 if chosen else 2
        often = {r: times for r, times in self.found[n].items() if times >= least}
        return ', '.join(self.different(n, often, chosen)) or self.gloss(n)

    def shown_form(self, n, lemma, group):
        """The form that Strong's entry lists, if one in twenty of the KJV's for this number is
        it: `create`, not `created`, and `foot`, but `judges`. Otherwise a word's own form, if the
        KJV has it often enough: of a verb in one case of twenty, of a noun in one of four
        (`weeping`, not `weep`). Otherwise, and of a pronoun, the commonest form."""
        total, ranked = sum(group.values()), sorted(group, key=lambda r: (-group[r], r))
        commonest = ranked[0]
        listed = {' '.join(w.spellings[0].lower().replace('-', '') for w in phrase if w.needed) for phrase in self.listed.of(n)}
        if commonest in PRONOUNS or 'be' in lemma.split() and not (
                lemma == 'be' and lemma in listed and group[lemma] * 20 >= total and group[commonest] * 2 < total):
            return commonest
        noun = commonest.endswith('ing') and group[commonest] * 2 > total or all(
            any(w in PLURALS or w.endswith('s') for w in r.split()) for r in group if r != lemma)
        if group[lemma] * (4 if noun and (lemma not in listed or commonest.endswith('ing')) else 20) >= total:
            return lemma
        pieces = {s.lower() for phrase in self.listed.of(n) if len(phrase) == 1 for s in phrase[0].spellings}
        if commonest in pieces:
            return commonest
        return next((r for r in ranked if group[r] * 20 >= total and r in listed), commonest)

    def roots(self, text):
        """What a rendering says, as {(whether with a capital, root of the word)}."""
        words = text.split()
        content = [w for w in words if w.lower() not in FUNCTION_WORDS]
        if content:
            return {(w[0].isupper(), self.english.root(w)) for w in content}
        return {(False, PRONOUNS.get(w.lower(), self.english.lemma(w))) for w in words}

    @staticmethod
    def repeats(roots, others, share):
        """Whether a rendering says no more, or no less, than another. `share` is how much of
        the number's use it is."""
        if roots <= others or roots >= others:
            return True
        # "gods" is another word than "God" where it is common.
        plain, plain_others = {r for _, r in roots}, {r for _, r in others}
        return share < 0.05 and (plain <= plain_others or plain >= plain_others)


# ---------------------------------------------------------------- short meanings


# A second spelling with its own beta code and pronunciation, which some Greek definitions start with.
OTHER_SPELLING = re.compile(r'(?:or|and) [^ ]+(?: [^ ]+)? \[[^\]]*\] \{[^}]*\} \\[^\\]*\\')
# How a part of a definition starts that says where the word comes from or how it is used.
ABOUT_THE_WORD = re.compile(
    r'(an? )?(primary |primitive |enclitic |double |inseparable |prolonged )*(particle|negative|phrase|adverb|contraction|'
    r'comparative|superlative|feminine|neuter|masculine|participle|used|sometimes|of|from|another form)\b', re.I)


def meaning_defined(entry, module):
    """A short meaning out of an entry's definition: its first part that says what the word means.
    For the entries whose number the KJV is not tagged with."""
    definition = LIST.split(definition_of(entry, module))[0]
    definition = OTHER_SPELLING.sub('', definition)
    meanings = []
    for part in re.split(r';(?![^()]*\))', definition):
        if re.search(r'\d', part):
            continue            # another entry's number: where the word comes from
        part = re.sub(r'^\W*properly, ', 'properly: ', re.sub(r'\([^()]*\)', '', part).strip())
        sense, _, plainer = part.partition(' i.e. ')
        if part.startswith('properly: '):
            sense = plainer or sense[len('properly: '):]
        sense = re.sub(r'^as [^,]*, ', '', re.sub(r'\s+([,?!])', r'\1', re.sub(r'\s+', ' ', sense))).strip(' ,.')
        if sense and not ABOUT_THE_WORD.match(sense):
            meanings.append(sense)
    if not meanings:
        return ', '.join(words_listed(definition_of(entry, module))[:3])
    if len(meanings[0]) <= DEFINITION_GLOSS:
        return meanings[0]
    return meanings[0][:DEFINITION_GLOSS + 1].rpartition(' ')[0].rstrip(' ,')


# ---------------------------------------------------------------- Robinson's codes

# The words of an entry's fields, in the words of PSInterlinear's descriptions.
ORDINALS = {'first': '1st person', 'second': '2nd person', 'third': '3rd person'}
FIELD_WORDS = {
    'definite article': 'article',
    'posessive pronoun': 'possessive pronoun',      # the source has "poSessive"
    'either middle or passive': 'middle or passive',
    'imperative-sense participle': 'participle used as an imperative',
}
UNSTATED = 'no tense stated', 'no voice stated'
# The entries, and the lines after an entry's fields, that are not made of fields. The source
# prints the letters of the code in capitals: `CONJunction or conjunctive particle`.
LINE_WORDS = {
    'indeclinable numeral (adjective)': 'numeral, indeclinable',
    'indeclinable letter (noun)': 'letter of the alphabet, indeclinable',
    'indeclinable proper noun': 'proper noun, indeclinable',
    'indeclinable noun of other type': 'indeclinable noun of another type',
    'indeclinable pebffjver noun': 'indeclinable noun of another type',           # the source's text is damaged
    'irregular or ovoyr fbpvrgl impure form': 'irregular or impure form',         # in these two lines
    'aramaic transliterated word (indeclinable)': 'Aramaic word, indeclinable',
    'hebrew transliterated word (indeclinable)': 'Hebrew word, indeclinable',
    'adverb or adverb and particle combined': 'adverb',
    'conditional particle or conjunction': 'conditional conjunction',
    'conjunction or conjunctive particle': 'conjunction',
    'particle, disjunctive particle': 'particle',
    'attic': 'Attic form', 'attic form': 'Attic form', 'aeolic': 'Aeolic form',
    'apocopated form': 'shortened form',
    'middle significance': 'with a middle meaning',
    'particle attached': 'with a particle attached',
    'merged by crasis with a second word; declension is that of the second word': 'joined with another word',
}


def describe(entry, code):
    """A Robinson code in plain English: `Verb, aorist passive indicative, 3rd person singular`."""
    fields, others = {}, []         # of lines `Tense: Aorist`, and the other lines
    for line in re.split(r'<br ?/>', entry):
        name, colon, value = re.sub(r'\s+', ' ', re.sub('<[^>]+>', '', line)).strip().partition(': ')
        if colon:
            fields[name] = FIELD_WORDS.get(value.lower(), value.lower())
        elif name:
            others.append(LINE_WORDS.get(name.lower(), name.lower()))
    if code.endswith('-K'):
        others = ['joined with καί' if other == 'joined with another word' else other for other in others]
    tense, voice, mood = (fields.get(name, '') for name in ('Tense', 'Voice', 'Mood'))
    person, case = ORDINALS.get(fields.get('Person'), ''), fields.get('Case', '')
    number_, gender = fields.get('Number', ''), fields.get('Gender', '')
    unstated = [name for name, value in (('tense', tense), ('voice', voice)) if value.startswith(UNSTATED)]
    parts = [
        fields.get('Part of Speech') or others.pop(0),
        ' '.join(word for word in (tense, voice, mood) if word and not word.startswith(UNSTATED)),
        # A verb's person and number are one thing. A pronoun's number goes with its case.
        ' '.join(filter(None, (person, '' if case else number_))),
        ' '.join(filter(None, (case, number_, gender))) if case else '',
        fields.get('Degree', ''),
    ] + others + (['no %s stated' % ' or '.join(unstated)] if unstated else [])
    text = ', '.join(filter(None, parts))
    return text[:1].upper() + text[1:]


class Corrections:
    """The short meanings of meanings.tsv, `H2962<tab>before, not yet, ere`, which take the place
    of the ones the rules make. Each was read against the entry and the verses."""

    def __init__(self, path, content):
        self.meanings, self.problems = {}, []
        said = collections.defaultdict(set)     # number -> the words of the verses that have it
        for verse in content.verses:
            words = words_of(verse.text)
            for n in verse.tags:
                said[n].update(words)
        with open(path, encoding='utf-8') as lines:
            for line in lines:
                n, tab, meaning = line.rstrip('\n').partition('\t')
                if line.startswith('#') or not line.strip():
                    continue
                if not tab or n not in content.definitions or n in self.meanings:
                    self.problems.append('%r is not one correction of an entry' % line)
                    continue
                self.meanings[n] = meaning
                # In another form too: "hole" for "armholes", "commit" for "committed".
                known = said[n] | words_of(content.definitions[n])
                strange = [word for word in words_of(meaning)
                           if not any(word in other or other[:4] == word[:4] for other in known if len(word) > 1)
                           and word not in known]
                if strange:
                    self.problems.append('%s has %s, which is in neither its verses nor its entry' % (n, ', '.join(strange)))

    def correct(self, n, meaning):
        if n not in self.meanings:
            return meaning
        if self.meanings[n] == meaning:
            self.problems.append('%s is %r without its correction' % (n, meaning))
        return self.meanings[n]


def words_of(text):
    return set(re.findall(r"[^\W\d_]+", text.lower()))


def descriptions(entries, known):
    """{code: plain English} for every Robinson entry: PSInterlinear's own where it has the code,
    so that the two never differ. A number (`G5627`) has the description of the code it links to."""
    def of(code):
        target = re.fullmatch(r'@LINK (\S+)', entries[code].strip())
        if target:
            if target[1] not in entries:
                raise BuildError('Robinson %s links to %s, which is missing' % (code, target[1]))
            return of(target[1])
        return known.get(code) or describe(entries[code], code)

    return {code: of(code) for code in entries}


# ---------------------------------------------------------------- search text

MARKS = re.compile('[\u0300-\u036f\u0591-\u05c7\u1ab0-\u1aff\u1dc0-\u1dff\u20d0-\u20ff\ufe20-\ufe2f]')
SIGNS = re.compile("['’‘‛ʼʻʾʿ`´]")
FINALS = str.maketrans('ςךםןףץ', 'σכמנפצ')


def fold(text):
    """What a search compares. The app folds a query the same way: `PSSearchQuery.foldForIndex`,
    then final letters as the others, no signs for a breathing, an aleph or an ayin, and one
    space for anything else that is no letter or digit. The maqaf, Hebrew's hyphen, goes before
    the marks, which `foldForIndex` counts it among."""
    text = text.replace('\u05be', ' ')
    text = unicodedata.normalize('NFC', MARKS.sub('', unicodedata.normalize('NFD', text))).lower()
    return re.sub(r'[\W_]+', ' ', SIGNS.sub('', text).translate(FINALS)).strip()


def search_text(phrases):
    """` one | two | `, so that LIKE '% x%' finds a word that starts so, and '% x %' a whole one."""
    phrases = [p for p in collections.OrderedDict.fromkeys(phrases) if p]
    return ' %s | ' % ' | '.join(phrases) if phrases else ''


def english_search(texts):
    """A translation as readers type it, in each of the KJV's spellings: Beth–lehem in one word
    too, and Cæsar with "ae"."""
    spellings = []
    for text in texts:
        spellings += [fold(text), fold(re.sub('[-–]', '', text))]
    return search_text(spellings + [s.replace('æ', 'ae') for s in spellings])


def names_and_forms(module, headword, translit, spellings):
    """The search text of an entry's own word, and that of its inflections, from Strong's
    spelling of the word and the interlinear's of its uses."""
    own = fold(headword)
    spelled = collections.Counter()
    names = [own] + ([own.replace(' ', '')] if '\u05be' in headword else [])
    names.append(fold(translit))
    for (original, roman), times in spellings.items():
        spelled[fold(roman), fold(original) in [own] + own.split(' ')] += times
    ranked = sorted(spelled, key=lambda item: (-spelled[item], item))
    names += [roman for roman, is_own in ranked if is_own]
    if module == HEBREW:
        names += [name.replace('iy', 'i') for name in names]
    else:
        names += [name.replace('y', 'u') for name in names[1:]] + [
            re.sub('(?<![aeo])u', 'y', name) for name in names[1:]]     # not the u of ou, eu and au
    forms = [roman for roman, is_own in ranked if not is_own]
    forms = list(collections.OrderedDict.fromkeys(f for f in forms if f and f not in names))[:FORM_LIMIT]
    return search_text(names), search_text(forms)


# ---------------------------------------------------------------- sections

GREEK_LETTERS = ('Αα Alpha|Ββ Beta|Γγ Gamma|Δδ Delta|Εε Epsilon|Ζζ Zeta|Ηη Eta|Θθ Theta|Ιι Iota|Κκ Kappa|Λλ Lambda|Μμ Mu|'
                 'Νν Nu|Ξξ Xi|Οο Omicron|Ππ Pi|Ρρ Rho|Σσ Sigma|Ττ Tau|Υυ Upsilon|Φφ Phi|Χχ Chi|Ψψ Psi|Ωω Omega')
HEBREW_LETTERS = ('א Aleph|ב Bet|ג Gimel|ד Dalet|ה He|ו Vav|ז Zayin|ח Het|ט Tet|י Yod|כ Kaf|ל Lamed|מ Mem|נ Nun|ס Samekh|'
                  'ע Ayin|פ Pe|צ Tsadi|ק Qof|ר Resh|ש Shin|ת Tav')
# The codes of each part of speech start alike, and stand together in the module.
PARTS_OF_SPEECH = (
    ('Verbs', ('V',)), ('Nouns', ('N',)), ('Adjectives', ('A',)), ('Articles', ('T',)),
    ('Personal pronouns', ('P',)), ('Demonstrative pronouns', ('D',)), ('Relative pronouns', ('R',)),
    ('Reflexive pronouns', ('F',)), ('Reciprocal pronouns', ('C',)), ('Possessive pronouns', ('S',)),
    ('Interrogative pronouns', ('I',)), ('Indefinite pronouns', ('X',)), ('Correlative pronouns', ('K',)),
    ('Correlative or interrogative pronouns', ('Q',)), ('Adverbs', ('ADV',)), ('Conjunctions', ('COND', 'CONJ')),
    ('Prepositions', ('PREP',)), ('Particles', ('PRT',)), ('Interjections', ('INJ',)), ('Hebrew words', ('HEB',)),
    ('Aramaic words', ('ARAM',)))
CODES_BY_NUMBER = 'Codes by number'


def letter_sections(headwords, letters):
    """Which letter each headword is under, as indexes. Strong's order is the alphabet's but for
    a few strays, and every letter has to be one run. Of all the ways to cut the list into runs
    in alphabet order this is the one that puts the most words under their own letter."""
    # best[l]: the most words under their own letter so far, when the last one is under letter l.
    best, moves = [0] * len(letters), []
    for headword in headwords:
        first, came_from, highest = fold(headword)[:1], [], 0
        for l in range(len(letters)):
            if best[l] > best[highest]:
                highest = l
            came_from.append(highest)
        best = [best[came_from[l]] + (first in letters[l]) for l in range(len(letters))]
        moves.append(came_from)
    l = max(range(len(letters)), key=lambda l: (best[l], l))
    under = []
    for came_from in reversed(moves):
        under.append(l)
        l = came_from[l]
    return under[::-1]


def sections_of(module, keys, headwords):
    """[(label, name)] of a module's sections and, for each of its entries, the index of its
    own, or None for a number that Strong did not use."""
    if module == ROBINSON:
        numbered = len(PARTS_OF_SPEECH)
        section_of = {start: i for i, (_, starts) in enumerate(PARTS_OF_SPEECH) for start in starts}
        sections = [(name, name) for name, _ in PARTS_OF_SPEECH] + [(CODES_BY_NUMBER, CODES_BY_NUMBER)]
        found = [numbered if re.fullmatch(r'G\d+', key) else section_of.get(key.partition('-')[0]) for key in keys]
        if None in found:
            raise BuildError('Robinson has a code of no known part of speech: ' + keys[found.index(None)])
        return sections, found
    letters = [line.split(' ') for line in (GREEK_LETTERS if module == GREEK else HEBREW_LETTERS).split('|')]
    under = iter(letter_sections([h for h in headwords if h], [fold(letter) for letter, _ in letters]))
    return [(letter[0], name) for letter, name in letters], [next(under) if h else None for h in headwords]


# ---------------------------------------------------------------- output

SCHEMA = '''
    CREATE TABLE content_meta(key TEXT PRIMARY KEY, value TEXT) WITHOUT ROWID;
    CREATE TABLE entries(
        id INTEGER PRIMARY KEY, module INTEGER NOT NULL, key TEXT NOT NULL, headword TEXT NOT NULL,
        translit TEXT NOT NULL, gloss TEXT NOT NULL, names TEXT NOT NULL, forms TEXT NOT NULL,
        occurrences INTEGER NOT NULL, kjv_verses INTEGER NOT NULL,
        original_verses INTEGER NOT NULL, search_verses INTEGER NOT NULL, section INTEGER, UNIQUE(module, key));
    CREATE TABLE sections(id INTEGER PRIMARY KEY, module INTEGER NOT NULL, label TEXT NOT NULL, name TEXT NOT NULL);
    CREATE TABLE renderings(entry INTEGER, rank INTEGER, text TEXT, count INTEGER, search TEXT,
        PRIMARY KEY(entry, rank)) WITHOUT ROWID;
    CREATE TABLE links(target INTEGER, source INTEGER, PRIMARY KEY(target, source)) WITHOUT ROWID;
    CREATE VIRTUAL TABLE definitions USING fts5(definition, content='', columnsize=0, detail=none,
        tokenize='unicode61 remove_diacritics 2');
'''
TABLES = {'entries': 13, 'sections': 4, 'renderings': 5, 'links': 2}

Entry = collections.namedtuple('Entry', 'id module key headword translit gloss names forms '
                                        'occurrences kjv_verses original_verses search_verses section')


class Lexicon:
    """The rows of the output."""

    def __init__(self, content, interlinear):
        self.entries, self.sections, self.renderings, self.links, self.definitions = [], [], [], [], []
        self.revision = interlinear.revision
        occurrences, kjv = collections.Counter(), collections.defaultdict(set)
        for verse in content.verses:
            occurrences.update(verse.tags)
            for n in verse.tags:
                kjv[n].add(verse.place)
        words = Renderings(content, interlinear)
        corrections = Corrections(CORRECTIONS, content)
        codes = descriptions(content.entries[ROBINSON], interlinear.descriptions)
        ids = {}
        for module in MODULES:
            for key in content.entries[module]:
                ids[module, key] = len(ids) + 1
        for index, module in enumerate(MODULES):
            entries = content.entries[module]
            parsed = {key: (key, '') if module == ROBINSON else parse_lexeme(entry) for key, entry in entries.items()}
            unknown = [key for key in entries if not parsed[key][0] and not plain_text(entries[key]).endswith(NOT_USED)]
            if unknown:
                raise BuildError('%s has entries with no headword: %s' % (module, ', '.join(unknown)))
            sections, under = sections_of(module, list(entries), [parsed[key][0] for key in entries])
            first_section = len(self.sections) + 1
            self.sections += [(first_section + i, index, label, name) for i, (label, name) in enumerate(sections)]
            for (key, entry), section in zip(entries.items(), under):
                entry_id, (headword, translit) = ids[module, key], parsed[key]
                n = None if module == ROBINSON else LETTER[module] + str(int(key))
                ranked = []
                if module == ROBINSON:
                    gloss, definition = codes[key], codes[key]
                    code = fold(key)
                    names, forms = search_text([code, code.replace(' ', '')]), ''
                elif not headword:
                    gloss, definition, names, forms = NOT_USED.capitalize(), '', '', ''
                else:
                    definition = definition_of(entry, module)
                    ranked = words.ranked(n)
                    searches = len(kjv[n] | interlinear.verses[n])
                    if n == OBJECT_MARK:
                        gloss = OBJECT_MARK_GLOSS
                    elif not ranked or words.is_only_in_company(n):
                        gloss = meaning_defined(entry, module)
                    elif words.says_nothing(n):
                        gloss = words.listed.whole(n) or meaning_defined(entry, module)
                    elif len(kjv[n]) * 2 < searches and searches >= UNDERTAGGED_FROM:
                        gloss = words.gloss_by_the_original(n, words_listed(definition), interlinear.glosses)
                    else:
                        gloss = words.gloss(n)
                    gloss = corrections.correct(n, gloss)
                    # H5019 has its transliteration in the tag that others have their pronunciation in.
                    tagged = PRONUNCIATION_TAG.search(entry)
                    roman = translit or (plain_text(SUPERSCRIPT.sub(r'\1', tagged[1])) if tagged else '')
                    names, forms = names_and_forms(module, headword, roman, interlinear.spellings[n])
                self.entries.append(Entry(
                    entry_id, index, key, headword, translit, gloss, names, forms, occurrences[n],
                    len(kjv[n]), len(interlinear.verses[n]), len(kjv[n] | interlinear.verses[n]),
                    None if section is None else first_section + section))
                self.renderings += [(entry_id, rank, text, times, english_search([text] + others))
                                    for rank, (text, times, others) in enumerate(ranked)]
                if definition:
                    self.definitions.append((entry_id, definition))
                for target in sorted(set(re.findall(r'sword://([^/"]+)/([^"]+)"', entry))):
                    if target not in ids:
                        raise BuildError('%s %s links to %s %s, which is missing' % ((module, key) + target))
                    if ids[target] != entry_id:
                        self.links.append((ids[target], entry_id))
        self.links.sort()
        if corrections.problems:
            raise BuildError('meanings.tsv: %d faults:\n%s'
                             % (len(corrections.problems), '\n'.join(corrections.problems[:40])))

    def meta(self):
        count = collections.Counter(entry.module for entry in self.entries)
        meta = {'schemaVersion': SCHEMA_VERSION, 'module': 'KJV', 'entryCount': str(len(self.entries)),
                'interlinearRevision': self.revision}
        meta.update({'entryCount.' + module: str(count[i]) for i, module in enumerate(MODULES)})
        return meta


def check(lexicon):
    """Refuses a file with something in it that a reader should not see, or that the app's
    queries do not expect."""
    problems = []
    listed = collections.Counter()
    for entry_id, _, _, times, _ in lexicon.renderings:
        listed[entry_id] += times
    for entry in lexicon.entries:
        where = '%s %s' % (MODULES[entry.module], entry.key)
        limit = DESCRIPTION_LIMIT if MODULES[entry.module] == ROBINSON else GLOSS_LIMIT
        if not entry.headword and entry.gloss != NOT_USED.capitalize():
            problems.append(where + ' has no headword')
        if not entry.gloss.strip() or len(entry.gloss) > limit:
            problems.append('%s has a gloss of %d characters: %r' % (where, len(entry.gloss), entry.gloss))
        if (entry.section is None) != (not entry.headword):
            problems.append('%s is in section %s' % (where, entry.section))
        if entry.headword and not entry.names.startswith(' %s | ' % fold(entry.headword)):
            problems.append('%s cannot be found by its headword' % where)
        if MODULES[entry.module] == ROBINSON and re.search('[a-z][A-Z]', entry.gloss):
            problems.append('%s has a capital inside a word: %s' % (where, entry.gloss))
        if re.search('[\u0370-\u03ff]', entry.translit):
            problems.append('%s has a Greek letter in its transliteration: %s' % (where, entry.translit))
        if re.search(r'[<>{}\\]|&#?\w+;', entry.headword + entry.translit + entry.gloss):
            problems.append('%s has markup in it' % where)
        if not max(entry.kjv_verses, entry.original_verses) <= entry.search_verses <= entry.kjv_verses + entry.original_verses:
            problems.append('%s is in %d verses' % (where, entry.search_verses))
        if entry.kjv_verses > entry.occurrences or listed[entry.id] > entry.occurrences:
            problems.append('%s occurs %d times, in %d verses, %d times in its renderings'
                            % (where, entry.occurrences, entry.kjv_verses, listed[entry.id]))
    # A section is one unbroken run of the entries that are listed, and none is empty.
    runs = []
    for entry in lexicon.entries:
        if entry.section is not None and entry.section not in runs[-1:]:
            runs.append(entry.section)
    if sorted(runs) != [section[0] for section in lexicon.sections]:
        problems.append('a section is empty or in pieces: %s' % runs)
    letters = [section for section, module, _, _ in lexicon.sections if MODULES[module] != ROBINSON]
    if [section for section in runs if section in letters] != letters:
        problems.append('the letters are not in alphabet order: %s' % runs)
    if problems:
        raise BuildError('%d faults:\n%s' % (len(problems), '\n'.join(problems[:40])))


def write(path, lexicon):
    temporary = path + '.new'
    if os.path.exists(temporary):
        os.remove(temporary)
    db = sqlite3.connect(temporary, isolation_level=None)
    db.execute('PRAGMA page_size = 4096')
    db.execute('PRAGMA journal_mode = DELETE')
    db.executescript(SCHEMA)
    db.execute('BEGIN')
    db.executemany('INSERT INTO content_meta VALUES (?, ?)', sorted(lexicon.meta().items()))
    for table, columns in TABLES.items():
        db.executemany('INSERT INTO %s VALUES (%s)' % (table, ', '.join('?' * columns)), getattr(lexicon, table))
    db.executemany('INSERT INTO definitions(rowid, definition) VALUES (?, ?)', lexicon.definitions)
    db.execute("INSERT INTO definitions(definitions) VALUES ('optimize')")
    db.execute('COMMIT')
    db.execute('VACUUM')
    problem = db.execute('PRAGMA integrity_check').fetchone()[0]
    db.close()
    if problem != 'ok':
        raise BuildError('the file that was written is damaged: ' + problem)
    os.replace(temporary, path)


def main():
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--content', required=True, help='PSContent.sqlite')
    parser.add_argument('--interlinear', required=True, help='PSInterlinear.sqlite')
    parser.add_argument('--output', required=True, help='PSLexicon.sqlite, replaced if it exists')
    arguments = parser.parse_args()
    try:
        lexicon = Lexicon(Content(arguments.content), Interlinear(arguments.interlinear))
        check(lexicon)
        write(arguments.output, lexicon)
    except (BuildError, OSError, sqlite3.Error) as error:
        sys.exit('build_lexicon: %s' % error)
    for key, value in sorted(lexicon.meta().items()):
        print('%s = %s' % (key, value))
    for table in list(TABLES) + ['definitions']:
        print('%s: %d rows' % (table, len(getattr(lexicon, table))))
    print('%s: %.1f MB' % (arguments.output, os.path.getsize(arguments.output) / 1e6))


if __name__ == '__main__':
    main()
