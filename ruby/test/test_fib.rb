# RUN: ruby test/test_fib.rb
# RUN-SOME: ruby test/test_fib.rb -n test_basic
#
# The Fibonacci conformance suite: every omni port runs this same set of
# groups, from the same spec/fib.json, against the same fib library.

require 'minitest/autorun'
require 'tmpdir'

require_relative '../lib/voxgig_omni'
require_relative 'fib'

# Find the shared spec directory by walking up from this file.
def specfile(name)
  dir = File.dirname(File.expand_path(__FILE__))
  8.times do
    cand = File.join(dir, 'spec', name)
    return cand if File.exist?(cand)

    dir = File.dirname(dir)
  end
  raise 'omni: spec not found: ' + name
end

# The provider hosts the system under test. `shift` offsets the Fibonacci
# index, so that a client-specific subject is observably different.
# `contextify` marks the map, so the context group can prove the hook ran.
def fibprovider(shift)
  subjects = {
    'fib' => ->(n) { Fib.fib(n.is_a?(Numeric) ? n + shift : n) },
    'fibseq' => ->(n) { Fib.fibseq(n) },
    'fibrange' => ->(s, e) { Fib.fibrange(s, e) },
    'fibinfo' => ->(n) { Fib.fibinfo(n) }
  }

  {
    subject: ->(name) { subjects[name] },
    client: ->(options) { fibprovider(options['shift'] || 0) },
    contextify: ->(val) { val.merge('mark' => 'CTX') }
  }
end

# Derive fib's error code from its message.
def fiberrcode(message)
  return 'fib_negative' if message.include?('negative index')
  return 'fib_noninteger' if message.include?('non-integer')
  return 'fib_notanumber' if message.include?('not a number')

  'fib_unknown'
end

# The same provider, plus the `errify` hook: fib's errors gain a CODE.
#
# A SECOND runner rather than a hook on `fibprovider`, so that the `error`
# group keeps exercising the DEFAULT errify.
def fibcodedprovider
  fibprovider(0).merge(
    errify: lambda { |err|
      message = err.is_a?(Exception) ? err.message : err.to_s
      { 'name' => 'Error', 'message' => message, 'code' => fiberrcode(message) }
    }
  )
end

R = VoxgigOmni.make_runner(specfile('fib.json'), fibprovider(0)).call('fib')
RC = VoxgigOmni.make_runner(specfile('fib.json'), fibcodedprovider).call('fib')
SPEC = R[:spec]
RUNSET = R[:runset]
RUNSETFLAGS = R[:runsetflags]

FIB = ->(n) { Fib.fib(n) }
FIBSEQ = ->(n) { Fib.fibseq(n) }
FIBRANGE = ->(s, e) { Fib.fibrange(s, e) }
FIBINFO = ->(n) { Fib.fibinfo(n) }

# The context-group subject: reports what the runner delivered - the
# contextify mark and the attached client - as plain data, so the spec can
# pin both with an ordinary `out` comparison in every port.
FIBCTX = lambda do |ctx|
  {
    'n' => ctx['n'],
    'val' => Fib.fib(ctx['n']),
    'mark' => ctx['mark'],
    'hasclient' => !ctx['client'].nil?
  }
end

class TestFib < Minitest::Test
  def test_basic
    RUNSET.call(SPEC['basic'], FIB)
  end

  def test_seq
    RUNSET.call(SPEC['seq'], FIBSEQ)
  end

  def test_range
    RUNSET.call(SPEC['range'], FIBRANGE)
  end

  def test_info
    RUNSET.call(SPEC['info'], FIBINFO)
  end

  def test_nulls
    RUNSETFLAGS.call(SPEC['nulls'], { null: false }, FIBINFO)
  end

  def test_error
    RUNSET.call(SPEC['error'], FIB)
  end

  def test_errcode
    RC[:runset].call(RC[:spec]['errcode'], FIB)
  end

  def test_match
    RUNSET.call(SPEC['match'], FIB)
  end

  def test_matchinfo
    RUNSET.call(SPEC['matchinfo'], FIBINFO)
  end

  def test_client
    RUNSET.call(SPEC['client'], FIB)
  end

  def test_context
    RUNSET.call(SPEC['context'], FIBCTX)
  end
end

# A subject that returns the UNDEFMARK sentinel string as ordinary data,
# to prove __UNDEF__ is only satisfied by a genuinely absent key.
FIBUNDEF = ->(_n) { { 'a' => '__UNDEF__' } }

