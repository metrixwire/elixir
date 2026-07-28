defmodule MetrixWire.Context do
  @moduledoc """
  Process-dictionary holder for the "current trace".

  A Phoenix/Plug request runs in a single process, and Ecto/Finch telemetry is
  emitted in the CALLER process — so storing the active trace in the process
  dictionary correctly correlates every span to the request that issued it, with
  zero cross-request leakage on concurrent, per-request processes.
  """

  @key :__metrixwire_current_trace__

  @doc "The active trace for this process, or nil."
  def current do
    Process.get(@key)
  end

  @doc "Set the active trace for this process."
  def put(trace) do
    Process.put(@key, trace)
    trace
  end

  @doc "Clear the active trace."
  def clear do
    Process.delete(@key)
  end

  @doc """
  Update the active trace with `fun` (a `Trace.t -> Trace.t`), storing the result.
  No-op when there's no active trace. Never throws.
  """
  def update(fun) when is_function(fun, 1) do
    case current() do
      nil -> :ok
      trace -> put(fun.(trace))
    end

    :ok
  rescue
    _ -> :ok
  end
end
