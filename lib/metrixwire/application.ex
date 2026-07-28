defmodule MetrixWire.Application do
  @moduledoc """
  The SDK's OTP application. Declared as `mod:` in `mix.exs`, so it starts
  automatically the moment `:metrixwire` is a dependency of the host app.

  On boot it:

    1. resolves `MetrixWire.Config` (app env + ENV fallbacks),
    2. starts `:inets` and the `:metrixwire` httpc profile (transport HTTP client),
    3. starts a `Task.Supervisor` (fire-and-forget batch sends) and the
       `MetrixWire.Transport` GenServer (batching + flushing),
    4. attaches every `:telemetry` handler.

  Result: adding the dep + setting `METRIXWIRE_KEY` makes Phoenix fully automatic —
  zero code changes. With no API key the SDK boots in disabled mode (a warning is
  logged) and attaches nothing, so it's inert.
  """

  use Application
  require Logger

  alias MetrixWire.Config

  @impl true
  def start(_type, _args) do
    config = Config.load()

    unless config.enabled do
      if config.api_key == "" do
        Logger.warning("[metrixwire] no METRIXWIRE_KEY provided — SDK disabled.")
      end
    end

    children =
      if config.enabled do
        start_httpc_profile()

        [
          {Task.Supervisor, name: MetrixWire.TaskSupervisor},
          MetrixWire.Transport
        ]
      else
        []
      end

    opts = [strategy: :one_for_one, name: MetrixWire.Supervisor]

    with {:ok, pid} <- Supervisor.start_link(children, opts) do
      if config.enabled, do: MetrixWire.Telemetry.attach()
      {:ok, pid}
    end
  rescue
    # Booting the SDK must never take down the host application.
    e ->
      Logger.warning("[metrixwire] init failed: #{inspect(e)}")
      Supervisor.start_link([], strategy: :one_for_one, name: MetrixWire.Supervisor)
  end

  # Start :inets and a named httpc profile so our HTTP client is isolated from the
  # host app's default profile.
  defp start_httpc_profile do
    :inets.start()
    :inets.start(:httpc, profile: :metrixwire)
  rescue
    _ -> :ok
  catch
    _, _ -> :ok
  end
end
