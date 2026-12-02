defmodule WebDemoNerves.Validator do
  @moduledoc """
  Validates new firmware, and gives up on firmware that does not get there.

  After an update the boot loader starts the new slot on trial: fwup leaves
  `upgrade_available=1` in the Nerves KV, and the boot loader boots such a
  slot once. If it boots it a second time without
  `Nerves.Runtime.validate_firmware/0` having run in between, it goes back
  to the slot that ran before.

  So new firmware has to do two things, and this does both:

  * Say that it is good. It is once every application of the release has
    started, which is checked four times a second. Then the firmware is
    validated.
  * Not stay up if it is not. Firmware that is not validated 20 s after the
    Erlang VM started is rebooted, and with that reverted. (It gets at
    least 10 s from when this process starts, for a machine slow enough to
    spend the 20 s on getting here.)

  It takes the place of `Nerves.Runtime.StartupGuard`, which does the same
  with a deadline of 15 minutes.

  Firmware that hangs before this process runs is nerves_heart's: it wants
  an initialization handshake within `HEART_INIT_TIMEOUT` seconds
  (`rel/vm.args.eex`) and reboots without one. The handshake is sent from
  here, when the firmware is valid. Firmware whose Erlang VM exits is
  erlinit's, which reboots.

  This is the first child of the application's supervisor, so that it runs
  whatever the children after it do.
  """
  use GenServer, restart: :transient
  require Logger

  alias Nerves.Runtime.Heart

  # all in ms
  @deadline 20_000
  @at_least 10_000
  @check_every 250

  @doc false
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  The seconds the running firmware has left to be validated, `nil` when
  nothing is waiting for that
  """
  @spec seconds_left() :: non_neg_integer() | nil
  def seconds_left() do
    case :persistent_term.get(__MODULE__, nil) do
      nil -> nil
      deadline -> max(0, ceil((deadline - now()) / 1000))
    end
  end

  @impl GenServer
  def init(_opts) do
    if Nerves.Runtime.firmware_valid?() do
      Heart.init_complete()
      :ignore
    else
      {uptime, _} = :erlang.statistics(:wall_clock)
      left = max(@deadline - uptime, @at_least)
      :persistent_term.put(__MODULE__, now() + left)
      Logger.info("New firmware: #{ceil(left / 1000)} s to start everything and be validated")
      Process.send_after(self(), :give_up, left)
      send(self(), :check)
      {:ok, expected_applications()}
    end
  end

  @impl GenServer
  def handle_info(:check, expected) do
    case expected -- for({app, _, _} <- Application.started_applications(), do: app) do
      [] ->
        :ok = Nerves.Runtime.validate_firmware()
        Heart.init_complete()
        :persistent_term.erase(__MODULE__)
        Logger.info("Firmware validated: every application has started")
        {:stop, :normal, expected}

      _waiting ->
        Process.send_after(self(), :check, @check_every)
        {:noreply, expected}
    end
  end

  def handle_info(:give_up, expected) do
    waiting = expected -- for({app, _, _} <- Application.started_applications(), do: app)

    message =
      "Firmware not validated: #{inspect(waiting)} did not start in time. " <>
        "Rebooting, and the boot loader goes back to the previous firmware."

    Logger.error(message)
    # the console too: the log is in memory, and that is about to go
    IO.puts("\n" <> message)

    # Not Nerves.Runtime.reboot/0, which stops the applications first: one of
    # them is still starting
    Heart.guarded_immediate_reboot()
    {:noreply, expected}
  end

  # What the release starts, from its boot script
  defp expected_applications() do
    case Nerves.Runtime.get_expected_started_apps() do
      {:ok, apps} -> apps
      :error -> [:web_demo_nerves]
    end
  end

  defp now(), do: System.monotonic_time(:millisecond)
end
