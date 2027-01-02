# Omni internal JSON utilities.
#
# Self-contained by design: the omni runner must be able to test *any*
# library, including libraries that provide these same operations.

defmodule Voxgig.Omni.Util do
  @moduledoc "JSON value helpers for the omni test runner."

  # Value is JSON null.
  def nullmark, do: "__NULL__"
  # Value is not present.
  def undefmark, do: "__UNDEF__"
  # Value exists (not undefined).
  def existsmark, do: "__EXISTS__"

  # Elixir has nil for null, so absence needs its own marker.
  def absent, do: :"$omni_absent"

  def isabsent(val), do: val == absent()

  def ismap(val), do: is_map(val) and not is_struct(val)

  def islist(val), do: is_list(val)

  def isnode(val), do: ismap(val) or islist(val)

  # A JSON number? Booleans are not numbers.
  def isnum(val), do: is_number(val) and not is_boolean(val)

  def isstr(val), do: is_binary(val)

  def isnone(val), do: is_nil(val) or isabsent(val)

  @doc "Deep copy a JSON value (Elixir values are immutable)."
  def clone(val), do: val

  @doc "Read a map entry. Returns the absence marker when missing."
  def get(val, key) do
    if ismap(val) do
      Map.get(val, key, absent())
    else
      absent()
    end
  end

  def has(val, key), do: ismap(val) and Map.has_key?(val, key)

  @doc "Read a value by path. Returns the absence marker when a step is missing."
  def getpath(val, path) do
    Enum.reduce_while(path, val, fn part, current ->
      cond do
        islist(current) ->
          case Integer.parse(to_string(part)) do
            {index, ""} when index >= 0 ->
              if index < length(current) do
                {:cont, Enum.at(current, index)}
              else
                {:halt, absent()}
              end

            _ ->
              {:halt, absent()}
          end

        ismap(current) ->
          if Map.has_key?(current, to_string(part)) do
            {:cont, Map.get(current, to_string(part))}
          else
            {:halt, absent()}
          end

        true ->
          {:halt, absent()}
      end
    end)
  end

  @doc "Depth-first walk: children first, then the containing node."
  def walk(val, apply, path \\ []) do
    next =
      cond do
        islist(val) ->
          val
          |> Enum.with_index()
          |> Enum.map(fn {entry, index} -> walk(entry, apply, path ++ [to_string(index)]) end)

        ismap(val) ->
          Map.new(val, fn {key, entry} -> {key, walk(entry, apply, path ++ [key])} end)

        true ->
          val
      end

    apply.(next, path)
  end

  @doc "Deep structural equality: numbers by value, bools never numbers."
  def deepequal(a, b) do
    cond do
      is_boolean(a) or is_boolean(b) -> a === b
      isnum(a) or isnum(b) -> isnum(a) and isnum(b) and a == b
      isabsent(a) or isabsent(b) -> isabsent(a) and isabsent(b)
      is_nil(a) or is_nil(b) -> is_nil(a) and is_nil(b)
      islist(a) or islist(b) -> equal_lists(a, b)
      ismap(a) or ismap(b) -> equal_maps(a, b)
      true -> a === b
    end
  end

  defp equal_lists(a, b) do
    islist(a) and islist(b) and length(a) == length(b) and
      Enum.all?(Enum.zip(a, b), fn {x, y} -> deepequal(x, y) end)
  end

  defp equal_maps(a, b) do
    ismap(a) and ismap(b) and map_size(a) == map_size(b) and
      Enum.all?(a, fn {key, entry} ->
        Map.has_key?(b, key) and deepequal(entry, Map.get(b, key))
      end)
  end

  # Erlang has no infinite float. A number past the double range is held as
  # this whole number or its negative, which every float is below.
  @past Integer.pow(2, 1024)
  # From this magnitude up a whole number rounds to a double that is not finite.
  @pastrange Integer.pow(2, 1024) - Integer.pow(2, 970)

  @doc "What stands for a number past the double range, by its sign."
  def past(negative), do: if(negative, do: -@past, else: @past)

  @doc "Render a number the same way in every port: 5.0 prints as 5."
  def numstr(val) when is_integer(val) and (@pastrange <= val or val <= -@pastrange), do: "null"

  def numstr(val) do
    asfloat = val / 1

    cond do
      asfloat == Float.round(asfloat) and abs(asfloat) < 9_007_199_254_740_992.0 ->
        Integer.to_string(trunc(asfloat))

      true ->
        jsnum(asfloat)
    end
  end

  # Float.to_string gives the fewest digits that read back, laid out as 1.0e-7
  # and 1.0e21: JavaScript's String(val) lays the same digits out its own way.
  defp jsnum(val) do
    {mantissa, exp} =
      case String.split(Float.to_string(abs(val)), "e") do
        [mantissa, exp] -> {mantissa, String.to_integer(exp)}
        [mantissa] -> {mantissa, 0}
      end

    {whole, frac} =
      case String.split(mantissa, ".") do
        [whole, frac] -> {whole, frac}
        [whole] -> {whole, ""}
      end

    all = whole <> frac
    digits = String.trim_leading(all, "0")
    point = byte_size(whole) + exp - (byte_size(all) - byte_size(digits))
    digits = String.trim_trailing(digits, "0")
    count = byte_size(digits)
    sign = if val < 0, do: "-", else: ""

    cond do
      count <= point and point <= 21 ->
        sign <> digits <> String.duplicate("0", point - count)

      0 < point and point <= 21 ->
        sign <> binary_part(digits, 0, point) <> "." <> binary_part(digits, point, count - point)

      -6 < point and point <= 0 ->
        sign <> "0." <> String.duplicate("0", -point) <> digits

      true ->
        rest = if 1 < count, do: "." <> binary_part(digits, 1, count - 1), else: ""
        mark = if point < 1, do: "e-", else: "e+"
        sign <> binary_part(digits, 0, 1) <> rest <> mark <> Integer.to_string(abs(point - 1))
    end
  end

  # Whether a byte may follow the lead of a sequence of three bytes or four.
  defguardp follows(lead, next)
            when (lead in 0xE1..0xEC and next in 0x80..0xBF) or
                   (lead in 0xEE..0xEF and next in 0x80..0xBF) or
                   (lead in 0xF1..0xF3 and next in 0x80..0xBF) or
                   (0xE0 == lead and next in 0xA0..0xBF) or
                   (0xED == lead and next in 0x80..0x9F) or
                   (0xF0 == lead and next in 0x90..0xBF) or
                   (0xF4 == lead and next in 0x80..0x8F)

  @doc """
  The characters of a text, its bytes read as UTF-8. A run of bytes that is no
  UTF-8 is one U+FFFD, and the byte that ended the run is read again, as a
  browser reads it.
  """
  def chars(<<char::utf8, rest::binary>>), do: [char | chars(rest)]

  def chars(<<lead, next, last, rest::binary>>)
      when 0xF0 <= lead and follows(lead, next) and last in 0x80..0xBF,
      do: [0xFFFD | chars(rest)]

  def chars(<<lead, next, rest::binary>>) when follows(lead, next), do: [0xFFFD | chars(rest)]
  def chars(<<_, rest::binary>>), do: [0xFFFD | chars(rest)]
  def chars(<<>>), do: []

  @doc "The UTF-16 units of a text: a character past the BMP is two."
  def units(text) do
    Enum.flat_map(chars(text), fn
      char when char < 0x10000 -> [char]
      char -> [0xD800 + div(char - 0x10000, 0x400), 0xDC00 + rem(char, 0x400)]
    end)
  end

  @doc "Render a string as a JSON string literal."
  def quote_str(val) do
    escaped =
      val
      |> chars()
      |> Enum.map(fn ch ->
        case ch do
          ?" -> "\\\""
          ?\\ -> "\\\\"
          ?\n -> "\\n"
          ?\r -> "\\r"
          ?\t -> "\\t"
          other when other < 0x20 -> "\\u" <> String.pad_leading(Integer.to_string(other, 16), 4, "0")
          other -> <<other::utf8>>
        end
      end)
      |> Enum.join()

    "\"" <> escaped <> "\""
  end

  @doc "Compact JSON text with map keys sorted, identical in every port."
  def jsonstr(val) do
    cond do
      isabsent(val) -> "undefined"
      is_nil(val) -> "null"
      is_boolean(val) -> if val, do: "true", else: "false"
      isstr(val) -> quote_str(val)
      isnum(val) -> numstr(val)
      islist(val) -> "[" <> Enum.map_join(val, ",", &jsonstr/1) <> "]"
      ismap(val) -> "{" <> map_body(val) <> "}"
      true -> quote_str(inspect(val))
    end
  end

  # The canonical sorts keys by unit: a character past the BMP comes before one
  # from U+E000 up.
  defp map_body(val) do
    val
    |> Map.keys()
    |> Enum.sort_by(&units(to_string(&1)))
    |> Enum.map_join(",", fn key -> quote_str(to_string(key)) <> ":" <> jsonstr(Map.get(val, key)) end)
  end

  @doc "Strings verbatim, everything else as compact JSON."
  def stringify(val) do
    if isstr(val), do: val, else: jsonstr(val)
  end

  @doc "Render a path as a dotted string."
  def pathify(path), do: Enum.join(path, ".")
end
