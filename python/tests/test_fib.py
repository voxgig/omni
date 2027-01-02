# RUN: python3 -m unittest discover -s tests
# RUN-SOME: python3 -m unittest discover -s tests -k basic
#
# The Fibonacci conformance suite: every omni port runs this same set of
# groups, from the same spec/fib.json, against the same fib library.

import os
import sys
import tempfile
import unittest
from fractions import Fraction

from voxgig_omni import OmniError, deepequal, makeRunner, matchval
from voxgig_omni.runner import loadspec
from voxgig_omni.util import jsonstr, numstr

try:
    from .fib import fib, fibinfo, fibrange, fibseq
except ImportError:
    from fib import fib, fibinfo, fibrange, fibseq


def specfile(name):
    """Find the shared spec directory by walking up from this file."""
    directory = os.path.dirname(os.path.abspath(__file__))
    for _i in range(8):
        cand = os.path.join(directory, 'spec', name)
        if os.path.exists(cand):
            return cand
        directory = os.path.dirname(directory)
    raise FileNotFoundError('omni: spec not found: ' + name)


def fibprovider(shift):
    """The provider hosts the system under test.

    `shift` offsets the Fibonacci index, so that a client-specific subject
    is observably different. `contextify` marks the map, so the context
    group can prove the hook ran.
    """
    subjects = {
        'fib': lambda n: fib(n + shift if isinstance(n, (int, float)) else n),
        'fibseq': fibseq,
        'fibrange': fibrange,
        'fibinfo': fibinfo,
    }

    return {
        'subject': lambda name: subjects.get(name),
        'client': lambda options: fibprovider(options.get('shift') or 0),
        'contextify': lambda val: {**val, 'mark': 'CTX'},
    }


def fiberrcode(message):
    """Derive fib's error code from its message."""
    if 'negative index' in message:
        return 'fib_negative'
    if 'non-integer' in message:
        return 'fib_noninteger'
    if 'not a number' in message:
        return 'fib_notanumber'
    return 'fib_unknown'


def fibcodedprovider():
    """The same provider, plus the `errify` hook: fib's errors gain a CODE.

    A SECOND runner rather than a hook on `fibprovider`, so that the
    `error` group keeps exercising the DEFAULT errify.
    """
    return {
        **fibprovider(0),
        'errify': lambda err: {
            'name': 'Error', 'message': str(err), 'code': fiberrcode(str(err)),
        },
    }


def fibctx(ctx):
    """The context-group subject: reports what the runner delivered - the
    contextify mark and the attached client - as plain data, so the spec
    can pin both with an ordinary `out` comparison in every port.
    """
    return {
        'n': ctx['n'],
        'val': fib(ctx['n']),
        'mark': ctx.get('mark'),
        'hasclient': ctx.get('client') is not None,
    }


def fibundefliteral(_n):
    """A subject that returns the sentinel's own literal as ordinary data.

    `__UNDEF__` here is a plain string result, not a missing key, so a
    `match` of `__UNDEF__` (which asserts absence) must fail against it.
    """
    return {'a': '__UNDEF__'}


runner = makeRunner(specfile('fib.json'), fibprovider(0))
R = runner('fib')

codedrunner = makeRunner(specfile('fib.json'), fibcodedprovider())
RC = codedrunner('fib')

spec = R['spec']
runset = R['runset']
runsetflags = R['runsetflags']


class TestFib(unittest.TestCase):

    def test_basic(self):
        runset(spec['basic'], fib)

    def test_seq(self):
        runset(spec['seq'], fibseq)

    def test_range(self):
        runset(spec['range'], fibrange)

    def test_info(self):
        runset(spec['info'], fibinfo)

    def test_nulls(self):
        runsetflags(spec['nulls'], {'null': False}, fibinfo)

    def test_error(self):
        runset(spec['error'], fib)

    def test_errcode(self):
        RC['runset'](RC['spec']['errcode'], fib)

    def test_match(self):
        runset(spec['match'], fib)

    def test_matchinfo(self):
        runset(spec['matchinfo'], fibinfo)

    def test_client(self):
        runset(spec['client'], fib)

    def test_context(self):
        runset(spec['context'], fibctx)


