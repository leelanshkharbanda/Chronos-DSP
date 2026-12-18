[expected] = System.argv()
root = to_string(:code.root_dir())
release = to_string(:erlang.system_info(:otp_release))
version = root |> Path.join("releases/#{release}/OTP_VERSION") |> File.read!() |> String.trim()

unless match?({:win32, _}, :os.type()) and :erlang.system_info(:wordsize) == 8 and
         version == expected do
  IO.puts(:stderr, "Use the pinned Windows x64 OTP build (#{expected}).")
  System.halt(1)
end
