# web_demo_nerves

Nerves firmware that runs in a web page, on
[unkernel](https://github.com/pithings/unkernel): Linux compiled to
WebAssembly, with an aarch64 emulator under the Nerves user space. Its page
side is [jsnerves](https://github.com/lawik/jsnerves).

It is a `mix nerves.new` project with these changes for the target:

* `unkernel` is the only target. Its system is
  [lawik/nerves_system_unkernel](https://github.com/lawik/nerves_system_unkernel),
  a fork of Steffen Deusch's
  [nerves_system_unkernel](https://github.com/SteffenDE/nerves_system_unkernel)
  with an I2C adapter. `mix deps.get` downloads its prebuilt artifact. The
  system needs Nerves 2.0 (`~> 2.0.0-pre.10` here).
* The BEAM is the aarch64 one with its JIT. `rel/vm.args.eex` starts it with
  `-mode interactive`: in embedded mode every module is loaded at startup
  and compiled by the JIT under emulation.
* The root file system is erofs with zstd, the application partition ext4
  on `/dev/wda3`.
* No networking: the page gives the machine no network, so instead of
  `nerves_pack` it only has the part of it that is not networking,
  `nerves_motd`.
* `config :nerves_runtime, fwup_timeout: 4_000`: the firmware status read
  when nerves_runtime's KV store first loads gets 4 s instead of 1 s. Only
  nerves_runtime's main branch passes that setting on (commit b53eaa9), so
  nerves_runtime comes from git until a release has it.
* `WebDemoNerves.Board`: the board's LEDs, buttons and sensors, with
  Circuits.GPIO and Circuits.I2C. The machine has a GPIO chip
  (`/dev/gpiochip0`, the system's gpio-sim chip, lines `GPIO0` to `GPIO27`)
  and a virtio I2C adapter (`/dev/i2c-0`), whose other side is the page.
  `config :web_demo_nerves, :gpio_lines` says which line is `LED_READY`,
  `LED_SLOT_A`, `LED_SLOT_B` and `BUTTON_1` to `BUTTON_3`. It lights the
  LED of the running slot and `LED_READY` once the system is up, logs
  button presses (interrupts on both edges), and
  `WebDemoNerves.Board.fps()` reads the page's frame rate from the FPS
  sensor at I2C address `0x10`.
* Snapshots and the buttons: the page starts the machine from a snapshot,
  and unkernel cannot take one while a program waits for a GPIO interrupt.
  `WebDemoNerves.Board.disarm()` closes the buttons (the tool that makes
  the snapshot calls it), and `SIGUSR2` to the Erlang VM, which the page
  sends after a restore, opens them again (`arm/0`).
* `WebDemoNerves.Update`: firmware updates without a network. The page
  writes a `.fw` file (a delta, made with fwup_delta) to `/tmp/update.fw`;
  `WebDemoNerves.Update.install()` hands it to fwup's `upgrade` task and
  reboots into the other slot, and `WebDemoNerves.Update.revert()` goes
  back. When it starts, the firmware writes which slot runs and the version
  in each to a mailbox on I2C (`0x51`), which is how the page knows what to
  offer.
* `WebDemoNerves.Validator`: automatic revert. New firmware runs on trial:
  the boot loader (the page's, see jsnerves) boots a slot that is not
  validated once, and goes back to the other slot the next time. The
  validator validates new firmware once every application of the release
  has started. Firmware that has not got there 20 s after the Erlang VM
  started is rebooted, and so reverted. It takes the place of the
  Nerves.Runtime startup guard, whose deadline is 15 minutes. Until it is
  validated the firmware tells the page how long it has left
  (`revert_in=14` in the mailbox). Firmware that hangs before the validator
  runs is rebooted by nerves_heart, which wants its initialization handshake
  within a minute (`HEART_INIT_TIMEOUT` in `rel/vm.args.eex`); the validator
  sends it when the firmware is valid.
* Versions to update between, each a tag: `v1.4.0` is in the page's disk
  image, and `v1.4.1` gives the ready LED a heartbeat.
* **This is `v1.4.2-broken`, which is broken on purpose**, for the page to
  offer as an update that goes wrong: its application waits for a sensor
  the board does not have and never finishes starting
  (`WebDemoNerves.Fault`). It is not validated, the validator reboots it
  after 20 s and the boot loader goes back to the firmware before it. It is
  a branch of its own (`broken`) and is not meant to be merged.

Everything else is the template: Toolshed and the MOTD in
`rootfs_overlay/etc/iex.exs` and RingLogger.

## Build and run

Erlang and Elixir are pinned in `mise.toml`. Nerves needs its archive (`mix
archive.install hex nerves_bootstrap`) and
[fwup](https://github.com/fwup-home/fwup). `mix firmware` needs `mkfs.erofs`
with zstd; where the host's has none (Ubuntu 24.04), put the system's
wrapper, which runs Debian's in Docker, first on PATH.

```sh
export MIX_TARGET=unkernel
mix deps.get
export PATH="$PWD/deps/nerves_system_unkernel/ci:$PATH"   # only without a mkfs.erofs that has zstd
mix firmware
```

The system brings Mix tasks that boot the firmware in Node.js (25 or later,
for WebAssembly JSPI):

```sh
mix nerves.unkernel.run                              # in this terminal; Ctrl-] quits
mix nerves.unkernel.check --expect 'iex\(1\)>'       # headless
```

For the page, jsnerves makes the directory to serve (the machine, the disk
image, its snapshot, and delta updates between the firmware files given):

```sh
../jsnerves/build_site.sh deps/nerves_system_unkernel ../jsnerves/site \
  _build/unkernel_dev/nerves/images/web_demo_nerves.fw
```

Serve `../jsnerves/site` and open `index.html`. The browser needs
WebAssembly JSPI: Chrome or Edge 137, Firefox 153, Safari 27, or later.