BADSPEC = {
    'fib': {
        'wrongout': {'set': [{'in': 5, 'out': 5}, {'in': 6, 'out': 999}]},
        'wrongerr': {'set': [{'in': 1, 'err': 'never happens'}]},
        'wrongmatch': {'set': [{'in': 6, 'match': {'out': 999}}]},
        'missing': {'set': [{'in': 6, 'match': {'out': {'nope': '__EXISTS__'}}}]},
        # A concrete match leaf against a missing key must fail, not
        # substring-match the stringified absent value.
        'matchabsent': {'set': [{'in': 6, 'match': {'out': {'nope': 'fine'}}}]},
        # __UNDEF__ (absent) must not be satisfied by a present null.
        'undefonnull': {'set': [{'in': 0, 'match': {'out': {'prev': '__UNDEF__'}}}]},
        # __NULL__ (present null) must not be satisfied by an absent key.
        'nullonabsent': {'set': [{'in': 6, 'match': {'out': {'nope': '__NULL__'}}}]},
        # An empty-string match leaf is not a wildcard.
        'emptystr': {'set': [{'in': 6, 'match': {'out': {'label': ''}}}]},
        # __UNDEF__ (absent) must not be satisfied by a subject returning
        # the literal string "__UNDEF__" as ordinary data.
        'wrongundef': {'set': [{'in': 6, 'match': {'out': {'a': '__UNDEF__'}}}]},
    }
}


class TestRunner(unittest.TestCase):
    """The runner must fail when the subject is wrong."""

    def expectfail(self, setname, subject, flags=None):
        bad = makeRunner(BADSPEC)('fib')
        with self.assertRaises(OmniError):
            bad['runsetflags'](bad['spec'][setname], flags or {}, subject)

    def test_detects_wrong_result(self):
        self.expectfail('wrongout', fib)

    def test_detects_missing_error(self):
        self.expectfail('wrongerr', fib)

    def test_detects_failed_match(self):
        self.expectfail('wrongmatch', fib)

    def test_detects_absent_key(self):
        self.expectfail('missing', fibinfo)

    def test_concrete_match_leaf_does_not_match_missing_key(self):
        self.expectfail('matchabsent', fibinfo)

    def test_undef_does_not_match_present_null(self):
        self.expectfail('undefonnull', fibinfo)

    def test_undef_does_not_match_the_literal_undef_string(self):
        self.expectfail('wrongundef', fibundefliteral)

    def test_null_does_not_match_absent_key(self):
        self.expectfail('nullonabsent', fibinfo)

    def test_empty_string_match_leaf_is_not_a_wildcard(self):
        self.expectfail('emptystr', fibinfo)

    def test_rejects_an_unsupported_spec_version(self):
        with self.assertRaises(OmniError) as caught:
            makeRunner({'OMNI': {'version': 99}, 'fib': {'g': {'set': []}}})
        self.assertIn('unsupported spec version', str(caught.exception))

    def test_rejects_an_unknown_required_capability(self):
        with self.assertRaises(OmniError) as caught:
            makeRunner(
                {'OMNI': {'version': 1, 'requires': ['nosuchfeature']}, 'fib': {'g': {'set': []}}}
            )
        self.assertIn('unsupported capability', str(caught.exception))

    def test_rejects_a_malformed_version_block(self):
        with self.assertRaises(OmniError) as caught:
            makeRunner({'OMNI': {'version': 'one'}, 'fib': {'g': {'set': []}}})
        self.assertIn('malformed OMNI', str(caught.exception))

    def test_strict_an_unknown_entry_field_fails_instead_of_passing_vacuously(self):
        bad = makeRunner(
            {'OMNI': {'version': 1}, 'fib': {'g': {'set': [{'in': 6, 'matches': {'out': 999}}]}}}
        )('fib')
        with self.assertRaises(OmniError) as caught:
            bad['runset'](bad['spec']['g'], fibinfo)
        self.assertIn('unknown entry field: matches', str(caught.exception))

    def test_strict_more_than_one_of_in_args_ctx_fails(self):
        bad = makeRunner(
            {'OMNI': {'version': 1}, 'fib': {'g': {'set': [{'in': 5, 'args': [5], 'out': 5}]}}}
        )('fib')
        with self.assertRaises(OmniError) as caught:
            bad['runset'](bad['spec']['g'], fib)
        self.assertIn('more than one of in, args, ctx', str(caught.exception))

    def test_strict_err_together_with_out_fails(self):
        bad = makeRunner(
            {'OMNI': {'version': 1}, 'fib': {'g': {'set': [{'in': -1, 'err': True, 'out': 5}]}}}
        )('fib')
        with self.assertRaises(OmniError) as caught:
            bad['runset'](bad['spec']['g'], fib)
        self.assertIn('both err and out', str(caught.exception))

    def test_strict_a_null_id_fails_even_under_null_normalisation(self):
        runner = makeRunner({
            'OMNI': {'version': 1},
            'fib': {'g': {'set': [{'in': 1, 'out': 1, 'id': None}]}},
        })
        R = runner('fib')
        with self.assertRaises(OmniError) as ctx:
            R['runset'](R['spec']['g'], fib)
        self.assertIn('entry id is not a string', str(ctx.exception))

    def test_strict_an_empty_set_fails_unless_marked_empty(self):
        bad = makeRunner(
            {'OMNI': {'version': 1}, 'fib': {'g': {'set': []}, 'h': {'set': [], 'empty': True}}}
        )('fib')
        with self.assertRaises(OmniError) as caught:
            bad['runset'](bad['spec']['g'], fib)
        self.assertIn('empty test set', str(caught.exception))
        bad['runset'](bad['spec']['h'], fib)

    def test_a_legacy_spec_no_omni_block_stays_lenient(self):
        bad = makeRunner({'fib': {'g': {'set': [{'in': 6, 'matches': {'out': 999}, 'out': 8}]}}})(
            'fib'
        )
        bad['runset'](bad['spec']['g'], fib)

    def test_reports_entry_index_and_id(self):
        bad = makeRunner(
            {'fib': {'g': {'set': [{'in': 1, 'out': 1}, {'id': 'x#2', 'in': 2, 'out': 42}]}}}
        )('fib')

        with self.assertRaises(OmniError) as caught:
            bad['runset'](bad['spec']['g'], fib)

        msg = str(caught.exception)
        self.assertIn('fib[1] (x#2)', msg)
        self.assertIn('expected: 42', msg)
        self.assertIn('actual:   1', msg)


