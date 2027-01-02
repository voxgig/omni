# RUN: ruby test/test_ext.rb
#
# The capability suite: spec/ext.json requires ctxargs, fn and wait, and
# every port that carries them runs it, beside the runner flag `all`.

require 'minitest/autorun'

require_relative '../lib/voxgig_omni'
require_relative 'fib'

def extspecfile(name)
  dir = File.dirname(File.expand_path(__FILE__))
  8.times do
    cand = File.join(dir, 'spec', name)
    return cand if File.exist?(cand)

    dir = File.dirname(dir)
  end
  raise 'omni: spec not found: ' + name
end

# The pattern pins reach matchval and checkpattern through two subjects,
# which count their calls so that the suite can tell a skipped entry.
class PatternCalls
  @count = 0

  class << self
    attr_accessor :count
  end
end

def extprovider
  subjects = {
    'fib' => ->(n) { Fib.fib(n) },
    'fibseq' => ->(n) { Fib.fibseq(n) },
    'fibrange' => ->(s, e) { Fib.fibrange(s, e) },
    'fibinfo' => ->(n) { Fib.fibinfo(n) },
    'matchval' => lambda do |want, base|
      PatternCalls.count += 1
      VoxgigOmni::Runner.matchval(want, base)
    end,
    'checkpattern' => lambda do |source|
      PatternCalls.count += 1
      VoxgigOmni::Runner.checkpattern(source) || ''
    end
  }
  {
    subject: ->(name) { subjects[name] },
    contextify: ->(val) { val.merge('mark' => 'CTX') }
  }
end

# The ctxargs subject: the context comes first, and must arrive
# contextified with its client attached.
FIBSHIFTED = lambda do |ctx, start, finish|
  raise ArgumentError, 'fib: context not delivered' if ctx['mark'] != 'CTX' || ctx['client'].nil?

  Fib.fibrange(start + ctx['shift'], finish + ctx['shift'])
end

FIBSUBJECT = ->(n) { Fib.fib(n) }

def extrunner(spec, name = 'fib')
  VoxgigOmni.make_runner(spec, extprovider).call(name)
end

# The entries of a loaded spec that go to one of the two pattern subjects.
def patternentries(val)
  return val.sum { |item| patternentries(item) } if val.is_a?(Array)
  return 0 unless val.is_a?(Hash)

  own = %w[matchval checkpattern].include?(val['fn']) ? 1 : 0
  own + val.values.sum { |item| patternentries(item) }
end

OUTSIDE = 'pattern outside the subset: '.freeze
LAZY = 'a lazy quantifier (the greedy one matches the same texts)'.freeze

# A character past the BMP: two units.
PAIR = [0x1F600].pack('U').freeze

def v1(requires, entries)
  { 'OMNI' => { 'version' => 1, 'requires' => requires }, 'fib' => { 'g' => { 'set' => entries } } }
end

class TestExt < Minitest::Test
  def setup
    @r = extrunner(extspecfile('ext.json'))
  end

  def test_capabilities
    %w[ctxargs fn wait].each { |cap| assert_includes VoxgigOmni::CAPABILITIES, cap }
  end

  def test_ctxargs
    @r[:runset].call(@r[:spec]['ctxargs'], FIBSHIFTED)
  end

  def test_fn
    @r[:runset].call(@r[:spec]['fn'], FIBSUBJECT)
  end

  def test_wait
    @r[:runset].call(@r[:spec]['wait'], FIBSUBJECT)
  end

  def test_pattern
    r = extrunner(extspecfile('ext.json'), 'pattern')
    PatternCalls.count = 0
    r[:spec].each do |name, group|
      r[:runset].call(group)
    rescue VoxgigOmni::OmniError => e
      flunk("#{name}: #{e.message}")
    end
    entries = patternentries(VoxgigOmni::Runner.loadspec(extspecfile('ext.json')))
    assert_operator entries, :>, 0
    assert_equal entries, PatternCalls.count
  end
end

