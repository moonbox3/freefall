# Choosing a display on macOS

In Freefall's text field, enter `/display` to list the available displays.
The main display comes first when eligible. Each entry shows its size
in points. To choose the second listed screen, enter `/display 2`.
Switching works with the in-process native planners.

Enter `/display preview` for a local, one-time strip of display thumbnails.
Choose a thumbnail to move the capture target, or close the panel to leave
it unchanged. The strip expires after 20 seconds. Thumbnail generation
does not move the pointer or post input. It does not submit thumbnail
images to a model, recording, task history or file. Previews require
capture permission and exclusion of Freefall's own windows. An unavailable
thumbnail cannot be selected from the strip.

- Screen mode initially captures the pointer's display. Only an explicit
  selection switches to a different display. The selected display supplies
  full-size observations to the active session.
- Private mode only offers screens containing a visible window of the
  bound process. Each preview uses that process's capture filter and a
  second mask over its window rectangles. Switching does not expand the
  capture scope or bind to a new process with the same name.
- A selection revokes unposted proposals and pending approval, preserves
  the active task and waits for a fresh sample on the new display. A
  posted command, queued input or held button/key prevents a switch.
  Finish the action or stop it first. Never drag a held button across
  screens.
- If a display goes away, changes geometry or changes identity, reconnect
  before continuing on another screen. Refresh a stale list with `/display`.
  An expired selection never falls back to a different monitor.

## Verification

Run `app/scripts/test.sh --filter 'DisplayControlTests|displaySelectionRevokes|MaskTests'`.
The tests use synthetic geometry and imagery. For hardware verification,
use two displays with different scale factors and a test app. Move the test
window to the second display, switch while a proposal is pending, and verify
that its old confirmation has no effect. Repeat in Private mode with another
app covering the test window and check that no unrelated pixels appear.
Disconnect the chosen monitor during a task and verify that work pauses.
