defmodule Chronos.Desktop.Windows do
  @moduledoc false

  # Both the Windows profile path and browser grant are passed as data.
  def run(action, args \\ []) do
    executable =
      Path.join(System.fetch_env!("SystemRoot"), "System32/WindowsPowerShell/v1.0/powershell.exe")

    helper = Application.app_dir(:chronos, "priv/windows/Platform.ps1")

    flags = [
      "-NoLogo",
      "-NoProfile",
      "-NonInteractive",
      "-ExecutionPolicy",
      "RemoteSigned",
      "-File"
    ]

    case System.cmd(executable, flags ++ [helper, action | args], stderr_to_stdout: true) do
      {output, 0} -> {:ok, output}
      _ -> :error
    end
  rescue
    _ -> :error
  end
end
