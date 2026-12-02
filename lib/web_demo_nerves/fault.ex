defmodule WebDemoNerves.Fault do
  @moduledoc """
  What is wrong with this version. It is broken on purpose, to show what
  happens to firmware that does not come up.

  The application waits here, while it starts, for a pressure sensor at I2C
  address `0x77`. The board has none, so the application never finishes
  starting: there is no IEx prompt, the firmware is not validated, and
  `WebDemoNerves.Validator` reboots it when its 20 s are over. The boot
  loader then goes back to the firmware that ran before.
  """
  use GenServer

  @i2c_bus "i2c-0"
  @address 0x77

  @doc false
  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @impl GenServer
  def init(_opts) do
    version = Application.spec(:web_demo_nerves, :vsn)

    IO.puts(
      "\nweb_demo_nerves #{version}: starting, once the pressure sensor at I2C 0x77 answers"
    )

    wait()
  end

  # a supervisor's child that does not return from init/1 holds up the
  # supervisor, and with it the application
  defp wait() do
    case read() do
      {:ok, _id} ->
        {:ok, nil}

      {:error, reason} ->
        IO.puts("no pressure sensor at 0x77 (#{inspect(reason)}), trying again")
        Process.sleep(3_000)
        wait()
    end
  end

  defp read() do
    with {:ok, bus} <- Circuits.I2C.open(@i2c_bus) do
      result = Circuits.I2C.write_read(bus, @address, <<0xD0>>, 1)
      Circuits.I2C.close(bus)
      result
    end
  end
end
