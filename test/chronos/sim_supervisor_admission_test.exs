defmodule Chronos.SimSupervisorAdmissionTest do
  # Uses the globally supervised DynamicSupervisor only for the max_children/0
  # configuration assertions; the admission tests run an isolated supervisor.
  use ExUnit.Case, async: false

  alias Chronos.SimSupervisor

  test "max_children is a finite, configurable bound" do
    assert is_integer(SimSupervisor.max_children())
    assert SimSupervisor.max_children() > 0

    previous = Application.get_env(:chronos, :sim_max_children)

    try do
      Application.put_env(:chronos, :sim_max_children, 3)
      assert SimSupervisor.max_children() == 3

      # A bad setting never removes the bound.
      Application.put_env(:chronos, :sim_max_children, :unbounded)
      assert SimSupervisor.max_children() == 512
    after
      if previous,
        do: Application.put_env(:chronos, :sim_max_children, previous),
        else: Application.delete_env(:chronos, :sim_max_children)
    end
  end

  test "the N+1th session is refused and the supervised count stays bounded" do
    name = :"sim_sup_#{System.unique_integer([:positive])}"
    start_supervised!({SimSupervisor, name: name, max_children: 2})

    sessions =
      for _ <- 1..2 do
        assert {:ok, pid} = SimSupervisor.start_sim([scenario: "orbit"], name)
        pid
      end

    assert {:error, :max_children} = SimSupervisor.start_sim([scenario: "orbit"], name)

    counts = DynamicSupervisor.count_children(name)
    assert counts.active == 2
    assert counts.active <= SimSupervisor.max_children()

    # Freeing a slot admits the next session again.
    assert :ok = SimSupervisor.stop_sim(hd(sessions), name)
    assert {:ok, pid} = SimSupervisor.start_sim([scenario: "orbit"], name)
    assert DynamicSupervisor.count_children(name).active == 2

    for pid <- [pid | tl(sessions)], Process.alive?(pid), do: SimSupervisor.stop_sim(pid, name)

    assert DynamicSupervisor.count_children(name).active == 0
  end
end