# Two distinct NaNs, from two DIFFERENT expressions. Reusing a single NaN
# object twice can be caught by the `a is b` fast path at the top of
# deepequal, so such a test would pass while proving nothing about the NaN
# branch. (0.0 / 0.0 is not usable here: Python raises ZeroDivisionError.)
NAN1 = float('nan')
NAN2 = float('inf') - float('inf')


class TestDeepEqual(unittest.TestCase):
    """deepequal is structural, not IEEE: NaN equals NaN, everywhere.

    The conformance suite cannot reach this - spec/fib.json is JSON, and
    JSON has no NaN literal - so it is pinned here directly.
    """

    def test_the_two_nans_are_distinct_objects(self):
        self.assertNotEqual(NAN1, NAN1)
        self.assertNotEqual(NAN2, NAN2)
        # If someone later "simplifies" these to one shared constant, the
        # identity fast path would answer for deepequal and the tests below
        # would stop testing anything. Fail loudly instead.
        self.assertIsNot(NAN1, NAN2)

    def test_nan_equals_nan(self):
        self.assertTrue(deepequal(NAN1, NAN2))

    def test_nan_equals_nan_in_a_list(self):
        self.assertTrue(deepequal([NAN1], [NAN2]))

    def test_nan_equals_nan_in_a_map(self):
        self.assertTrue(deepequal({'x': NAN1}, {'x': NAN2}))

    def test_nan_equality_does_not_loosen_the_ordinary_comparisons(self):
        self.assertTrue(deepequal(1, 1.0))
        self.assertFalse(deepequal(NAN1, 1.0))
        self.assertFalse(deepequal(True, 1))
        self.assertFalse(deepequal(1, 2))


class TestPastTheRange(unittest.TestCase):
    """A whole number past the double range is infinite, as JSON.parse reads it."""

    def test_a_number_past_the_range_is_infinite(self):
        edge = 2**1024 - 2**970
        texts = ['1e999', '-1e999', '1e-999', '1' + '0' * 399, '-1' + '0' * 399,
                 '9' * 5000, str(edge), str(-edge), str(edge - 1), '9007199254740993']
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, 'range.json')
            with open(path, 'w', encoding='utf-8') as handle:
                handle.write('{"list":[' + ','.join(texts) + ']}')
            spec = loadspec(path)

        want = ['null', 'null', '0', 'null', 'null', 'null', 'null', 'null',
                str(edge - 1), '9007199254740993']
        self.assertEqual('{"list":[' + ','.join(want) + ']}', jsonstr(spec))
        self.assertEqual(float('inf'), spec['list'][3])
        self.assertEqual(float('-inf'), spec['list'][4])


