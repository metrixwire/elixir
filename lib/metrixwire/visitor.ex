defmodule MetrixWire.Visitor do
  @moduledoc """
  Who sent a request, as far as the request itself says: client IP, user agent,
  language, referrer and whatever location / connection hints a CDN or browser
  attached. Nothing is parsed here — the collector turns this into device,
  browser, location and network and drops the IP. Collected automatically;
  `METRIXWIRE_VISITOR=off` disables it.
  """

  alias MetrixWire.{Config, Trace}

  @doc "Attach the visitor facts of `conn` to `trace` (when enabled)."
  def attach(%Trace{} = trace, conn) do
    if Config.get().visitor do
      case from_conn(conn) do
        nil -> trace
        visitor -> Trace.put_meta(trace, "visitor", visitor)
      end
    else
      trace
    end
  rescue
    _ -> trace
  end

  @doc "Raw visitor facts from a `Plug.Conn`-shaped map, or nil."
  def from_conn(conn) when is_map(conn) do
    headers = conn |> Map.get(:req_headers, []) |> Map.new(fn {k, v} -> {String.downcase(to_string(k)), v} end)
    get = fn name -> clip(Map.get(headers, name), 512) end

    first = fn names -> Enum.find_value(names, get) end

    ip =
      first.(~w(cf-connecting-ip true-client-ip x-real-ip fly-client-ip fastly-client-ip x-client-ip)) ||
        get.("x-forwarded-for") || remote_ip(conn)

    ip = ip && ip |> String.split(",") |> hd() |> String.trim() |> clip(64)
    ua = get.("user-agent")

    if is_nil(ip) and is_nil(ua) do
      nil
    else
      proto = get.("x-forwarded-proto")

      secure =
        cond do
          Map.get(conn, :scheme) == :https -> true
          proto -> proto |> String.split(",") |> hd() |> String.trim() == "https"
          true -> nil
        end

      %{
        "ip" => ip,
        "ua" => ua,
        "acceptLanguage" => clip(get.("accept-language"), 200),
        "referer" => get.("referer"),
        "secure" => secure,
        "httpVersion" => http_version(conn),
        "dnt" => if(get.("dnt") == "1", do: true),
        "saveData" => if(get.("save-data") == "on", do: true),
        "country" => first.(~w(cf-ipcountry cloudfront-viewer-country x-vercel-ip-country x-country-code x-appengine-country)),
        "region" => unq(first.(~w(cf-region cloudfront-viewer-country-region-name x-vercel-ip-country-region x-appengine-region))),
        "city" => unq(first.(~w(cf-ipcity cloudfront-viewer-city x-vercel-ip-city x-appengine-city))),
        "timezone" => first.(~w(cf-timezone cloudfront-viewer-time-zone x-vercel-ip-timezone)),
        "latitude" => num(first.(~w(cf-iplatitude cloudfront-viewer-latitude x-vercel-ip-latitude))),
        "longitude" => num(first.(~w(cf-iplongitude cloudfront-viewer-longitude x-vercel-ip-longitude))),
        "connection" => compact(%{"type" => get.("ect"), "downlink" => num(get.("downlink")), "rtt" => num(get.("rtt"))}),
        "hints" =>
          compact(%{
            "model" => strip(get.("sec-ch-ua-model")),
            "platform" => strip(get.("sec-ch-ua-platform")),
            "platformVersion" => strip(get.("sec-ch-ua-platform-version")),
            "mobile" =>
              case get.("sec-ch-ua-mobile") do
                "?1" -> true
                "?0" -> false
                _ -> nil
              end
          })
      }
      |> compact()
    end
  rescue
    _ -> nil
  end

  def from_conn(_), do: nil

  defp remote_ip(conn) do
    case Map.get(conn, :remote_ip) do
      ip when is_tuple(ip) -> ip |> :inet.ntoa() |> to_string()
      _ -> nil
    end
  rescue
    _ -> nil
  end

  defp http_version(conn) do
    case apply(Plug.Conn, :get_http_protocol, [conn]) do
      :"HTTP/1.0" -> "1.0"
      :"HTTP/1.1" -> "1.1"
      :"HTTP/2" -> "2"
      :"HTTP/3" -> "3"
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # Drop nil values; an empty nested map is dropped as well.
  defp compact(map) do
    map
    |> Enum.reject(fn {_k, v} -> is_nil(v) or v == %{} end)
    |> Map.new()
  end

  defp clip(nil, _), do: nil

  defp clip(v, max) when is_binary(v) do
    case String.trim(v) do
      "" -> nil
      t -> String.slice(t, 0, max)
    end
  end

  defp clip(_, _), do: nil

  defp num(nil), do: nil

  defp num(v) do
    case Float.parse(v) do
      {f, _} -> f
      :error -> nil
    end
  end

  defp unq(nil), do: nil
  defp unq(v), do: URI.decode_www_form(v)

  defp strip(nil), do: nil
  defp strip(v), do: clip(String.replace(v, "\"", ""), 64)
end
