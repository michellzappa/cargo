# Haptics

Cargo follows the factory
[haptics standard](https://github.com/michellzappa/factory/blob/main/standards/haptics.md).
`Packages/CargoRemoteKit/Sources/CargoRemoteKit/CargoHaptics.swift` is the
vocabulary file. It is the only file that calls a platform haptic API. Screens
play a haptic by name with a `CargoHapticPulse` and `.cargoHaptics(_:)`.
`node Vendor/factory/haptics.mjs --check` runs in `scripts/verify`.

Only iPhone plays haptics. Apple TV and the Mac have none, so the modifier does
nothing there.

| Haptic | iPhone feel | Moment |
|---|---|---|
| `tick` | selection | Discover: change scope, kind, source or a filter, and the Posters or List button. |
| `on` | soft impact | Mark Watched. Undo from a toast (the undo of a removal plays `on`). |
| `off` | solid impact | Mark Unwatched. |
| `tap` | light impact | Remote bar and remote sheet: play, pause, skip and the other transport buttons. |

Plays nothing, on purpose: the Sort by menu and the View menu (system menus
play their own haptic), tabs, sheets and navigation.