BADSPEC = {
  'fib' => {
    'wrongout' => { 'set' => [{ 'in' => 5, 'out' => 5 }, { 'in' => 6, 'out' => 999 }] },
    'wrongerr' => { 'set' => [{ 'in' => 1, 'err' => 'never happens' }] },
    'wrongmatch' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => 999 } }] },
    'missing' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => { 'nope' => '__EXISTS__' } } }] },
    # A concrete match leaf against a missing key must fail, not
    # substring-match the stringified absent value.
    'matchabsent' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => { 'nope' => 'fine' } } }] },
    # __UNDEF__ (absent) must not be satisfied by a present null.
    'undefonnull' => { 'set' => [{ 'in' => 0, 'match' => { 'out' => { 'prev' => '__UNDEF__' } } }] },
    # __NULL__ (present null) must not be satisfied by an absent key.
    'nullonabsent' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => { 'nope' => '__NULL__' } } }] },
    # An empty-string match leaf is not a wildcard.
    'emptystr' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => { 'label' => '' } } }] },
    # __UNDEF__ (absent) must not be satisfied by the literal string
    # "__UNDEF__" arriving as ordinary data: a sentinel that accepts its
    # own literal is not a sentinel.
    'wrongundef' => { 'set' => [{ 'in' => 6, 'match' => { 'out' => { 'a' => '__UNDEF__' } } }] }
  }
}.freeze

