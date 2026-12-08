defmodule ChronosWeb.SeedDefaultTest do
  @moduledoc """
  One documented seed default shared by the dashboard, the WebSocket
  subscribe, and the JSON API.

  `ChronosWeb.ApiParams.default_seed/0` is the single definition; each surface
  must resolve an absent `seed` to that value, so the browser and the
  CLI/JSON contract cannot drift apart.
  """

  use ChronosWeb.ConnCase, async: false

  import ChronosWeb.LiveViewHelpers, only: [assigns: 1]

  alias ChronosWeb.ApiParams
  alias ChronosWeb.ApiSocket

  setup do
    Chronos.TestHelpers.reset_rate_limit_on_exit()
  end

  test "is 1, matching the engine's documented default" do
    assert ApiParams.default_seed() == 1
    assert ApiParams.validate_seed(%{}, ApiParams.default_seed()) == {:ok, 1}
  end

  test "the dashboard session runs with the shared default", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/")

    assert :sys.get_state(assigns(view).sim).seed == ApiParams.default_seed()
  end

  test "the WebSocket subscribe runs with the shared default" do
    state = connected_state()

    {:reply, :ok, {:text, _ack}, state} =
      ApiSocket.handle_in({Jason.encode!(%{"op" => "subscribe", "tick_ms" => 20}), []}, state)

    assert :sys.get_state(state.session).seed == ApiParams.default_seed()

    {:reply, :ok, {:text, _payload}, _state} =
      ApiSocket.handle_in({Jason.encode!(%{op: "stop"}), []}, state)
  end

  test "the JSON API renders the same response with no seed and with the default", %{
    conn: conn
  } do
    omitted = conn |> post_json(%{tick: 0}) |> decode_body()
    explicit = conn |> post_json(%{tick: 0, seed: ApiParams.default_seed()}) |> decode_body()

    assert omitted == explicit
  end

  test "the seed default literal is defined once in lib/" do
    params = File.read!("lib/chronos_web/controllers/params.ex")

    surfaces = %{
      "dashboard" => File.read!("lib/chronos_web/live/sim_live.ex"),
      "socket" => File.read!("lib/chronos_web/api_socket.ex"),
      "json api" => File.read!("lib/chronos_web/controllers/simulation_controller.ex")
    }

    for {surface, source} <- surfaces do
      refute source =~ ~r/@(default_)?seed\s+\d/,
             "the #{surface} defines its own seed default; use ApiParams.default_seed/0"
    end

    assert length(Regex.scan(~r/@default_seed\s+1/, params)) == 1
  end

  defp connected_state do
    connect_info = %{peer_data: %{address: {127, 0, 0, 1}, port: 1234}, x_headers: []}
    {:ok, state} = ApiSocket.connect(%{connect_info: connect_info})
    {:ok, state} = ApiSocket.init(state)
    state
  end

  defp post_json(conn, payload) do
    conn
    |> put_req_header("content-type", "application/json")
    |> post("/api/simulate", Jason.encode!(payload))
  end

  defp decode_body(conn) do
    assert conn.status == 200
    Jason.decode!(conn.resp_body)
  end
end
