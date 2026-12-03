defmodule MetrixWire.Plug do
  @moduledoc """
  Drop-in Plug for **bare Plug** apps (no Phoenix). Add one line to your pipeline:

      plug MetrixWire.Plug

  and every request opens exactly one trace, with Ecto/Finch spans attaching
  automatically via the process dictionary. Phoenix apps need NO such line —
  Phoenix emits `[:phoenix, :endpoint, :*]` telemetry which the SDK already hooks.

  This module is `Plug`-compatible without a compile-time dependency on `:plug`:
  it implements `init/1` and `call/2` structurally, and it registers a
  `before_send` callback so the trace closes with the final response status.
  Defensive at every step — instrumentation must never change the response.
  """

  alias MetrixWire.{Context, Trace}

  @doc false
  def init(opts), do: opts

  @doc false
  def call(conn, _opts) do
    if MetrixWire.enabled?() do
      method = Map.get(conn, :method, "GET")
      path = request_path(conn)
      route = "#{method} #{path}"
      Context.put(route |> Trace.new(method) |> MetrixWire.Visitor.attach(conn))

      register_before_send(conn, fn conn ->
        finish(conn)
        conn
      end)
    else
      conn
    end
  rescue
    _ -> conn
  end

  # Close the active trace using the final response status.
  defp finish(conn) do
    case Context.current() do
      %Trace{} = trace ->
        status = Map.get(conn, :status)

        trace =
          trace
          |> refine_route(conn)
          |> maybe_error_status(status)
          |> Trace.finalize()

        MetrixWire.enqueue(trace)
        Context.clear()

      _ ->
        :ok
    end
  rescue
    _ -> :ok
  end

  # If a router (e.g. Plug.Router) stashed a *static* matched route pattern, prefer
  # it. Skip wildcard/glob patterns (":param", "*rest") — for those the concrete
  # request path (already on the trace) is the more useful, stable route name.
  defp refine_route(trace, conn) do
    case conn |> Map.get(:private, %{}) |> Map.get(:plug_route) do
      {route, _fun} when is_binary(route) ->
        if String.contains?(route, [":", "*"]) do
          trace
        else
          %{trace | route: "#{trace.method} #{route}"}
        end

      _ ->
        trace
    end
  rescue
    _ -> trace
  end

  defp maybe_error_status(trace, status) when is_integer(status) and status >= 500 do
    %{Trace.put_meta(trace, "statusCode", status) | status: "error"}
  end

  defp maybe_error_status(trace, status) when is_integer(status) and status > 0 do
    Trace.put_meta(trace, "statusCode", status)
  end

  defp maybe_error_status(trace, _status), do: trace

  defp request_path(conn) do
    case Map.get(conn, :request_path) do
      p when is_binary(p) and p != "" -> p
      _ -> "/"
    end
  end

  # Call Plug.Conn.register_before_send/2 without a compile-time :plug dependency.
  defp register_before_send(conn, fun) do
    apply(Plug.Conn, :register_before_send, [conn, fun])
  rescue
    _ -> conn
  end
end
