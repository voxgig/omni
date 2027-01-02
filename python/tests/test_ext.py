# RUN: python3 -m unittest discover -s tests -k Ext
#
# The capability suite: spec/ext.json requires ctxargs, fn and wait, and
# every port that carries them runs it, beside the runner flag `all`.

import os
import re
import unittest

from voxgig_omni import CAPABILITIES, OmniError, checkpattern, jsonstr, loadspec, makeRunner, matchval

try:
    from .fib import fib, fibinfo, fibrange, fibseq
except ImportError:
    from fib import fib, fibinfo, fibrange, fibseq


def specfile(name):
    directory = os.path.dirname(os.path.abspath(__file__))
    for _i in range(8):
        cand = os.path.join(directory, 'spec', name)
        if os.path.exists(cand):
            return cand
        directory = os.path.dirname(directory)
    raise FileNotFoundError('omni: spec not found: ' + name)


# The pattern pins reach matchval and checkpattern through these subjects,
# which count their calls so that the suite can tell a skipped entry.
patterncalls = 0


def matchvalsubject(want, base):
    global patterncalls
    patterncalls += 1
    return matchval(want, base)


def checkpatternsubject(source):
    global patterncalls
    patterncalls += 1
    return checkpattern(source) or ''


def patternentries(val):
    """The entries of a loaded spec that go to one of the two pattern subjects."""
    if isinstance(val, list):
        return sum(patternentries(item) for item in val)
    if not isinstance(val, dict):
        return 0
    count = 1 if val.get('fn') in ('matchval', 'checkpattern') else 0
    return count + sum(patternentries(val[key]) for key in val)


def fibprovider():
    subjects = {'fib': fib, 'fibseq': fibseq, 'fibrange': fibrange, 'fibinfo': fibinfo,
                'matchval': matchvalsubject, 'checkpattern': checkpatternsubject}
    return {
        'subject': lambda name: subjects.get(name),
        'contextify': lambda val: {**val, 'mark': 'CTX'},
    }


def fibshifted(ctx, start, end):
    """The ctxargs subject: the context comes first, and must arrive
    contextified with its client attached."""
    if ctx.get('mark') != 'CTX' or ctx.get('client') is None:
        raise ValueError('fib: context not delivered')
    return fibrange(start + ctx['shift'], end + ctx['shift'])


def runner(spec, name='fib'):
    return makeRunner(spec, fibprovider())(name)


def v1(requires, entries):
    return {'OMNI': {'version': 1, 'requires': requires}, 'fib': {'g': {'set': entries}}}


OUTSIDE = 'pattern outside the subset: '

# The two halves of a character past the BMP, and the character.
HIGH = '\ud83d'
LOW = '\ude00'
PAIR = '\U0001f600'


