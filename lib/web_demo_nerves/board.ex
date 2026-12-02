defmodule WebDemoNerves.Board do
  @moduledoc """
  The board's LEDs, buttons and sensors.

  The machine has a GPIO chip (the system's virtual board, a gpio-sim chip)
  and a virtio I2C adapter. Linux makes them `/dev/gpiochip0` and
  `/dev/i2c-0`, and the page on the other side shows the LEDs, presses the
  buttons and answers for the sensors.

  GPIO lines, by the names this board gives them. The chip calls its lines
  `GPIO0` to `GPIO27`; `config :web_demo_nerves, :gpio_lines` says which is
  which:

  * `LED_SLOT_A`, `LED_SLOT_B` - outputs, on for the firmware slot that runs
  * `LED_READY` - output, a heartbeat while the system is up (this
    application runs): two short beats, then a rest
  * `BUTTON_1`, `BUTTON_2`, `BUTTON_3` - inputs, 1 while pressed; presses
    are logged for now

  The power LED is not a GPIO: the page lights it while the machine runs.

  The page starts the machine from a snapshot, and unkernel cannot take one
  while a program waits for a GPIO interrupt. So the buttons can be let go
  and taken up again: `disarm/0` closes them (the tool that makes the
  snapshot calls it first), and `arm/0` opens them and watches for edges.
  A restored machine is armed by the page, which sends the Erlang VM
  `SIGUSR2` (`killall -USR2 beam.smp`); a machine that boots arms itself.

  I2C sensors on `i2c-0`:

  * `0x10` - the frames per second the page renders: register 0 is an ID
    (`0x46`), registers 1-2 the rate in hundredths, big-endian. See `fps/0`.
  * `0x51` - a mailbox the page reads: the firmware writes what it runs there
    when it starts, and how an update goes. See `tell/2`.
  """
  use GenServer
  require Logger

  @slot_leds %{"a" => "LED_SLOT_A", "b" => "LED_SLOT_B"}
  @ready_led "LED_READY"
  # the heartbeat: on and off times in ms, repeated
  @heartbeat [{1, 110}, {0, 130}, {1, 110}, {0, 1150}]
  @buttons ["BUTTON_1", "BUTTON_2", "BUTTON_3"]

  @i2c_bus "i2c-0"
  @fps_address 0x10
  @fps_id 0x46
  @mailbox_address 0x51

  @doc false
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Read the FPS sensor: the frames per second the page renders
  """
  @spec fps() :: {:ok, float()} | {:error, term()}
  def fps() do
    with {:ok, bus} <- Circuits.I2C.open(@i2c_bus) do
      result = Circuits.I2C.write_read(bus, @fps_address, <<0>>, 3)
      Circuits.I2C.close(bus)

      case result do
        {:ok, <<@fps_id, centi::16>>} -> {:ok, centi / 100}
        {:ok, other} -> {:error, {:unexpected, other}}
        error -> error
      end
    end
  end

  @doc """
  Watch the buttons for presses (interrupts on both edges)
  """
  @spec arm() :: :ok
  def arm(), do: GenServer.call(__MODULE__, :arm)

  @doc """
  Let go of the buttons, so that nothing waits for a GPIO interrupt
  """
  @spec disarm() :: :ok
  def disarm(), do: GenServer.call(__MODULE__, :disarm)

  @doc """
  Tell the page something: a line of text in one of the mailbox's registers

  Register 0 is what runs (`report/0`), register 1 how an update goes
  (`WebDemoNerves.Update`). Nobody listening is fine.
  """
  @spec tell(0..255, String.t()) :: :ok | {:error, term()}
  def tell(register, text) do
    with {:ok, bus} <- Circuits.I2C.open(@i2c_bus) do
      result = Circuits.I2C.write(bus, @mailbox_address, <<register, text::binary>>)
      Circuits.I2C.close(bus)
      result
    end
  end

  @doc """
  Tell the page which firmware slot runs, which version each slot holds and
  whether the running firmware is validated (fwup refuses to upgrade one that
  is not): `active=a a=1.2.2 b=1.2.3 valid=1`. Firmware that is not validated
  also says how many seconds it has left before it is reverted
  (`WebDemoNerves.Validator`): `active=b a=1.2.2 b=1.2.3 valid=0 revert_in=14`
  """
  @spec report() :: :ok | {:error, term()}
  def report() do
    kv = Nerves.Runtime.KV.get_all()

    tell(
      0,
      "active=#{kv["nerves_fw_active"]} a=#{kv["a.nerves_fw_version"]} b=#{kv["b.nerves_fw_version"]}" <>
        " valid=#{if Nerves.Runtime.firmware_valid?(), do: 1, else: 0}" <>
        case WebDemoNerves.Validator.seconds_left() do
          nil -> ""
          seconds -> " revert_in=#{seconds}"
        end
    )
  end

  @impl GenServer
  def init(_opts) do
    # So that terminate/2 turns the ready LED off when the system stops
    Process.flag(:trap_exit, true)

    active = Nerves.Runtime.KV.get("nerves_fw_active")

    leds =
      for {slot, name} <- @slot_leds, into: %{} do
        {name, output(name, if(slot == active, do: 1, else: 0))}
      end

    # SIGUSR2 arms the buttons (see the module documentation)
    :os.set_signal(:sigusr2, :handle)
    :ok = :gen_event.add_handler(:erl_signal_server, WebDemoNerves.Board.Signal, self())

    {:ok, %{leds: leds, ready: nil, buttons: arm_buttons()}, {:continue, :ready}}
  end

  @impl GenServer
  def handle_continue(:ready, state) do
    send(self(), :report)
    send(self(), {:heartbeat, 0})
    {:noreply, %{state | ready: output(@ready_led, 1)}}
  end

  @impl GenServer
  def handle_call(:arm, _from, state), do: {:reply, :ok, arm(state)}

  def handle_call(:disarm, _from, state) do
    Enum.each(state.buttons, &Circuits.GPIO.close/1)
    {:reply, :ok, %{state | buttons: []}}
  end

  @impl GenServer
  def handle_info(:sigusr2, state), do: {:noreply, arm(state)}

  def handle_info({:circuits_gpio, %{ref: name, value: value}}, state) do
    Logger.info("#{name} #{if value == 1, do: "pressed", else: "released"}")
    {:noreply, state}
  end

  # Say what runs, and every second until it is validated: new firmware is
  # validated once everything has started, or reverted (the validator)
  # (and until the page has heard it: nothing answers at the mailbox's
  # address while no page is there)
  def handle_info(:report, state) do
    told = report()

    if told != :ok or not Nerves.Runtime.firmware_valid?() do
      Process.send_after(self(), :report, 1_000)
    end

    {:noreply, state}
  end

  def handle_info({:heartbeat, step}, %{ready: ready} = state) do
    {level, ms} = Enum.at(@heartbeat, step)
    if ready, do: Circuits.GPIO.write(ready, level)
    Process.send_after(self(), {:heartbeat, rem(step + 1, length(@heartbeat))}, ms)
    {:noreply, state}
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl GenServer
  def terminate(_reason, %{ready: ready}) do
    if ready, do: Circuits.GPIO.write(ready, 0)
  end

  defp arm(%{buttons: []} = state), do: %{state | buttons: arm_buttons()}
  defp arm(state), do: state

  defp arm_buttons(), do: for(name <- @buttons, gpio = input(name), do: gpio)

  # the chip's name for one of the board's lines
  defp line(name) do
    Map.get(Application.get_env(:web_demo_nerves, :gpio_lines, %{}), name, name)
  end

  defp output(name, value) do
    case Circuits.GPIO.open(line(name), :output, initial_value: value) do
      {:ok, gpio} ->
        gpio

      {:error, reason} ->
        Logger.warning("#{name}: #{inspect(reason)}")
        nil
    end
  end

  defp input(name) do
    with {:ok, gpio} <- Circuits.GPIO.open(line(name), :input, pull_mode: :pulldown),
         {:ok, _ref} <- Circuits.GPIO.subscribe(gpio, tag: name, trigger: :both) do
      gpio
    else
      {:error, reason} ->
        Logger.warning("#{name}: #{inspect(reason)}")
        nil
    end
  end
end