class TestExtRunner < Minitest::Test
  def refuses(pattern)
    err = assert_raises(VoxgigOmni::OmniError) { yield }
    assert_match Regexp.new(pattern, Regexp::MULTILINE), err.message
  end

  def test_waiting_entry_that_passes_fails
    r = extrunner(v1(['wait'], [{ 'in' => 5, 'out' => 5, 'wait' => { 'cause' => 'gone#1' } }]))
    refuses('\[0\]: stale wait: gone#1') { r[:runset].call(r[:spec]['g'], FIBSUBJECT) }
  end

  def test_wait_flag_holds_by_id
    r = extrunner(v1([], [{ 'id' => 'a', 'in' => 6, 'out' => 9 }, { 'in' => 7, 'out' => 13 }]))
    r[:runsetflags].call(r[:spec]['g'], { wait: { 'a' => { 'cause' => 'flag#1' } } }, FIBSUBJECT)
  end

  def test_wait_flag_fails_when_entry_passes
    r = extrunner(v1([], [{ 'id' => 'a', 'in' => 6, 'out' => 8 }]))
    refuses('stale wait: flag#1') do
      r[:runsetflags].call(r[:spec]['g'], { wait: { 'a' => { 'cause' => 'flag#1' } } }, FIBSUBJECT)
    end
  end

  def test_wait_flag_must_name_entry
    r = extrunner(v1([], [{ 'id' => 'a', 'in' => 6, 'out' => 8 }]))
    refuses('wait names no entry: zz') do
      r[:runsetflags].call(r[:spec]['g'], { wait: { 'zz' => { 'cause' => 'c' } } }, FIBSUBJECT)
    end
  end

  def test_wait_needs_cause
    r = extrunner(v1(['wait'], [{ 'in' => 6, 'out' => 9, 'wait' => {} }]))
    refuses('entry wait has no cause') { r[:runset].call(r[:spec]['g'], FIBSUBJECT) }
  end

  def test_wait_and_fn_unknown_unless_required
    w = extrunner(v1([], [{ 'in' => 6, 'out' => 9, 'wait' => { 'cause' => 'c' } }]))
    refuses('unknown entry field: wait') { w[:runset].call(w[:spec]['g'], FIBSUBJECT) }
    f = extrunner(v1([], [{ 'fn' => 'fib', 'in' => 6, 'out' => 8 }]))
    refuses('unknown entry field: fn') { f[:runset].call(f[:spec]['g'], FIBSUBJECT) }
  end

  def test_unknown_fn_is_spec_error
    r = extrunner(v1(['fn'], [{ 'fn' => 'nope', 'in' => 6, 'out' => 8 }]))
    refuses('unknown fn: nope') { r[:runset].call(r[:spec]['g'], FIBSUBJECT) }
  end

  def test_ctx_with_args_needs_ctxargs
    n = extrunner(v1([], [{ 'ctx' => { 'shift' => 0 }, 'args' => [0, 1], 'out' => [0, 1] }]))
    refuses('more than one of in, args, ctx') { n[:runset].call(n[:spec]['g'], FIBSHIFTED) }
    i = extrunner(v1(['ctxargs'], [{ 'in' => 1, 'ctx' => { 'shift' => 0 }, 'out' => [0] }]))
    refuses('entry has in beside args or ctx') { i[:runset].call(i[:spec]['g'], FIBSHIFTED) }
  end

  def test_legacy_spec_ignores_fn_and_wait
    r = extrunner({ 'fib' => { 'g' => { 'set' => [
      { 'in' => 6, 'out' => 8, 'fn' => 'nope', 'wait' => { 'cause' => 'c' } }
    ] } } })
    r[:runset].call(r[:spec]['g'], FIBSUBJECT)
  end

  def test_raising_hook_is_entry_error
    provider = { subject: ->(_name) { FIBSUBJECT }, contextify: ->(_val) { raise 'contextify boom' } }
    run = ->(spec) { VoxgigOmni.make_runner(spec, provider).call('fib') }
    e = run.call(v1([], [{ 'ctx' => { 'n' => 6 }, 'err' => 'contextify boom' }]))
    e[:runset].call(e[:spec]['g'], FIBSUBJECT)
    u = run.call(v1([], [{ 'ctx' => { 'n' => 6 }, 'out' => 8 }]))
    refuses('\[0\]: unexpected error\n\s+actual:\s+contextify boom') do
      u[:runset].call(u[:spec]['g'], FIBSUBJECT)
    end
    w = run.call(v1(['wait'], [{ 'ctx' => { 'n' => 6 }, 'out' => 8, 'wait' => { 'cause' => 'hook#1' } }]))
    w[:runset].call(w[:spec]['g'], FIBSUBJECT)
    subject = lambda do |name|
      raise 'subject boom' if name == 'boom'

      FIBSUBJECT
    end
    f = VoxgigOmni.make_runner(v1(['fn'], [{ 'fn' => 'boom', 'in' => 6, 'err' => 'subject boom' }]),
                               { subject: subject }).call('fib')
    f[:runset].call(f[:spec]['g'], FIBSUBJECT)
  end

  def test_waiting_entry_holds_prestart_hook_error
    subject = lambda do |name|
      raise 'subject boom' if name == 'boom'

      name == 'fib' ? FIBSUBJECT : nil
    end
    run = ->(spec) { VoxgigOmni.make_runner(spec, { subject: subject }).call('fib') }
    h = run.call(v1(%w[fn wait], [{ 'fn' => 'boom', 'in' => 6, 'out' => 8, 'wait' => { 'cause' => 'hook#2' } }]))
    h[:runset].call(h[:spec]['g'], FIBSUBJECT)
    s = run.call(v1(%w[fn wait], [{ 'fn' => 'boom', 'in' => 6, 'err' => 'subject boom',
                                     'wait' => { 'cause' => 'hook#3' } }]))
    refuses('\[0\]: stale wait: hook#3') { s[:runset].call(s[:spec]['g'], FIBSUBJECT) }
  end

  def test_fn_needs_no_default_subject
    provider = { subject: ->(name) { name == 'fibx' ? FIBSUBJECT : nil } }
    run = ->(spec) { VoxgigOmni.make_runner(spec, provider).call('fib') }
    r = run.call(v1(['fn'], [{ 'fn' => 'fibx', 'in' => 6, 'out' => 8 }]))
    r[:runset].call(r[:spec]['g'])
    n = run.call(v1(['fn'], [{ 'fn' => 'fibx', 'in' => 6, 'out' => 8 }, { 'in' => 6, 'out' => 8 }]))
    refuses('\Aomni: no test subject for: fib\z') { n[:runset].call(n[:spec]['g']) }
    l = run.call(v1([], [{ 'in' => 6, 'out' => 8 }]))
    refuses('\Aomni: no test subject for: fib\z') { l[:runset].call(l[:spec]['g']) }
  end

  def test_wait_found_by_own_id
    r = extrunner(v1([], [{ 'id' => 'constructor', 'in' => 6, 'out' => 8 },
                          { 'id' => 'toString', 'in' => 7, 'out' => 13 }]))
    r[:runset].call(r[:spec]['g'], FIBSUBJECT)
    r[:runsetflags].call(r[:spec]['g'], { wait: {} }, FIBSUBJECT)
    r[:runsetflags].call(r[:spec]['g'], { wait: Hash.new({ 'cause' => 'default#1' }) }, FIBSUBJECT)
  end

  def test_pattern_outside_the_subset_fails_the_entry
    r = extrunner(v1([], [{ 'in' => -3, 'err' => '/index+?/' },
                          { 'in' => 5, 'out' => 5, 'match' => { 'out' => '/5{,2}/' } },
                          { 'in' => 6, 'out' => 8 }]))
    lazy = 'omni: fib[0]: ' + OUTSIDE + LAZY + " at 6: /index+?/\n" \
           '  entry:    {"err":"/index+?/","in":-3,"out":"__NULL__"}'
    count = 'omni: fib[1]: ' + OUTSIDE + "a { that opens no count (write \\{) at 1: /5{,2}/\n" \
            '  entry:    {"in":5,"match":{"out":"/5{,2}/"},"out":5}'

    err = assert_raises(VoxgigOmni::OmniError) { r[:runsetflags].call(r[:spec]['g'], { all: true }, FIBSUBJECT) }
    assert_equal "omni: fib: 2 of 3 entries failed\n" + lazy + "\n" + count, err.message

    err = assert_raises(VoxgigOmni::OmniError) { r[:runset].call(r[:spec]['g'], FIBSUBJECT) }
    assert_equal lazy, err.message
  end

  # Ruby 3.2 and later can hold every match of a process to a time.
  if Regexp.respond_to?(:timeout=)
    def test_a_text_the_engine_gives_up_on_fails_its_entry_and_the_run_goes_on
      before = Regexp.timeout
      text = 'a' + 'x' * 1_000_000 + 'c'
      want = '/^a(x|y)*b$/'
      refused = 'pattern the engine refuses: ' + want
      subject = lambda do |n|
        raise text if n.negative?

        n.zero? ? text : n
      end
      r = extrunner(v1(['wait'], [{ 'in' => -1, 'err' => want },
                                  { 'in' => -1, 'err' => true, 'match' => { 'err' => { 'message' => want } } },
                                  { 'in' => 0, 'match' => { 'out' => want } },
                                  { 'in' => -1, 'err' => want, 'wait' => { 'cause' => 'engine#1' } },
                                  { 'in' => 1, 'out' => 1 }]))

      Regexp.timeout = 0.001
      one = assert_raises(VoxgigOmni::OmniError) { VoxgigOmni::Runner.matchval(want, text) }
      all = assert_raises(VoxgigOmni::OmniError) { r[:runsetflags].call(r[:spec]['g'], { all: true }, subject) }
      first = assert_raises(VoxgigOmni::OmniError) { r[:runset].call(r[:spec]['g'], subject) }

      assert_equal 'omni: ' + refused, one.message
      assert all.message.start_with?("omni: fib: 3 of 5 entries failed\n")
      3.times { |index| assert_includes all.message, "fib[#{index}]: #{refused}\n" }
      assert first.message.start_with?("omni: fib[0]: #{refused}\n")
    ensure
      Regexp.timeout = before
    end
  end

  def test_all_reports_every_failure
    r = extrunner(v1([], [{ 'in' => 5, 'out' => 6 }, { 'in' => 6, 'out' => 8 }, { 'in' => 7, 'out' => 14 }]))
    refuses('\Aomni: fib: 2 of 3 entries failed\n.*fib\[0\]: result mismatch.*fib\[2\]: result mismatch') do
      r[:runsetflags].call(r[:spec]['g'], { all: true }, FIBSUBJECT)
    end
    refuses('\Aomni: fib\[0\]: result mismatch') { r[:runset].call(r[:spec]['g'], FIBSUBJECT) }
  end