class TestExt(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        cls.R = runner(specfile('ext.json'))

    def test_capabilities(self):
        for cap in ('ctxargs', 'fn', 'wait'):
            self.assertIn(cap, CAPABILITIES)

    def test_ctxargs(self):
        self.R['runset'](self.R['spec']['ctxargs'], fibshifted)

    def test_fn(self):
        self.R['runset'](self.R['spec']['fn'], fib)

    def test_wait(self):
        self.R['runset'](self.R['spec']['wait'], fib)

    def test_pattern(self):
        global patterncalls
        P = runner(specfile('ext.json'), 'pattern')
        patterncalls = 0
        for name in P['spec']:
            P['runset'](P['spec'][name])
        entries = patternentries(loadspec(specfile('ext.json')))
        self.assertGreater(entries, 0)
        self.assertEqual(patterncalls, entries)


class TestExtRunner(unittest.TestCase):

    def refuses(self, run, pattern):
        with self.assertRaises(OmniError) as caught:
            run()
        self.assertRegex(str(caught.exception), re.compile(pattern, re.S))

    def test_waiting_entry_that_passes_fails(self):
        R = runner(v1(['wait'], [{'in': 5, 'out': 5, 'wait': {'cause': 'gone#1'}}]))
        self.refuses(lambda: R['runset'](R['spec']['g'], fib), r'\[0\]: stale wait: gone#1')

    def test_wait_flag_holds_by_id(self):
        R = runner(v1([], [{'id': 'a', 'in': 6, 'out': 9}, {'in': 7, 'out': 13}]))
        R['runsetflags'](R['spec']['g'], {'wait': {'a': {'cause': 'flag#1'}}}, fib)

    def test_wait_flag_fails_when_entry_passes(self):
        R = runner(v1([], [{'id': 'a', 'in': 6, 'out': 8}]))
        self.refuses(lambda: R['runsetflags'](R['spec']['g'], {'wait': {'a': {'cause': 'flag#1'}}}, fib),
                     r'stale wait: flag#1')

    def test_wait_flag_must_name_entry(self):
        R = runner(v1([], [{'id': 'a', 'in': 6, 'out': 8}]))
        self.refuses(lambda: R['runsetflags'](R['spec']['g'], {'wait': {'zz': {'cause': 'c'}}}, fib),
                     r'wait names no entry: zz')

    def test_wait_needs_cause(self):
        R = runner(v1(['wait'], [{'in': 6, 'out': 9, 'wait': {}}]))
        self.refuses(lambda: R['runset'](R['spec']['g'], fib), r'entry wait has no cause')

    def test_wait_and_fn_unknown_unless_required(self):
        W = runner(v1([], [{'in': 6, 'out': 9, 'wait': {'cause': 'c'}}]))
        self.refuses(lambda: W['runset'](W['spec']['g'], fib), r'unknown entry field: wait')
        F = runner(v1([], [{'fn': 'fib', 'in': 6, 'out': 8}]))
        self.refuses(lambda: F['runset'](F['spec']['g'], fib), r'unknown entry field: fn')

    def test_unknown_fn_is_spec_error(self):
        R = runner(v1(['fn'], [{'fn': 'nope', 'in': 6, 'out': 8}]))
        self.refuses(lambda: R['runset'](R['spec']['g'], fib), r'unknown fn: nope')

    def test_ctx_with_args_needs_ctxargs(self):
        N = runner(v1([], [{'ctx': {'shift': 0}, 'args': [0, 1], 'out': [0, 1]}]))
        self.refuses(lambda: N['runset'](N['spec']['g'], fibshifted), r'more than one of in, args, ctx')
        I = runner(v1(['ctxargs'], [{'in': 1, 'ctx': {'shift': 0}, 'out': [0]}]))
        self.refuses(lambda: I['runset'](I['spec']['g'], fibshifted), r'entry has in beside args or ctx')

    def test_legacy_spec_ignores_fn_and_wait(self):
        R = runner({'fib': {'g': {'set': [{'in': 6, 'out': 8, 'fn': 'nope', 'wait': {'cause': 'c'}}]}}})
        R['runset'](R['spec']['g'], fib)

    def test_raising_hook_is_entry_error(self):
        def boom(_val):
            raise ValueError('contextify boom')

        provider = {'subject': lambda _name: fib, 'contextify': boom}

        def run(spec):
            return makeRunner(spec, provider)('fib')

        E = run(v1([], [{'ctx': {'n': 6}, 'err': 'contextify boom'}]))
        E['runset'](E['spec']['g'], fib)
        U = run(v1([], [{'ctx': {'n': 6}, 'out': 8}]))
        self.refuses(lambda: U['runset'](U['spec']['g'], fib),
                     r'\[0\]: unexpected error\n\s+actual:\s+contextify boom')
        W = run(v1(['wait'], [{'ctx': {'n': 6}, 'out': 8, 'wait': {'cause': 'hook#1'}}]))
        W['runset'](W['spec']['g'], fib)

        def subject(name):
            if 'boom' == name:
                raise ValueError('subject boom')
            return fib

        F = makeRunner(v1(['fn'], [{'fn': 'boom', 'in': 6, 'err': 'subject boom'}]),
                       {'subject': subject})('fib')
        F['runset'](F['spec']['g'], fib)

    def test_waiting_entry_holds_prestart_hook_error(self):
        def subject(name):
            if 'boom' == name:
                raise ValueError('subject boom')
            return fib if 'fib' == name else None

        def run(spec):
            return makeRunner(spec, {'subject': subject})('fib')

        H = run(v1(['fn', 'wait'], [{'fn': 'boom', 'in': 6, 'out': 8, 'wait': {'cause': 'hook#2'}}]))
        H['runset'](H['spec']['g'], fib)
        S = run(v1(['fn', 'wait'], [{'fn': 'boom', 'in': 6, 'err': 'subject boom', 'wait': {'cause': 'hook#3'}}]))
        self.refuses(lambda: S['runset'](S['spec']['g'], fib), r'\[0\]: stale wait: hook#3')

    def test_fn_needs_no_default_subject(self):
        provider = {'subject': lambda name: fib if 'fibx' == name else None}

        def run(spec):
            return makeRunner(spec, provider)('fib')

        R = run(v1(['fn'], [{'fn': 'fibx', 'in': 6, 'out': 8}]))
        R['runset'](R['spec']['g'])
        N = run(v1(['fn'], [{'fn': 'fibx', 'in': 6, 'out': 8}, {'in': 6, 'out': 8}]))
        self.refuses(lambda: N['runset'](N['spec']['g']), r'^omni: no test subject for: fib$')
        L = run(v1([], [{'in': 6, 'out': 8}]))
        self.refuses(lambda: L['runset'](L['spec']['g']), r'^omni: no test subject for: fib$')

    def test_wait_found_by_own_id(self):
        R = runner(v1([], [{'id': 'constructor', 'in': 6, 'out': 8}, {'id': 'toString', 'in': 7, 'out': 13}]))
        R['runset'](R['spec']['g'], fib)
        R['runsetflags'](R['spec']['g'], {'wait': {}}, fib)

    def test_all_reports_every_failure(self):
        R = runner(v1([], [{'in': 5, 'out': 6}, {'in': 6, 'out': 8}, {'in': 7, 'out': 14}]))
        self.refuses(lambda: R['runsetflags'](R['spec']['g'], {'all': True}, fib),
                     r'^omni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch')
        self.refuses(lambda: R['runset'](R['spec']['g'], fib), r'^omni: fib\[0\]: result mismatch')

    def test_pattern_outside_the_subset_fails_the_entry(self):
        R = runner(v1([], [
            {'in': -3, 'err': '/index+?/'},
            {'in': 5, 'out': 5, 'match': {'out': '/5{,2}/'}},
            {'in': 6, 'out': 8},
        ]))
        lazy = ('omni: fib[0]: ' + OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts)'
                ' at 6: /index+?/\n  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}')
        count = ('omni: fib[1]: ' + OUTSIDE + 'a { that opens no count (write \\{) at 1: /5{,2}/\n'
                 '  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}')

        with self.assertRaises(OmniError) as caught:
            R['runsetflags'](R['spec']['g'], {'all': True}, fib)
        self.assertEqual(str(caught.exception), 'omni: fib: 2 of 3 entries failed\n' + lazy + '\n' + count)

        with self.assertRaises(OmniError) as caught:
            R['runset'](R['spec']['g'], fib)
        self.assertEqual(str(caught.exception), lazy)


