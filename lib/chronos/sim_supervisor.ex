defmodule Chronos.SimSupervisor do
  @moduledoc """
  Supervises per-connection simulation sessions.

  Sessions are `:temporary` children: when a browser disconnects the owning
  LiveView stops its session explicitly (and the session also monitors its
  owner as a backstop), so there is no reason to restart a dead session.

  ## Admission bound

  `max_children` caps how many sessions may run at once. The cap is
  configuration (`config :chronos, :sim_max_children`, default
  #{512}), so a deployment can tune it without recompiling and a test or
  script can lower it to hit the bound. `start_sim/2` returns
  `{:error, :max_children}` for a session over the cap instead of crashing the
  caller; the bound is enforced by the supervisor itself, so concurrent
  starts cannot race past it.
  """

  use DynamicSupervisor

  alias Chronos.SimServer

  @default_max_children 512

  @doc """
  The configured session cap.

  Reads `:chronos, :sim_max_children`, falling back to
  `#{@default_max_children}` for a missing or invalid value (a bad setting
  must never remove the bound).
  """
  @spec max_children() :: pos_integer()
  def max_children do
    case Application.get_env(:chronos, :sim_max_children, @default_max_children) do
      value when is_integer(value) and value > 0 -> value
      _other -> @default_max_children
    end
  end

  @doc """
  Starts the session supervisor.

  Options: `:name` (defaults to `#{__MODULE__}`) and `:max_children` (defaults
  to `max_children/0`). Both exist so tests can run an isolated, small-cap
  supervisor without touching the global one.
  """
  def start_link(opts \\ []) do
    {name, opts} = Keyword.pop(opts, :name, __MODULE__)
    DynamicSupervisor.start_link(__MODULE__, opts, name: name)
  end

  @doc """
  Starts a simulation session owned by the calling process under `supervisor`.

  Returns `{:error, :max_children}` when the supervisor is at its cap.
  """
  @spec start_sim(keyword(), Supervisor.supervisor()) ::
          {:ok, pid()} | {:ok, pid(), term()} | :ignore | {:error, term()}
  def start_sim(opts \\ [], supervisor \\ __MODULE__) do
    opts = Keyword.put_new(opts, :owner, self())
    child_spec = Supervisor.child_spec({SimServer, opts}, restart: :temporary)
    DynamicSupervisor.start_child(supervisor, child_spec)
  end

  @doc "Starts a supervised, server-owned session at a captured experiment checkpoint."
  def start_case(%Chronos.RunState{} = settings, checkpoint, receiver, opts \\ []) do
    supervisor = Keyword.get(opts, :supervisor, __MODULE__)
    args = {:studio_case, settings, checkpoint, receiver, self(), opts[:scene_baseline]}
    child_spec = Supervisor.child_spec({SimServer, args}, restart: :temporary)
    DynamicSupervisor.start_child(supervisor, child_spec)
  end

  @doc "Stops a session if it is still running."
  @spec stop_sim(pid(), Supervisor.supervisor()) :: :ok
  def stop_sim(pid, supervisor \\ __MODULE__) when is_pid(pid) do
    case DynamicSupervisor.terminate_child(supervisor, pid) do
      :ok -> :ok
      {:error, :not_found} -> :ok
    end
  end

  @impl true
  def init(opts) do
    DynamicSupervisor.init(
      strategy: :one_for_one,
      max_children: Keyword.get(opts, :max_children, max_children())
    )
  end
end
