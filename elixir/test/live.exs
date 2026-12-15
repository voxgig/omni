# RUN: make test
#
# Live-object safety. An Elixir value is immutable and cannot hold itself,
# so a cyclic value cannot reach jsonstr or match here; what remains is
# errify meeting an error-shaped map, and jsonstr rendering a shared value
# in full.

defmodule OmniLiveTest do
  @moduledoc "The live-object checks for the Elixir port."

  alias Voxgig.Omni.Runner
  alias Voxgig.Omni.Util, as: U

  def same(want, got) do
    if want != got, do: raise("omni: expected #{inspect(want)}, got #{inspect(got)}")
  end

  def errify_map do
    out = Runner.errify(%{"name" => "HttpError", "message" => "not found", "status" => 404})
    same("HttpError", out["name"])
    same("not found", out["message"])
    same(404, out["status"])
    same("not found", Runner.errmessage(%{"message" => "not found"}))
  end

  def errify_plain do
    out = Runner.errify(%ArgumentError{message: "bad input"})
    same("ArgumentError", out["name"])
    same("bad input", out["message"])
  end

  def shared do
    val = %{"a" => 1}
    same(~s({"x":{"a":1},"y":{"a":1}}), U.jsonstr(%{"x" => val, "y" => val}))
    same(~s([{"a":1},{"a":1}]), U.jsonstr([val, val]))
  end

  def testcase(name, body, {pass, fail}) do
    try do
      body.()
      IO.puts("ok   - #{name}")
      {pass + 1, fail}
    rescue
      err ->
        IO.puts("FAIL - #{name}")
        IO.puts(Exception.message(err))
        {pass, fail + 1}
    end
  end
end

state = {0, 0}

state =
  OmniLiveTest.testcase(
    "live errify keeps an error-shaped map",
    &OmniLiveTest.errify_map/0,
    state
  )

state =
  OmniLiveTest.testcase(
    "live errify is unchanged for an exception",
    &OmniLiveTest.errify_plain/0,
    state
  )

state =
  OmniLiveTest.testcase(
    "live jsonstr renders a shared value in full",
    &OmniLiveTest.shared/0,
    state
  )

{passcount, failcount} = state

IO.puts("\n#{passcount} passed, #{failcount} failed")

System.halt(if 0 == failcount, do: 0, else: 1)
