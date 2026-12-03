import Config

# Start nerves_runtime before the other applications.
config :nerves, application_sort: [init: [:nerves_runtime]]

# The board (WebDemoNerves.Board). The system's virtual board names its GPIO
# lines GPIO0 to GPIO27, like a Raspberry Pi; these are the ones the demo's
# LEDs and buttons are on. The page (jsnerves' nerves-vm.js) has the same
# table.
config :web_demo_nerves, :gpio_lines, %{
  "LED_READY" => "GPIO17",
  "LED_SLOT_A" => "GPIO22",
  "LED_SLOT_B" => "GPIO23",
  "BUTTON_1" => "GPIO5",
  "BUTTON_2" => "GPIO6",
  "BUTTON_3" => "GPIO13"
}

# New firmware is validated by WebDemoNerves.Validator, in place of the
# Nerves.Runtime startup guard: it gives firmware 20 s to start everything,
# where the guard gives it 15 minutes, and reboots it if it has not. The
# boot loader then goes back to the previous firmware.
config :nerves_runtime, startup_guard_enabled: false

# Give the firmware status read when Nerves.Runtime.KV first loads 4 s instead
# of 1 s: fwup starts slowly on the emulated CPU while the system boots.
# Callers of the KV wait at most 5 s for it, so keep it below that.
config :nerves_runtime, fwup_timeout: 4_000

# Erlinit can be configured without a rootfs_overlay. See
# https://github.com/nerves-project/erlinit/ for more information on
# configuring erlinit.

# Advance the system clock on devices without a real-time clock.
config :nerves, :erlinit, update_clock: true

# Default to not starting so that the console logger isn't started. See
# runtime.exs for logger configuration.
config :logger, :default_handler, false

# Import target specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
# Uncomment to use target specific configurations

# import_config "#{Mix.target()}.exs"