LONG = 10**5000


class Counted(Exception):
    """An error that carries a number."""

    def __init__(self, count):
        super().__init__('too many')
        self.count = count


class TestLongWhole(unittest.TestCase):
    """Python refuses to write a whole number of more digits than a limit of the
    process. The runner writes one past the double range as null, and leaves
    the limit as it finds it."""

    def test_a_whole_number_past_the_range_is_null(self):
        edge = 2**1024 - 2**970
        for val, want in [
            (2**63, '9223372036854775808'),
            (-(2**63) - 1, '-9223372036854775809'),
            (edge - 1, str(edge - 1)),
            (1 - edge, str(1 - edge)),
            (edge, 'null'),
            (-edge, 'null'),
            (10**4299, 'null'),
            (10**4300, 'null'),
            (-LONG, 'null'),
        ]:
            self.assertEqual(want, numstr(val))
            self.assertEqual('{"a":[' + want + ']}', jsonstr({'a': [val]}))

    def test_such_a_number_fails_its_own_entry_and_no_other(self):
        def gives(val):
            return lambda *_args: val

        def raises(err):
            def subject(*_args):
                raise err
            return subject

        def counts(arg):
            arg['n'] = LONG

        # An error's text is Python's to write, and a Python with no limit does.
        try:
            own = str(KeyError(LONG))
        except ValueError:
            own = 'null'

        hook = {'errify': lambda err: {'name': 'Error', 'message': 'no', 'count': -LONG}}
        errcount = {'in': 1, 'err': True, 'match': {'err': {'count': 7}}}
        before = getattr(sys, 'get_int_max_str_digits', int)()

        for subject, entry, provider, reason in [
            (gives(LONG), {'in': 1, 'out': 1}, {},
             'result mismatch\n  expected: 1\n  actual:   null\n'),
            (gives({'a': -LONG}), {'in': 1, 'match': {'out': {'a': 'x'}}}, {},
             'match failed at out.a\n  expected: x\n  actual:   null\n'),
            (gives({LONG: 1}), {'in': 1, 'out': 1}, {},
             'result mismatch\n  expected: 1\n  actual:   {"null":1}\n'),
            (gives(Fraction(LONG, 7)), {'in': 1, 'out': 1}, {},
             'result mismatch\n  expected: 1\n  actual:   ' +
             ('"null"' if 'null' == own else jsonstr(str(Fraction(LONG, 7)))) + '\n'),
            # Python's own refusal speaks of a limit, and is no error of the subject's.
            (gives(LONG), {'in': 1, 'err': 'limit'}, {},
             'expected error did not occur\n  expected: limit\n  actual:   null\n'),
            (counts, {'args': [{'n': 1}], 'match': {'args': [{'n': 7}]}}, {},
             'match failed at args.0.n\n  expected: 7\n  actual:   null\n'),
            (raises(Counted(LONG)), errcount, {},
             'match failed at err.count\n  expected: 7\n  actual:   null\n'),
            (raises(Counted(1)), errcount, hook,
             'match failed at err.count\n  expected: 7\n  actual:   null\n'),
            (raises(KeyError(LONG)), {'in': 1, 'out': 1}, {},
             'unexpected error\n  actual:   ' + own + '\n'),
            (raises(KeyError(LONG)), {'in': 1, 'err': True, 'match': {'err': {'message': 'x'}}}, {},
             'match failed at err.message\n  expected: x\n  actual:   ' + own + '\n'),
        ]:
            later = []

            def both(*args, subject=subject, later=later):
                if args == ('later',):
                    later.append(1)
                    return 2
                return subject(*args)

            spec = {'t': {'g': {'set': [entry, {'in': 'later', 'out': 2}]}}}
            R = makeRunner(spec, provider)('t')
            with self.assertRaises(OmniError) as caught:
                R['runsetflags'](R['spec']['g'], {'all': True}, both)
            self.assertIn('omni: t: 1 of 2 entries failed\nomni: t[0]: ' + reason, str(caught.exception))
            self.assertEqual([1], later)

        self.assertEqual(before, getattr(sys, 'get_int_max_str_digits', int)())


