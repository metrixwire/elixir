defmodule MetrixWire.Transport do
  @moduledoc """
  Batches finished traces in a GenServer and flushes them to the ingest endpoint on
  a timer + once a max-batch threshold is reached. Delivery uses the built-in
  `:httpc` / `:inets` (no external HTTP client dependency).

  Every network path is wrapped so a dead or slow MetrixWire API can never crash or
  block the host app: short timeout, all errors swallowed, sends happen off the
  request path (in the GenServer, and the HTTP call itself in a detached Task).
  A final synchronous flush runs on `terminate`.
  """

  use GenServer
  require Logger

  alias MetrixWire.{Config, Trace}

  @name __MODULE__

  # ── public API (called by instrumentation) ────────────────────────────────

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: @name)
  end

  @doc "Enqueue a finished trace. Non-blocking (async cast)."
  def enqueue(%Trace{} = trace) do
    if Config.enabled?() and Process.whereis(@name) do
      GenServer.cast(@name, {:enqueue, Trace.to_map(trace)})
    end

    :ok
  rescue
    _ -> :ok
  end

  @doc "Force a synchronous flush of everything currently buffered."
  def flush do
    if Process.whereis(@name), do: GenServer.call(@name, :flush, 5_000)
    :ok
  rescue
    _ -> :ok
  end

  # ── GenServer ─────────────────────────────────────────────────────────────

  @impl true
  def init(_opts) do
    config = Config.get()
    Process.flag(:trap_exit, true)
    schedule_flush(config.flush_interval_ms)
    {:ok, %{config: config, buffer: []}}
  end

  @impl true
  def handle_cast({:enqueue, trace_map}, %{buffer: buffer, config: config} = state) do
    buffer = [trace_map | buffer]

    if length(buffer) >= config.max_batch do
      send_batch(Enum.reverse(buffer), config)
      {:noreply, %{state | buffer: []}}
    else
      {:noreply, %{state | buffer: buffer}}
    end
  end

  @impl true
  def handle_call(:flush, _from, %{buffer: buffer, config: config} = state) do
    send_batch_sync(Enum.reverse(buffer), config)
    {:reply, :ok, %{state | buffer: []}}
  end

  @impl true
  def handle_info(:flush_tick, %{buffer: buffer, config: config} = state) do
    send_batch(Enum.reverse(buffer), config)
    schedule_flush(config.flush_interval_ms)
    {:noreply, %{state | buffer: []}}
  end

  # Ignore stray messages (e.g. Task completions / EXITs) — must never crash.
  @impl true
  def handle_info(_msg, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, %{buffer: buffer, config: config}) do
    # Last-chance flush on shutdown.
    send_batch_sync(Enum.reverse(buffer), config)
    :ok
  rescue
    _ -> :ok
  end

  # ── flushing ──────────────────────────────────────────────────────────────

  defp schedule_flush(interval_ms) do
    Process.send_after(self(), :flush_tick, interval_ms)
  end

  # Fire the HTTP call in a detached, unlinked Task so a slow/hanging send never
  # backs up the GenServer mailbox (each batch is independent, fire-and-forget).
  defp send_batch([], _config), do: :ok

  defp send_batch(batch, config) do
    Task.Supervisor.start_child(MetrixWire.TaskSupervisor, fn ->
      post(batch, config)
    end)

    :ok
  rescue
    # If the task supervisor isn't up for some reason, send inline (still guarded).
    _ ->
      post(batch, config)
      :ok
  end

  defp send_batch_sync([], _config), do: :ok
  defp send_batch_sync(batch, config), do: post(batch, config)

  defp envelope(batch, %Config{environment: env}) when is_binary(env) and env != "", do: %{"traces" => batch, "environment" => env}
  defp envelope(batch, _config), do: %{"traces" => batch}

  defp post(batch, %Config{} = config) do
    with true <- config.enabled,
         true <- config.api_key != "",
         {:ok, body} <- encode(envelope(batch, config)) do
      url = String.to_charlist(config.endpoint)

      headers = [
        {~c"x-api-key", String.to_charlist(config.api_key)}
      ]

      request = {url, headers, ~c"application/json", body}

      http_opts = [
        timeout: config.timeout_ms,
        connect_timeout: config.timeout_ms
      ]

      :httpc.request(:post, request, http_opts, [body_format: :binary], :metrixwire)
    else
      _ -> :ok
    end
  rescue
    _ -> :ok
  catch
    # :httpc can throw on malformed URLs / DNS failures — swallow everything.
    _, _ -> :ok
  end

  # JSON.encode/1 is built in on OTP 27+/Elixir 1.18+. Fall back to Jason if the
  # host app happens to provide it; otherwise a hand-rolled encoder guarantees we
  # never need an external dependency.
  defp encode(term) do
    cond do
      Code.ensure_loaded?(JSON) and function_exported?(JSON, :encode, 1) ->
        {:ok, JSON.encode!(term)}

      Code.ensure_loaded?(Jason) ->
        {:ok, apply(Jason, :encode!, [term])}

      true ->
        {:ok, MetrixWire.JSON.encode(term)}
    end
  rescue
    _ -> :error
  end
end
