defmodule Chronos.Application do
  use Application

  def start(_type, _args) do
    :persistent_term.put({__MODULE__, :started_at_monotonic_s}, System.monotonic_time(:second))
    Chronos.Telemetry.attach()

    children = [
      {Phoenix.PubSub, name: Chronos.PubSub},
      {Chronos.RateLimit, clean_period: :timer.minutes(1)},
      Chronos.SimSupervisor
    ]

    children =
      if Chronos.Desktop.Session.enabled?(),
        do:
          children ++
            [Chronos.Desktop.Session, ChronosWeb.LocalSweeps.Runtime, ChronosWeb.Endpoint],
        else: children ++ [ChronosWeb.Endpoint]

    opts = [strategy: :one_for_one, name: Chronos.Supervisor]
    Supervisor.start_link(children, opts)
  end
end
