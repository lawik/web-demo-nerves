defmodule WebDemoNerves.Update do
  @moduledoc """
  Firmware updates without a network: the page puts the update into
  `/tmp/update.fw`, and `install/0` applies it from there.

  The page writes the file through the system's guest agent (jsnerves'
  `board.sendUpdate()`). It is an ordinary fwup archive, usually a delta
  against the firmware that runs.

  `install/0` hands it to fwup's `upgrade` task, which writes the slot that is
  not running, and reboots into it. The new firmware is validated once its
  applications have started, and reverted if they have not after 20 s
  (`WebDemoNerves.Validator`); `revert/0` goes back to the slot that ran
  before.

  The page follows along through the board's mailbox
  (`WebDemoNerves.Board.tell/2`, register 1): `applying`, then `ok` or
  `failed`.
  """
  alias WebDemoNerves.Board

  @file_path "/tmp/update.fw"

  @doc """
  Apply the update the page left in `/tmp/update.fw` and reboot into it
  """
  @spec install() :: :ok | {:error, term()}
  def install() do
    Board.tell(1, "applying")

    with true <- File.exists?(@file_path) || {:error, :no_update},
         :ok <- fwup() do
      File.rm(@file_path)
      Board.tell(1, "ok")
      IO.puts("Updated. Rebooting into the new firmware...")
      Nerves.Runtime.reboot()
    else
      {:error, reason} = error ->
        File.rm(@file_path)
        Board.tell(1, "failed")
        IO.puts("Update failed: #{inspect(reason)}")
        error
    end
  end

  @doc """
  Go back to the firmware in the other slot, the one that ran before
  """
  @spec revert() :: :ok | {:error, term()}
  def revert() do
    IO.puts("Reverting to the previous firmware...")
    Nerves.Runtime.revert()
  end

  defp fwup() do
    device = Nerves.Runtime.KV.get("nerves_fw_devpath") || "/dev/wda"
    args = ["-a", "-d", device, "-t", "upgrade", "-i", @file_path]

    case System.cmd("fwup", args, stderr_to_stdout: true, into: IO.stream(:stdio, :line)) do
      {_, 0} -> :ok
      {_, status} -> {:error, {:fwup, status}}
    end
  end
end
