# RUN: ruby test/test_live.rb
#
# Live-object safety: a runner driven with live objects rather than pure
# JSON meets cyclic values and error-shaped maps, which no JSON spec can
# carry, so these are pinned here rather than in the shared corpus.

require 'minitest/autorun'

require_relative '../lib/voxgig_omni'

# A parent that reaches a child, and a child that reaches the parent again.
def cyclic
  client = { 'name' => 'client' }
  ctx = { 'client' => client, 'opname' => 'load' }
  client['rootctx'] = ctx
  ctx
end

class TestLive < Minitest::Test
  R = VoxgigOmni::Runner
  U = VoxgigOmni::Util

  def test_match_reads_a_cyclic_base
    R.match({}, 0, {}, { 'opname' => 'load' }, cyclic)
  end

  def test_match_still_fails_a_mismatch_on_a_cyclic_base
    assert_raises(VoxgigOmni::OmniError) { R.match({}, 0, {}, { 'opname' => 'save' }, cyclic) }
  end

  def test_jsonstr_renders_a_cycle
    out = U.jsonstr(cyclic)
    assert_match(/\[Circular\]/, out)
    assert_match(/"opname":"load"/, out)
  end

  def test_jsonstr_renders_a_shared_value_in_full
    shared = { 'a' => 1 }
    assert_equal '{"x":{"a":1},"y":{"a":1}}', U.jsonstr({ 'x' => shared, 'y' => shared })
    assert_equal '[{"a":1},{"a":1}]', U.jsonstr([shared, shared])
  end

  def test_errify_keeps_an_error_shaped_map
    out = R.errify({ 'name' => 'HttpError', 'message' => 'not found', 'status' => 404 })
    assert_equal 'HttpError', out['name']
    assert_equal 'not found', out['message']
    assert_equal 404, out['status']
    assert_equal 'not found', R.errmessage({ 'message' => 'not found' })
  end

  def test_errify_is_unchanged_for_an_exception_and_a_bare_value
    err = R.errify(TypeError.new('bad input'))
    assert_equal 'TypeError', err['name']
    assert_equal 'bad input', err['message']

    str = R.errify('plain string')
    assert_equal 'Error', str['name']
    assert_equal 'plain string', str['message']
  end
end
