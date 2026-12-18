defmodule Chronos.Desktop.SessionTest do
  use ExUnit.Case, async: false

  alias Chronos.Desktop.Session

  test "desktop session recovery keeps this launcher's redemptions and authorized browser" do
    previous = Application.fetch_env(:chronos, :desktop)
    instance = Session.nonce()
    secret = :crypto.strong_rand_bytes(32) |> Base.encode64()
    Application.put_env(:chronos, :desktop, %{instance: instance, secret: secret, port: 41_777})

    on_exit(fn ->
      case previous do
        {:ok, config} -> Application.put_env(:chronos, :desktop, config)
        :error -> Application.delete_env(:chronos, :desktop)
      end
    end)

    supervisor =
      start_supervised!(%{
        id: :desktop_session_test_supervisor,
        start: {Supervisor, :start_link, [[Session], [strategy: :one_for_one]]},
        type: :supervisor
      })

    first_pid = Process.whereis(Session)
    assert {:ok, ^instance} = Session.redeem(Session.issue(secret, instance))
    previous_redemptions = :sys.get_state(first_pid).redeemed
    assert map_size(previous_redemptions) == 1

    assert :ok = Supervisor.terminate_child(supervisor, Session)
    assert {:ok, recovered} = Supervisor.restart_child(supervisor, Session)
    refute recovered == first_pid
    assert :sys.get_state(recovered).redeemed == previous_redemptions
    assert Session.verified?(%{Session.key() => instance})
    assert {:ok, ^instance} = Session.redeem(Session.issue(secret, instance))
    assert map_size(:sys.get_state(recovered).redeemed) == 2
  end
end