class TestExtPattern(unittest.TestCase):

    def raises(self, want, base, sentence):
        with self.assertRaises(OmniError) as caught:
            matchval(want, base)
        self.assertEqual(str(caught.exception), 'omni: ' + OUTSIDE + sentence)

    def test_matchval_raises_on_a_pattern_outside_the_subset(self):
        self.raises('/a+?/', 'aa', 'a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/')
        self.raises('/a{,3}/', 'a{,3}', 'a { that opens no count (write \\{) at 1: /a{,3}/')

    def test_equality_and_the_form_of_a_want_come_before_the_gate(self):
        for want, base in [
            ('/a+?/', '/a+?/'),
            ('a+?', 'xA+?x'),
            ('/a\n+?/', 'x/A\n+?/x'),
            ('/a\r+?/', 'x/A\r+?/x'),
            ('/a\u2028+?/', 'x/A\u2028+?/x'),
            ('/a\u2029+?/', 'x/A\u2029+?/x'),
            ('//', 'a//b'),
        ]:
            self.assertIs(matchval(want, base), True, ascii(want))

    def test_checkpattern_answers_with_nothing_or_one_sentence(self):
        self.assertIsNone(checkpattern('a+'))
        self.assertEqual(checkpattern('a+?'),
                         OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 2: /a+?/')
        self.assertEqual(checkpattern(''), OUTSIDE + 'an empty pattern at 0: //')

    def test_half_of_a_character_past_the_bmp_is_outside_wherever_it_stands(self):
        half = 'half of a character past the BMP at '
        for source, what in [
            (HIGH, half + '0'),
            (LOW, half + '0'),
            ('a' + LOW, half + '1'),
            (LOW + HIGH, half + '0'),
            ('\\' + HIGH, half + '1'),
            ('[' + HIGH + ']', half + '1'),
            ('a' + HIGH + '+', half + '1'),
            ('\\ud83d', half + '0'),
            ('\\ud83d\\ude00', half + '0'),
            (PAIR + '+', 'a quantifier on a character past the BMP (group it) at 2'),
            ('[' + PAIR + ']', 'a character past the BMP in a class at 1'),
        ]:
            self.assertEqual(checkpattern(source), OUTSIDE + what + ': /' + source + '/', ascii(source))
        self.assertIsNone(checkpattern('(?:' + PAIR + ')+'))
        self.raises('/' + HIGH + '/', 'a' + HIGH, half + '0: /' + HIGH + '/')

    def test_half_of_a_character_past_the_bmp_in_a_text_is_a_unit_like_any_other(self):
        for want, base, found in [
            ('/^.$/', HIGH, True),
            ('/^.$/', LOW, True),
            ('/^..$/', PAIR, True),
            ('/^.$/', PAIR, False),
            ('/^..$/', LOW + HIGH, True),
            ('/^[^a]$/', HIGH, True),
            ('/^\\W$/', LOW, True),
            ('/^\\w$/', LOW, False),
            ('/^\\S$/', HIGH, True),
            ('/a.b/', 'a' + HIGH + 'b', True),
            ('/^a.b$/', 'a' + PAIR + 'b', False),
            ('/\\bx/', HIGH + 'x', True),
            ('/^\\D\\D$/', LOW + LOW, True),
            ('x', HIGH + 'X' + LOW, True),
            (HIGH, HIGH, True),
            (HIGH, 'a' + HIGH + 'b', True),
        ]:
            self.assertIs(matchval(want, base), found, ascii([want, base]))

    def test_a_count_and_a_nesting_are_held_at_their_bounds_whatever_the_digits(self):
        for source in ['a{0999}', 'a{1000}', 'a{0,1000}', 'a{1000,}', '((a{10}){10}){10}', '(a{0}){1000}',
                       '(a{1000}){0}', '(a?){1000}', '(a{1000})*', '\\xff', '\\uffff', '\\u0000',
                       '[\\x00-\\uffff]', '\\ud7ff\\ue000']:
            self.assertIsNone(checkpattern(source), source)
        for source in ['a{1001}', 'a{01000}', 'a{1000,1001}', 'a{4294967297}', 'a{18446744073709551617}',
                       'a{99999999999999999999}']:
            self.assertEqual(checkpattern(source), OUTSIDE + 'a count past 1000 at 1: /' + source + '/')
        self.assertEqual(checkpattern('a{2,1}'), OUTSIDE + 'a count out of order at 1: /a{2,1}/')
        for source in ['((a{10}){10}){11}', '(a{2}){501}']:
            self.assertEqual(checkpattern(source),
                             OUTSIDE + 'counts that multiply past 1000 at 0: /' + source + '/')

        def nest(opening, depth):
            return opening * depth + 'a' + ')' * depth

        self.assertIsNone(checkpattern(nest('(', 50)))
        self.assertIsNone(checkpattern(nest('(?:', 50)))
        self.assertEqual(checkpattern(nest('(', 51)),
                         OUTSIDE + 'groups nested past 50 at 50: /' + nest('(', 51) + '/')

        long = 'a' * 70000
        self.assertIsNone(checkpattern(long + 'b'))
        self.assertEqual(checkpattern(long + '+?'),
                         OUTSIDE + 'a lazy quantifier (the greedy one matches the same texts) at 70001: /'
                         + long + '+?/')

    def test_a_text_is_matched_whole_from_the_empty_one_to_a_thousand_units(self):
        self.assertIs(matchval('/^$/', ''), True)
        self.assertIs(matchval('/a/', ''), False)
        text = 'a' + 'x' * 1000 + 'b'
        self.assertIs(matchval('/^a[^b]{1000}b$/', text), True)
        self.assertIs(matchval('/^a[^b]{999}b$/', text), False)
        self.assertIs(matchval('/^(?:ax*)+b$/', text), True)
        pairs = PAIR * 500
        self.assertIs(matchval('/^.{1000}$/', pairs), True)
        self.assertIs(matchval('/^.{999}$/', pairs), False)


class TestExtKeys(unittest.TestCase):

    def test_jsonstr_writes_the_keys_of_a_map_in_the_order_of_their_code_units(self):
        made = {}
        for key in ['b', 'a', '\uffee', PAIR, '10', '9', '\u00e9', 'e\u0301', 'Z']:
            made[key] = 1
        self.assertEqual(
            jsonstr(made),
            '{"10":1,"9":1,"Z":1,"a":1,"b":1,"e\u0301":1,"\u00e9":1,"' + PAIR + '":1,"\uffee":1}')


if __name__ == '__main__':
    unittest.main()