class TestNotJson(unittest.TestCase):
    """NaN, Infinity and -Infinity are not JSON: JSON.parse refuses them."""

    def test_a_constant_json_does_not_spell_is_refused(self):
        texts = ['NaN', 'Infinity', '-Infinity', '[NaN]', '{"a": Infinity}',
                 '{"a": [1, -Infinity]}']
        with tempfile.TemporaryDirectory() as folder:
            path = os.path.join(folder, 'constant.json')
            for text in texts:
                with open(path, 'w', encoding='utf-8') as handle:
                    handle.write(text)
                with self.assertRaises(ValueError, msg=text):
                    loadspec(path)

            with open(path, 'w', encoding='utf-8') as handle:
                handle.write('{"a": ["NaN", "Infinity", null, true]}')
            self.assertEqual({'a': ['NaN', 'Infinity', None, True]}, loadspec(path))


class TestNumStr(unittest.TestCase):
    """A number's text is JavaScript's String(val), which the canonical writes."""

    def test_a_numbers_text_is_javascripts(self):
        for val, want in [
            (0.1, '0.1'),
            (1.5, '1.5'),
            (-2.25, '-2.25'),
            (0.1 + 0.2, '0.30000000000000004'),
            (123456.789, '123456.789'),
            (12345678.9, '12345678.9'),
            (0.05, '0.05'),
            (0.000001, '0.000001'),
            (1e-7, '1e-7'),
            (-1.5e-10, '-1.5e-10'),
            (1e21, '1e+21'),
            (1e23, '1e+23'),
            (-1e30, '-1e+30'),
            (123456789012345680000.0, '123456789012345680000'),
            (999999999999999900000.0, '999999999999999900000'),
            (9007199254740992.0, '9007199254740992'),
            (9007199254740994.0, '9007199254740994'),
            (5e-324, '5e-324'),
            (1e-323, '1e-323'),
            (1.7976931348623157e308, '1.7976931348623157e+308'),
            (7.120236347223045e-307, '7.120236347223045e-307'),
            # A tie between the nearest texts: the even one.
            (2.9802322387695312e-8, '2.9802322387695312e-8'),
            (1000000000000000.25, '1000000000000000.2'),
            (5.0, '5'),
            (-0.0, '0'),
            (float('inf'), 'null'),
            (float('-inf'), 'null'),
            (NAN1, 'null'),
        ]:
            self.assertEqual(numstr(val), want)

        self.assertEqual(jsonstr([0.1, 1e-7, 1e21, -1.5e300]), '[0.1,1e-7,1e+21,-1.5e+300]')


class TestPatternClasses(unittest.TestCase):
    """A pattern's digit, word and boundary escapes are ASCII's, as a RegExp's are."""

    def test_digit_word_and_boundary_are_asciis(self):
        # A pattern, a text it matches and a text it does not. The texts are
        # str, spelled with Python's escapes: a character past ASCII is one
        # character here, as it is however a spec file spells it.
        for pattern, matched, unmatched in [
            (r'\w', 'e', '\u00e9'),
            (r'^\W$', '\u00e9', 'e'),
            (r'\d', '3', '\u0663'),
            (r'^\D$', '\u0663', '3'),
            (r'[\w]', 'e', '\u00e9'),
            (r'^[^\w]$', '\u00e9', 'e'),
            (r'^[\W]$', '\u00e9', 'e'),
            (r'[^\W]', 'e', '\u00e9'),
            (r'[\d]', '3', '\u0663'),
            (r'^[^\d]$', '\u0663', '3'),
            (r'^[\D]$', '\u0663', '3'),
            (r'[^\D]', '3', '\u0663'),
            (r'^[\w.-]+$', 'a.b-c', '\u00e9'),
            (r'e\w', 'ee', 'e\u0301'),
            (r't\b', '\u00e9t\u00e9', 'ta'),
            (r'\bt', '\u00e9t\u00e9', 'at'),
            (r'\Bt', 'at', '\u00e9t\u00e9'),
            (r't\B', 'ta', '\u00e9t\u00e9'),
            # In a class \b is a backspace, and \s is left as it was.
            (r'^[\b]$', '\b', 'b'),
            (r'^\w\s\w$', 'a\u00a0b', 'a-b'),
        ]:
            self.assertTrue(matchval('/' + pattern + '/', matched), pattern)
            self.assertFalse(matchval('/' + pattern + '/', unmatched), pattern)


if __name__ == '__main__':
    unittest.main()