# The runner must fail when the subject is wrong.
class TestRunner < Minitest::Test
  def expectfail(setname, subject, flags = {})
    bad = VoxgigOmni.make_runner(BADSPEC).call('fib')
    assert_raises(VoxgigOmni::OmniError) do
      bad[:runsetflags].call(bad[:spec][setname], flags, subject)
    end
  end

  def test_detects_wrong_result
    expectfail('wrongout', FIB)
  end

  def test_detects_missing_error
    expectfail('wrongerr', FIB)
  end

  def test_detects_failed_match
    expectfail('wrongmatch', FIB)
  end

  def test_detects_absent_key
    expectfail('missing', FIBINFO)
  end

  def test_concrete_match_leaf_does_not_match_missing_key
    expectfail('matchabsent', FIBINFO)
  end

  def test_undef_does_not_match_present_null
    expectfail('undefonnull', FIBINFO)
  end

  def test_undef_does_not_match_its_own_literal_as_data
    expectfail('wrongundef', FIBUNDEF)
  end

  def test_null_does_not_match_absent_key
    expectfail('nullonabsent', FIBINFO)
  end

  def test_empty_string_match_leaf_is_not_a_wildcard
    expectfail('emptystr', FIBINFO)
  end

  # A C locale makes the default external encoding US-ASCII; the spec is UTF-8 regardless.
  def test_loadspec_reads_utf8_whatever_the_locale
    saved = Encoding.default_external
    Encoding.default_external = Encoding::US_ASCII
    spec = VoxgigOmni::Runner.loadspec(File.join(__dir__, 'utf8.json'))
    assert_equal "caf\u00e9", spec['name']
  ensure
    Encoding.default_external = saved
  end

  def test_rejects_an_unsupported_spec_version
    err = assert_raises(VoxgigOmni::OmniError) do
      VoxgigOmni.make_runner(
        { 'OMNI' => { 'version' => 99 }, 'fib' => { 'g' => { 'set' => [] } } }
      )
    end
    assert_includes err.message, 'unsupported spec version'
  end

  def test_rejects_an_unknown_required_capability
    err = assert_raises(VoxgigOmni::OmniError) do
      VoxgigOmni.make_runner(
        { 'OMNI' => { 'version' => 1, 'requires' => ['nosuchfeature'] },
          'fib' => { 'g' => { 'set' => [] } } }
      )
    end
    assert_includes err.message, 'unsupported capability'
  end

  def test_rejects_a_malformed_version_block
    err = assert_raises(VoxgigOmni::OmniError) do
      VoxgigOmni.make_runner(
        { 'OMNI' => { 'version' => 'one' }, 'fib' => { 'g' => { 'set' => [] } } }
      )
    end
    assert_includes err.message, 'malformed OMNI'
  end

  def test_strict_an_unknown_entry_field_fails_instead_of_passing_vacuously
    strict = VoxgigOmni.make_runner(
      { 'OMNI' => { 'version' => 1 },
        'fib' => { 'g' => { 'set' => [{ 'in' => 6, 'matches' => { 'out' => 999 } }] } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      strict[:runset].call(strict[:spec]['g'], FIBINFO)
    end
    assert_includes err.message, 'unknown entry field: matches'
  end

  def test_strict_more_than_one_of_in_args_ctx_fails
    strict = VoxgigOmni.make_runner(
      { 'OMNI' => { 'version' => 1 },
        'fib' => { 'g' => { 'set' => [{ 'in' => 5, 'args' => [5], 'out' => 5 }] } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      strict[:runset].call(strict[:spec]['g'], FIB)
    end
    assert_includes err.message, 'more than one of in, args, ctx'
  end

  def test_strict_err_together_with_out_fails
    strict = VoxgigOmni.make_runner(
      { 'OMNI' => { 'version' => 1 },
        'fib' => { 'g' => { 'set' => [{ 'in' => -1, 'err' => true, 'out' => 5 }] } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      strict[:runset].call(strict[:spec]['g'], FIB)
    end
    assert_includes err.message, 'both err and out'
  end

  def test_strict_a_null_id_fails_even_under_null_normalisation
    strict = VoxgigOmni.make_runner(
      { 'OMNI' => { 'version' => 1 },
        'fib' => { 'g' => { 'set' => [{ 'in' => 1, 'out' => 1, 'id' => nil }] } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      strict[:runset].call(strict[:spec]['g'], FIB)
    end
    assert_includes err.message, 'entry id is not a string'
  end

  def test_strict_an_empty_set_fails_unless_marked_empty
    strict = VoxgigOmni.make_runner(
      { 'OMNI' => { 'version' => 1 },
        'fib' => { 'g' => { 'set' => [] }, 'h' => { 'set' => [], 'empty' => true } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      strict[:runset].call(strict[:spec]['g'], FIB)
    end
    assert_includes err.message, 'empty test set'

    strict[:runset].call(strict[:spec]['h'], FIB)
  end

  def test_a_legacy_spec_no_omni_block_stays_lenient
    legacy = VoxgigOmni.make_runner(
      { 'fib' => { 'g' => { 'set' => [{ 'in' => 6, 'matches' => { 'out' => 999 }, 'out' => 8 }] } } }
    ).call('fib')

    legacy[:runset].call(legacy[:spec]['g'], FIB)
  end

  def test_reports_entry_index_and_id
    bad = VoxgigOmni.make_runner(
      { 'fib' => { 'g' => { 'set' => [{ 'in' => 1, 'out' => 1 },
                                      { 'id' => 'x#2', 'in' => 2, 'out' => 42 }] } } }
    ).call('fib')

    err = assert_raises(VoxgigOmni::OmniError) do
      bad[:runset].call(bad[:spec]['g'], FIB)
    end

    assert_includes err.message, 'fib[1] (x#2)'
    assert_includes err.message, 'expected: 42'
    assert_includes err.message, 'actual:   1'
  end
end

# deepequal is structural, not IEEE: NaN equals NaN. Nothing in spec/fib.json
# can pin that - the spec is JSON, and JSON has no NaN literal - so it is
# pinned here instead.
#
# The two NaNs MUST come from two different expressions. Float::NAN is a
# single frozen object, so writing the test with that constant on both sides
# is answered by the `a.equal?(b)` fast-path at the top of deepequal and
# proves nothing about the number branch below it. The identity assertion
# below fails loudly if anyone ever "simplifies" that away.
class TestDeepEqual < Minitest::Test
  U = VoxgigOmni::Util

  NAN1 = 0.0 / 0.0
  NAN2 = Float::INFINITY - Float::INFINITY

  def test_the_two_nans_are_distinct_objects
    assert NAN1.nan?, 'NAN1 must be NaN'
    assert NAN2.nan?, 'NAN2 must be NaN'
    refute NAN1.equal?(NAN2), 'the two NaNs must not be the same object'
  end

  def test_nan_equals_nan
    assert U.deepequal(NAN1, NAN2)
  end

  def test_nan_equals_nan_inside_a_list
    assert U.deepequal([NAN1], [NAN2])
  end

  def test_nan_equals_nan_inside_a_map
    assert U.deepequal({ 'x' => NAN1 }, { 'x' => NAN2 })
  end

  def test_an_integer_equals_the_same_float
    assert U.deepequal(1, 1.0)
  end

  def test_nan_does_not_equal_a_real_number
    refute U.deepequal(NAN1, 1.0)
  end

  def test_a_bool_is_never_a_number
    refute U.deepequal(true, 1)
  end

  def test_different_numbers_are_not_equal
    refute U.deepequal(1, 2)
  end
end

# A whole number past the double range is infinite, as JSON.parse reads it.
class TestPastTheRange < Minitest::Test
  def test_a_number_past_the_range_is_infinite
    edge = 2**1024 - 2**970
    texts = ['1e999', '-1e999', '1e-999', "1#{'0' * 399}", "-1#{'0' * 399}", '9' * 5000,
             edge.to_s, (-edge).to_s, (edge - 1).to_s, '9007199254740993']
    spec = Dir.mktmpdir do |folder|
      path = File.join(folder, 'range.json')
      File.write(path, "{\"list\":[#{texts.join(',')}]}")
      VoxgigOmni::Runner.loadspec(path)
    end

    want = ['null', 'null', '0', 'null', 'null', 'null', 'null', 'null', (edge - 1).to_s,
            '9007199254740993']
    assert_equal "{\"list\":[#{want.join(',')}]}", VoxgigOmni::Util.jsonstr(spec)
    assert_equal Float::INFINITY, spec['list'][3]
    assert_equal(-Float::INFINITY, spec['list'][4])
  end
end

# A long decimal is the double nearest to it, as JSON.parse reads it.
class TestNearestDouble < Minitest::Test
  def test_a_long_decimal_is_the_nearest_double
    half = "0.#{(5**1075).to_s.rjust(1075, '0')}"
    texts = ['1625719133000773718877082502552499710560631098184449929510912.1',
             '-1.2585362545511117038842244539346532568808928352333564936716288e61',
             '8.33471106067187206280162946253665912312409921526614107473559752480396399354327' \
             '1145114648135177048970945179462432861328126e-30',
             '4.98409123334238402518710449031331835632802452182482888718653102271367147411902' \
             '95745176808139831337030045688152313232421875E-30',
             half, "#{half}1", "-#{half}1", "0.#{'0' * 70}1e71", "1#{'0' * 70}.5e-70", '0.1', '-1.5e300',
             "1#{'0' * 70}.5e999", "-1#{'0' * 70}.5e999"]
    spec = Dir.mktmpdir do |folder|
      path = File.join(folder, 'nearest.json')
      File.write(path, "{\"list\":[#{texts.join(',')}],\"text\":\"#{texts[0]}\"}")
      VoxgigOmni::Runner.loadspec(path)
    end

    want = %w[1.625719133000774e+60 -1.2585362545511118e+61 8.334711060671873e-30
              4.9840912333423844e-30 0 5e-324 -5e-324 1 1 0.1 -1.5e+300 null null]
    assert_equal "{\"list\":[#{want.join(',')}],\"text\":\"#{texts[0]}\"}", VoxgigOmni::Util.jsonstr(spec)
    assert(spec['list'].all?(Float))
    # Written, a number past the range is null whatever its sign, so the
    # two are checked as Ruby holds them.
    assert_equal Float::INFINITY, spec['list'][11]
    assert_equal(-Float::INFINITY, spec['list'][12])
  end
end

# A number's text is JavaScript's String(val), which the canonical writes.
class TestNumStr < Minitest::Test
  U = VoxgigOmni::Util

  def test_a_numbers_text_is_javascripts
    [
      [0.1, '0.1'],
      [1.5, '1.5'],
      [-2.25, '-2.25'],
      [0.1 + 0.2, '0.30000000000000004'],
      [123_456.789, '123456.789'],
      [12_345_678.9, '12345678.9'],
      [0.05, '0.05'],
      [0.000001, '0.000001'],
      [1e-7, '1e-7'],
      [-1.5e-10, '-1.5e-10'],
      [1e21, '1e+21'],
      [1e23, '1e+23'],
      [-1e30, '-1e+30'],
      [123_456_789_012_345_680_000.0, '123456789012345680000'],
      [999_999_999_999_999_900_000.0, '999999999999999900000'],
      [9_007_199_254_740_992.0, '9007199254740992'],
      [9_007_199_254_740_994.0, '9007199254740994'],
      [5e-324, '5e-324'],
      [1e-323, '1e-323'],
      [1.7976931348623157e308, '1.7976931348623157e+308'],
      [7.120236347223045e-307, '7.120236347223045e-307'],
      # A tie between the nearest texts: the even one.
      [2.9802322387695312e-8, '2.9802322387695312e-8'],
      [1_000_000_000_000_000.25, '1000000000000000.2'],
      [5.0, '5'],
      [-0.0, '0'],
      [Float::INFINITY, 'null'],
      [-Float::INFINITY, 'null'],
      [Float::NAN, 'null']
    ].each do |val, want|
      assert_equal want, U.numstr(val)
    end

    assert_equal '[0.1,1e-7,1e+21,-1.5e+300]', U.jsonstr([0.1, 1e-7, 1e21, -1.5e300])
  end
end
