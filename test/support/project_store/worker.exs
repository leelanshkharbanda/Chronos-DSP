alias Chronos.Project.{Error, Store}

case System.argv() do
  ["race", root, id, notes, ready, release] ->
    {:ok, store} = Store.open(root)
    {:ok, draft} = Store.open_project(store, id)
    {:ok, edited} = Store.edit(draft, draft.revision, %{notes: notes})

    waiting = %{
      store
      | before_write: fn
          :publish ->
            File.write!(ready, "ready")

            unless Enum.any?(1..250, fn _ ->
                     Process.sleep(20)
                     File.exists?(release)
                   end),
                   do: System.halt(41)

            :ok

          _ ->
            :ok
        end
    }

    case Store.save(waiting, edited) do
      {:ok, _} -> IO.puts("saved")
      {:error, %Error{code: :conflict}} -> IO.puts("conflict")
      other -> raise inspect(other)
    end

  ["interrupt", root, id] ->
    {:ok, store} = Store.open(root)
    {:ok, original} = Store.open_project(store, id)
    {:ok, draft} = Store.edit(original, original.revision, %{notes: "Not published"})
    {:ok, auto} = Store.autosave(store, draft)
    {:ok, later} = Store.edit(auto, auto.revision, %{notes: "Should not become visible"})

    interrupted = %{
      store
      | before_write: fn
          :publish -> System.halt(37)
          _ -> :ok
        end
    }

    Store.save(interrupted, later)
    raise "Expected VM to halt during save"

  ["read_loop", root, id, ready, final] ->
    {:ok, store} = Store.open(root)
    {:ok, %{revision: 1}} = Store.open_project(store, id)
    File.write!(ready, "ready")

    result =
      Enum.reduce_while(1..250, 1, fn _, previous ->
        {:ok, saved} = Store.open_project(store, id)
        true = saved.snapshot.notes == Integer.to_string(saved.revision)
        true = saved.revision >= previous

        if saved.snapshot.notes == final do
          {:halt, :done}
        else
          Process.sleep(2)
          {:cont, saved.revision}
        end
      end)

    :done = result
    IO.puts("read final revision")

  ["probe", root, id] ->
    {:ok, store} = Store.open(root)
    {:ok, list} = Store.list(store)
    entry = Enum.find(list, &(&1.id == id))
    {:ok, saved} = Store.open_project(store, id)
    IO.puts(Jason.encode!(%{entry: entry, saved_notes: saved.snapshot.notes}))
end