end

class TestExtPattern < Minitest::Test
  R = VoxgigOmni::Runner

  # The bytes of a text, a want, and whether the want is found. A pattern
  # reads a run of bytes that is no UTF-8 as one U+FFFD, and the byte that
  # ended the run again. A want that is a text is searched for by its bytes.
  ILLFORMED = [
    ['41', '/^\u0041$/', true],
    ['7F', '/^\u007f$/', true],
    ['C2 80', '/^\u0080$/', true],
    ['C3 A9', '/^\u00e9$/', true],
    ['DF BF', '/^\u07ff$/', true],
    ['E0 A0 80', '/^\u0800$/', true],
    ['E4 B8 AD', '/^\u4e2d$/', true],
    ['ED 9F BF', '/^\ud7ff$/', true],
    ['EE 80 80', '/^\ue000$/', true],
    ['EF BF BD', '/^\ufffd$/', true],
    ['EF BF BF', '/^\uffff$/', true],
    ['F0 90 80 80', "/^\u{10000}$/", true],
    ['F0 9F 98 80', "/^\u{1F600}$/", true],
    ['F4 8F BF BF', "/^\u{10FFFF}$/", true],
    ['EF BB BF 41', '/^\ufeff\u0041$/', true],
    ['80', '/^\ufffd$/', true],
    ['BF', '/^\ufffd$/', true],
    ['C3', '/^\ufffd$/', true],
    ['C3 41', '/^\ufffd\u0041$/', true],
    ['E2 82', '/^\ufffd$/', true],
    ['E2 82 41', '/^\ufffd\u0041$/', true],
    ['F0 9F 98', '/^\ufffd$/', true],
    ['F0 9F 41', '/^\ufffd\u0041$/', true],
    ['C0 80', '/^\ufffd\ufffd$/', true],
    ['C1 BF', '/^\ufffd\ufffd$/', true],
    ['E0 80 80', '/^\ufffd\ufffd\ufffd$/', true],
    ['E0 9F BF', '/^\ufffd\ufffd\ufffd$/', true],
    ['F0 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F0 8F BF BF', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['ED A0 80', '/^\ufffd\ufffd\ufffd$/', true],
    ['ED BF BF', '/^\ufffd\ufffd\ufffd$/', true],
    ['ED A0 BD ED B8 80', '/^\ufffd\ufffd\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F4 90 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F5 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd$/', true],
    ['F8 88 80 80 80', '/^\ufffd\ufffd\ufffd\ufffd\ufffd$/', true],
    ['FE', '/^\ufffd$/', true],
    ['FF', '/^\ufffd$/', true],
    ['41 FF 42', '/^\u0041\ufffd\u0042$/', true],
    ['61 F1 80 80 E1 80 C2 62 80 63 80 BF 64',
     '/^\u0061\ufffd\ufffd\ufffd\u0062\ufffd\u0063\ufffd\ufffd\u0064$/', true],
    ['C3', '/^\u00c3$/', false],
    ['C3', '/^$/', false],
    ['C3', '/^\ufffd\ufffd$/', false],
    ['E2 82', '/^\ufffd\ufffd$/', false],
    ['F0 9F 98', '/^\ufffd\ufffd\ufffd$/', false],
    ['ED A0 80', '/^\ufffd$/', false],
    ['ED A0 80', '/^.$/', false],
    ['F0 9F 98 80', '/^.$/', false],
    ['EF BB BF 41', '/^A$/', false],
    ['41 FF 42', '/^AB$/', false],
    ['41 FF 42', 'b', true],
    ['C3', 'a', false],
    ['F0 9F 98', 'x', false],
    ['C3 41', 'a', true],
    ['41 FF 42', "\xFFb", true],
    ['E2 82', "\uFFFD", false],
    ['FF', "\xFE", false]
  ].freeze

  def raises(want, base, sentence)
    err = assert_raises(VoxgigOmni::OmniError) { R.matchval(want, base) }
    assert_equal 'omni: ' + OUTSIDE + sentence, err.message
  end

  def test_matchval_raises_on_a_pattern_outside_the_subset
    raises('/a+?/', 'aa', LAZY + ' at 2: /a+?/')
    raises('/a{,3}/', 'a{,3}', 'a { that opens no count (write \\{) at 1: /a{,3}/')
  end

  def test_equality_and_the_form_of_a_want_come_before_the_gate
    [
      ['/a+?/', '/a+?/'],
      ['a+?', 'xA+?x'],
      ["/a\n+?/", "x/A\n+?/x"],
      ["/a\r+?/", "x/A\r+?/x"],
      ["/a\u2028+?/", "x/A\u2028+?/x"],
      ["/a\u2029+?/", "x/A\u2029+?/x"],
      ['//', 'a//b']
    ].each { |want, base| assert_equal true, R.matchval(want, base), want.inspect }
  end

  def test_checkpattern_answers_with_nothing_or_one_sentence
    assert_nil R.checkpattern('a+')
    assert_equal OUTSIDE + LAZY + ' at 2: /a+?/', R.checkpattern('a+?')
    assert_equal OUTSIDE + 'an empty pattern at 0: //', R.checkpattern('')
  end

  def test_a_count_and_a_nesting_are_held_at_their_bounds_whatever_the_digits
    ['a{0999}', 'a{1000}', 'a{0,1000}', 'a{1000,}', '((a{10}){10}){10}', '(a{0}){1000}', '(a{1000}){0}',
     '(a?){1000}', '(a{1000})*', '\\xff', '\\uffff', '\\u0000', '[\\x00-\\uffff]',
     '\\ud7ff\\ue000'].each { |source| assert_nil R.checkpattern(source), source }
    ['a{1001}', 'a{01000}', 'a{1000,1001}', 'a{4294967297}', 'a{18446744073709551617}',
     'a{99999999999999999999}'].each do |source|
      assert_equal OUTSIDE + 'a count past 1000 at 1: /' + source + '/', R.checkpattern(source)
    end
    assert_equal OUTSIDE + 'a count out of order at 1: /a{2,1}/', R.checkpattern('a{2,1}')
    ['((a{10}){10}){11}', '(a{2}){501}'].each do |source|
      assert_equal OUTSIDE + 'counts that multiply past 1000 at 0: /' + source + '/', R.checkpattern(source)
    end

    nest = ->(opening, depth) { opening * depth + 'a' + ')' * depth }
    assert_nil R.checkpattern(nest.call('(', 50))
    assert_nil R.checkpattern(nest.call('(?:', 50))
    assert_equal OUTSIDE + 'groups nested past 50 at 50: /' + nest.call('(', 51) + '/',
                 R.checkpattern(nest.call('(', 51))

    long = 'a' * 70_000
    assert_nil R.checkpattern(long + 'b')
    assert_equal OUTSIDE + LAZY + ' at 70001: /' + long + '+?/', R.checkpattern(long + '+?')
  end

  def test_a_text_is_matched_whole_from_the_empty_one_to_a_thousand_units
    assert_equal true, R.matchval('/^$/', '')
    assert_equal false, R.matchval('/a/', '')
    text = 'a' + 'x' * 1000 + 'b'
    assert_equal true, R.matchval('/^a[^b]{1000}b$/', text)
    assert_equal false, R.matchval('/^a[^b]{999}b$/', text)
    assert_equal true, R.matchval('/^(?:ax*)+b$/', text)
    pairs = PAIR * 500
    assert_equal true, R.matchval('/^.{1000}$/', pairs)
    assert_equal false, R.matchval('/^.{999}$/', pairs)
  end

  # Ruby warns of a repeat that holds nothing but a repeat, and with -w of a
  # class that names a character twice.
  def test_a_pattern_in_the_subset_is_matched_without_a_warning
    was = $VERBOSE
    $VERBOSE = true
    _out, warned = capture_io do
      assert_equal true, R.matchval('/^(a+)?(b*)*(c?)+((d+))?$/', 'aabd')
      assert_equal false, R.matchval('/^((a?)+|b)*c$/', 'aab')
      assert_equal true, R.matchval('/^(a*)*.$/', "a\u00e9")
      assert_equal true, R.matchval('/^[\\w\\da-z_0-9]+[^\\W\\D]$/', 'a_1')
    end
    assert_equal '', warned
  ensure
    $VERBOSE = was
  end

  def test_a_text_that_is_no_utf8_is_read_as_a_browser_reads_it
    ILLFORMED.each do |bytes, want, found|
      text = bytes.split.map { |byte| byte.to_i(16) }.pack('C*')
      [Encoding::UTF_8, Encoding::BINARY].each do |named|
        assert_equal found, R.matchval(want, text.dup.force_encoding(named)), "#{want} on #{bytes}, as #{named}"
      end
    end
  end

  def test_a_text_is_its_bytes_whatever_encoding_it_names
    assert_equal true, R.matchval('/^\\u00e9$/', "\xC3\xA9".b)
    assert_equal true, R.matchval('/^\\ufffd$/', "\u00e9".encode(Encoding::ISO_8859_1))
    assert_equal true, R.matchval('/^a\\u0000$/', 'a'.encode(Encoding::UTF_16LE))
    assert_equal true, R.matchval('/^\\["a\\ufffd"\\]$/', ["a\xC3".b])
    assert_equal "{\"\uFFFD\":\"\uFFFD\"}", VoxgigOmni::Util.jsonstr({ "\xFF".b => "\xC3".b })
  end

  def test_the_sentence_holds_a_source_that_is_no_utf8_byte_for_byte
    lazy = R.checkpattern("\xFF+?".b)
    assert_equal (OUTSIDE + LAZY + ' at 2: /').b + "\xFF+?/".b, lazy.b
    escape = R.checkpattern("\\\xFF".b)
    assert_equal (OUTSIDE + "the escape \\\uFFFD at 0: /").b + "\\\xFF/".b, escape.b
    assert_nil R.checkpattern("\xFF+".b)
    assert_nil R.checkpattern('a+'.encode(Encoding::UTF_16LE))
  end
end

class TestExtKeys < Minitest::Test
  def test_jsonstr_writes_the_keys_of_a_map_in_the_order_of_their_code_units
    made = {}
    ['b', 'a', "\uFFEE", PAIR, '10', '9', "\u00e9", "e\u0301", 'Z'].each { |key| made[key] = 1 }
    assert_equal "{\"10\":1,\"9\":1,\"Z\":1,\"a\":1,\"b\":1,\"e\u0301\":1,\"\u00e9\":1,\"#{PAIR}\":1,\"\uFFEE\":1}",
                 VoxgigOmni::Util.jsonstr(made)
  end
end
