# Confirmation presentation audit (430)

The track library is the only collection with swipe-to-delete in the 429 baseline.
Its inline confirmation is a **row interaction**, not a modal. The similarly
named commands in a track's detail screen and the navigation screen are menu
commands, not list rows.

| Scope | Confirmation | Target/data retained |
|---|---|---|
| Track detail → Manage | Delete the recorded track, one saved waypoint, or the endpoint map | Native alert captures the URL, archive UUID or UUID/slot the user chose. Changing selection does not redirect it. Current/finishing archives are protected. |
| Navigation → checkpoint/return menu | Delete the legacy return endpoint or the current checkpoint | Native alert with explicit Cancel and destructive roles. The checkpoint confirmation still explains that archived maps are kept. |
| Settings → Diagnostics | Clear all diagnostic logs | Native alert with explicit Cancel and destructive roles. Logs, not recorded tracks, are cleared. |

Pre-existing recording-error, edit-error, rename and manual-alignment alerts
stay native SwiftUI alerts. No anchored confirmation popover or arrow is needed
for these operations. This intentionally does **not** replace the native share
sheet, configuration menus, permission dialogs, or the history destination,
chart and media sheets. Alert titles, messages and actions reuse the existing
English and Simplified Chinese translations.

For native acceptance, open Diagnostics and tap `diagnostics.clear.open`.
The clear/cancel buttons must be in an alert, not an action sheet or popover;
Cancel must close it without clearing logs. Inspect its centered placement in
the active app window in compact and regular size classes. Also check the
per-waypoint destructive action under the actual track's Manage menu and
verify it does not remove adjacent waypoints. A source scan or Swift syntax
check alone does not establish appearance on a device.

Apple documents the adaptive popover behavior of
[`confirmationDialog`](https://developer.apple.com/documentation/swiftui/view/confirmationdialog(_:ispresented:titlevisibility:actions:))
and the data-bound
[`alert`](https://developer.apple.com/documentation/swiftui/view/alert(_:ispresented:presenting:actions:))
used for the detail commands.
