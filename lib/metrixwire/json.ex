defmodule MetrixWire.JSON do
  @moduledoc """
  Minimal, dependency-free JSON encoder — a fallback used only when neither the
  built-in `JSON` module (OTP 27+/Elixir 1.18+) nor `Jason` is available.

  It handles exactly the shapes the SDK emits: maps with string keys, lists,
  strings, integers, floats, booleans and nil. It is not a general-purpose encoder.
  """

  @doc "Encode a term to a JSON binary. Never throws — returns an empty batch on error."
  def encode(term) do
    IO.iodata_to_binary(do_encode(term))
  rescue
    _ -> ~s({"traces":[]})
  end

  defp do_encode(nil), do: "null"
  defp do_encode(true), do: "true"
  defp do_encode(false), do: "false"

  defp do_encode(v) when is_integer(v), do: Integer.to_string(v)

  defp do_encode(v) when is_float(v) do
    # Emit integral floats as-is; JSON doesn't distinguish, and the server rounds.
    :erlang.float_to_binary(v, [:short])
  end

  defp do_encode(v) when is_binary(v), do: encode_string(v)
  defp do_encode(v) when is_atom(v), do: encode_string(Atom.to_string(v))

  defp do_encode(v) when is_list(v) do
    ["[", v |> Enum.map(&do_encode/1) |> Enum.intersperse(","), "]"]
  end

  defp do_encode(v) when is_map(v) do
    inner =
      v
      |> Enum.map(fn {k, val} -> [encode_string(to_key(k)), ":", do_encode(val)] end)
      |> Enum.intersperse(",")

    ["{", inner, "}"]
  end

  # Anything unexpected becomes its inspected string so encoding never fails.
  defp do_encode(other), do: encode_string(inspect(other))

  defp to_key(k) when is_binary(k), do: k
  defp to_key(k) when is_atom(k), do: Atom.to_string(k)
  defp to_key(k), do: to_string(k)

  defp encode_string(str) do
    [?", escape(str), ?"]
  end

  defp escape(str) do
    for <<char <- str>>, into: [], do: escape_char(char)
  end

  defp escape_char(?"), do: "\\\""
  defp escape_char(?\\), do: "\\\\"
  defp escape_char(?\n), do: "\\n"
  defp escape_char(?\r), do: "\\r"
  defp escape_char(?\t), do: "\\t"
  defp escape_char(?\b), do: "\\b"
  defp escape_char(?\f), do: "\\f"
  defp escape_char(char) when char < 0x20, do: :io_lib.format("\\u~4.16.0b", [char])
  defp escape_char(char), do: char
end
