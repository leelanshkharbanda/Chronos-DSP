defmodule ChronosWeb.WorldAuthoring do
  @moduledoc false

  use Phoenix.Component

  alias Chronos.{PanelEdit, SceneEdit}

  attr(:frame, :map, required: true)
  attr(:selection, :string, required: true)
  attr(:materials, :list, required: true)
  attr(:error, :string, default: nil)
  attr(:can_redo, :boolean, required: true)
  attr(:can_undo, :boolean, required: true)
  attr(:blank_link, :boolean, default: false)
  attr(:motion_enabled, :boolean, default: false)

  def controls(assigns) do
    selected_node = Enum.find(assigns.frame.nodes, &(node_key(&1) == assigns.selection))
    selected_wall = Enum.find(assigns.frame.walls, &(wall_key(&1) == assigns.selection))

    assigns =
      assign(assigns,
        node: selected_node,
        wall: selected_wall,
        dimensions: if(selected_wall, do: dimensions(selected_wall.vertices)),
        no_receivers: not Enum.any?(assigns.frame.nodes, &(&1.type in [:rx, "rx"]))
      )

    ~H"""
    <details id="world-authoring" class="control-group">
      <summary>Exact world editing</summary>
      <p>Enter coordinates in metres (−5 to +5). Edits stay on the current tick.</p>
      <div class="bench-guide-actions">
        <button type="button" class="button small" phx-click="undo" disabled={!@can_undo}>Undo</button>
        <button id="world-redo" type="button" class="button small" phx-click="redo" disabled={!@can_redo}>Redo</button>
        <a :if={@blank_link} class="button small" href="/studio/projects/new?world=blank">Start a separate blank project</a>
      </div>
      <p :if={@no_receivers}>Add a receiver before measuring, pinning or saving a project.</p>
      <p :if={@error} id="world-edit-error" role="alert"><%= @error %></p>
      <form id="world-edit-select" phx-change="world_select">
        <label for="world-entity">Edit object</label>
        <select id="world-entity" name="selection">
          <option value="" selected={@selection in [nil, ""]}>Choose a radio or wall</option>
          <option :for={node <- @frame.nodes} value={node_key(node)} selected={node_key(node) == @selection}>
            <%= if node.type in ["tx", :tx], do: "TX", else: "RX" %> · <%= node.id %>
          </option>
          <option :for={wall <- @frame.walls} value={wall_key(wall)} selected={wall_key(wall) == @selection}>
            Wall · <%= wall.id %>
          </option>
        </select>
      </form>
      <form :if={@node} id="world-edit-node" phx-submit="world_edit" aria-label="Exact radio position">
        <input type="hidden" name="edit" value="move_radio" />
        <input type="hidden" name="entity_id" value={@node.id} />
        <.coordinate id="node-x" name="x" label="X" value={Enum.at(@node.pos, 0)} />
        <.coordinate id="node-y" name="y" label="Y" value={Enum.at(@node.pos, 1)} />
        <.coordinate id="node-z" name="z" label="Z" value={Enum.at(@node.pos, 2)} />
        <button type="submit" class="button small">Set radio position</button>
        <button type="button" class="button small" phx-click="world_edit" phx-value-edit="remove_radio" phx-value-entity_id={@node.id}>Remove radio</button>
        <p>Set TX/RX antenna gain in Controls → Link budget.</p>
      </form>
      <form :if={@node && @motion_enabled} id="world-waypoints" phx-submit="world_edit" aria-label="Radio waypoint motion">
        <input type="hidden" name="edit" value="waypoints" />
        <input type="hidden" name="entity_id" value={@node.id} />
        <label for="world-waypoint-rows">Waypoints: ticks from now, X (m), Y (m), Z (m)</label>
        <textarea id="world-waypoint-rows" name="waypoints" rows="3" maxlength="1000"
          aria-describedby="world-waypoint-help" required><%= waypoint_text(@node) %></textarea>
        <p id="world-waypoint-help">One comma-separated point per line, e.g. 10, 1, 0, 0. One tick is 0.1 s. The radio starts where it is, follows the points in order, then stops.</p>
        <button type="submit" class="button small">Set motion</button>
        <button :if={Map.has_key?(@node, :waypoints)} type="button" class="button small" phx-click="world_edit" phx-value-edit="clear_waypoints" phx-value-entity_id={@node.id}>Stop motion</button>
      </form>
      <p :if={@wall && !@dimensions}>Use the stage and wall properties for this non-rectangular wall.</p>
      <.wall_form :if={@wall && @dimensions} id="edit" wall={@wall} settings={@dimensions} materials={@materials} />
      <details id="world-add-radio-details">
        <summary>Add a transmitter or receiver</summary>
        <form id="world-add-radio" phx-submit="world_edit" aria-label="Add radio">
          <input type="hidden" name="edit" value="add_radio" />
          <label for="world-radio-type">Radio type</label>
          <select id="world-radio-type" name="type">
            <option value="tx">Transmitter (TX)</option>
            <option value="rx">Receiver (RX)</option>
          </select>
          <.coordinate id="new-x" name="x" label="X" value={0} />
          <.coordinate id="new-y" name="y" label="Y" value={0} />
          <.coordinate id="new-z" name="z" label="Z" value={0} />
          <button type="submit" class="button small">Add radio</button>
        </form>
      </details>
      <details id="world-add-wall-details">
        <summary>Add a wall by endpoints</summary>
        <.wall_form id="add" wall={nil} settings={%{a: {0.7, -0.5}, b: {0.7, 0.5}, bottom: -0.5, top: 0.5}} materials={@materials} />
      </details>
    </details>
    """
  end

  attr(:id, :string, required: true)
  attr(:wall, :any, required: true)
  attr(:settings, :map, required: true)
  attr(:materials, :list, required: true)

  defp wall_form(assigns) do
    ~H"""
    <form id={"world-#{@id}-wall"} phx-submit="world_edit" aria-label={if @wall, do: "Exact wall dimensions", else: "Add wall by endpoints"}>
      <input type="hidden" name="edit" value={@id <> "_wall"} />
      <input :if={@wall} type="hidden" name="entity_id" value={@wall.id} />
      <.coordinate id={@id <> "-ax"} name="ax" label="Endpoint A · X" value={elem(@settings.a, 0)} />
      <.coordinate id={@id <> "-ay"} name="ay" label="Endpoint A · Y" value={elem(@settings.a, 1)} />
      <.coordinate id={@id <> "-bx"} name="bx" label="Endpoint B · X" value={elem(@settings.b, 0)} />
      <.coordinate id={@id <> "-by"} name="by" label="Endpoint B · Y" value={elem(@settings.b, 1)} />
      <.coordinate id={@id <> "-bottom"} name="bottom" label="Bottom Z" value={@settings.bottom} />
      <.coordinate id={@id <> "-top"} name="top" label="Top Z" value={@settings.top} />
      <label for={"world-#{@id}-material"}>Material</label>
      <select id={"world-#{@id}-material"} name="material">
        <option :for={material <- @materials} value={material.id} selected={to_string(material.id) == to_string(if(@wall, do: @wall.material, else: :concrete))}>
          <%= material.name %>
        </option>
      </select>
      <button type="submit" class="button small"><%= if @wall, do: "Set wall dimensions", else: "Add exact wall" %></button>
    </form>
    """
  end

  attr(:id, :string, required: true)
  attr(:name, :string, required: true)
  attr(:label, :string, required: true)
  attr(:value, :any, required: true)

  defp coordinate(assigns) do
    ~H"""
    <label for={"world-#{@id}"}><%= @label %> (m)</label>
    <input id={"world-#{@id}"} type="number" name={@name} min="-5" max="5" step="any" value={@value} required />
    """
  end

  defp dimensions(vertices) do
    case SceneEdit.wall_dimensions(Enum.map(vertices, &List.to_tuple/1)) do
      {:ok, dimensions} -> dimensions
      {:error, _reason} -> nil
    end
  end

  defp node_key(node), do: "radio:" <> to_string(node.id)
  defp wall_key(wall), do: "wall:" <> to_string(wall.id)

  defp waypoint_text(%{waypoints: [[start | _] | points]}) do
    Enum.map_join(points, "\n", fn [tick | pos] -> Enum.join([tick - start | pos], ", ") end)
  end

  defp waypoint_text(_node), do: ""

  def apply_edit(
        world,
        %{"edit" => "waypoints", "entity_id" => id, "waypoints" => rows},
        tick,
        true
      )
      when is_binary(rows) and byte_size(rows) <= 1000 do
    points =
      rows
      |> String.split("\n", trim: true)
      |> Enum.map(fn row ->
        case String.split(row, ",") |> Enum.map(&String.trim/1) do
          [offset, x, y, z] ->
            with {delta, ""} <- Integer.parse(offset),
                 {:ok, coords} <- radio_position(%{"x" => x, "y" => y, "z" => z}) do
              {delta, coords}
            else
              _ -> nil
            end

          _ ->
            nil
        end
      end)

    SceneEdit.set_waypoints(world, id, tick, points)
  end

  def apply_edit(world, %{"edit" => "clear_waypoints", "entity_id" => id}, _tick, true),
    do: SceneEdit.clear_waypoints(world, id)

  def apply_edit(world, params, _tick, _private?), do: apply_edit(world, params)

  def apply_edit(world, %{"edit" => "add_radio", "type" => type} = params)
      when type in ["tx", "rx"] do
    with {:ok, pos} <- radio_position(params) do
      PanelEdit.add_node(world, if(type == "tx", do: :tx, else: :rx), pos)
    end
  end

  def apply_edit(world, %{"edit" => "move_radio", "entity_id" => id} = params) do
    with {:ok, pos} <- radio_position(params), do: SceneEdit.set_node_position(world, id, pos)
  end

  def apply_edit(world, %{"edit" => "remove_radio", "entity_id" => id}),
    do: PanelEdit.remove_node(world, id)

  def apply_edit(world, %{"edit" => action, "material" => material} = params)
      when action in ["add_wall", "edit_wall"] do
    with {:ok, [ax, ay, bx, by, bottom, top]} <-
           numbers(params, ~w(ax ay bx by bottom top)) do
      opts = [bottom: bottom, top: top, material: material]

      if action == "add_wall" do
        with {:ok, updated, _id} <- SceneEdit.add_wall_at(world, {ax, ay}, {bx, by}, opts),
             do: {:ok, updated}
      else
        SceneEdit.set_wall_at(world, params["entity_id"], {ax, ay}, {bx, by}, opts)
      end
    end
  end

  def apply_edit(_world, _params), do: {:error, :invalid_payload}

  def error(:too_short), do: "Wall endpoints must be at least 0.25 m apart."
  def error(:wall_height), do: "Top Z must be at least 0.1 m above Bottom Z."
  def error(:unknown_entity), do: "That object no longer exists."

  def error(:invalid_value),
    do: "Use finite coordinates between −5 and +5 m and a listed material."

  def error(:radio_cap_reached), do: "Radio limit reached. Remove one before adding another."
  def error(:wall_cap_reached), do: "Wall limit reached. Remove a wall before adding another."

  def error(:waypoints),
    do:
      "Enter 1 to 12 waypoints with increasing whole ticks (1–6000) and coordinates between −5 and +5 m."

  def error(:not_rectangular), do: "This wall does not have two vertical endpoints."
  def error(_reason), do: "The edit was rejected. The world has not changed."

  defp radio_position(params) do
    with {:ok, [x, y, z]} <- numbers(params, ~w(x y z)), do: {:ok, {x, y, z}}
  end

  defp numbers(params, keys) do
    values =
      Enum.map(keys, fn key ->
        case Map.get(params, key) do
          text when is_binary(text) and byte_size(text) <= 48 ->
            case Float.parse(text) do
              {value, ""} -> value
              _ -> nil
            end

          _ ->
            nil
        end
      end)

    if Enum.all?(values, &SceneEdit.in_range?/1),
      do: {:ok, values},
      else: {:error, :invalid_value}
  end
end
