# Native task workspace on macOS

Use the Freefall menu-bar text field with a connected native planner. The
commands below belong to the app. A model response cannot invoke them.
History's replay button refuses slash commands.

## Queue and run a task

1. Type `/queue Search for Jev and open the second result`. Freefall stores
   the request locally and selects the new task. It does not start input.
2. Optionally use `/note Look for the blue button`, `/attach` or `/snapshot`.
   Type `/context` to review the selected task.
3. Type `/run` to send the selected request and text context. Use
   `/run-image` instead to send the saved image too. Either command waits
   for a fresh screen observation before planning.
4. Type `/next` to run the oldest queued task when idle. Each launch is
   explicit. Reopening the app never starts queued work automatically.

Use `/tasks` for IDs in the current scope, `/select ID` to change the
selection, or `/run ID` to run a specific queued task. `/discard` dismisses
the selected queued task and removes its local context. The title remains in
History. Up to 100 tasks may wait across all scopes.

## Redirect, reconcile and resume

- `/steer use the third result instead` stops the active plan and sends the
  updated intent, recent receipts and selected task context. It does not
  grant approval for any pending action.
- `/resume ID` continues a stopped or interrupted task. `/resume-image ID`
  includes its saved reference image. Without an ID, Freefall uses the
  selected task, or the latest interrupted task if none is selected.
- If a command was started without a known result, Freefall refuses
  continuation. Check the actual application first. Select the task,
  inspect `/context` and type `/resolve applied` if the effect happened,
  or `/resolve skipped` if it did not. Repeat for each unresolved action.
  If you cannot tell, leave it unresolved. Resolution records your judgment
  and does not execute anything. Then explicitly request continuation.

A continuation starts a new attempt with a parent ID and higher revision.
The parent retains its execution log. Its user notes, files and reference
image move to the successor. Recent receipts describe up to 32 action verbs
and outcomes. The app never includes exact previous command arguments,
approval grants or coordinates in those receipts. A receipt confirms input
delivery only. The planner still has to check the screen.

## What is stored and shared

- `/note TEXT` appends a task-specific note. `/attach` opens a local file
  picker for a UTF-8 text snapshot up to 4 KiB. Choosing another file with
  the same basename replaces the earlier copy. There are up to eight files
  and 32 notes per task, with a combined 5,632-byte text budget. No file
  path or ongoing access to the original file is retained.
- `/snapshot` saves a re-encoded copy of the latest shared JPEG, including
  the existing window mask in Private mode. This stores at most one 64 KiB
  reference per task, without original image metadata. Review with
  `/context`. Only a typed `/run-image` or `/resume-image` requests its
  use by the model. Both image commands require a selected task or an
  explicit ID. Normal live capture remains independent.
- `/clear-context` removes the selected task's notes, text files and image.
  It does not remove its history, receipts or requests already sent.
- `/remember TEXT` replaces a scoped text memo up to 1,024 bytes. Inspect
  with `/memory` or clear with `/forget`. It is included in the next
  explicit native queue launch, redirect or continuation in that scope.
- Context sent to the provider is capped at 8,192 UTF-8 bytes including
  receipts and JSON framing. If it is too large, shorten the memo or clear
  task context and attach a smaller file. The app rejects an oversized
  request rather than silently sending a partial document.

Task data is local, unencrypted JSON in
`~/Library/Application Support/Freefall/history.json` and
`~/Library/Application Support/Freefall/task-memory.json`. History retains
the 200 most recent closed records plus pending and unresolved work. Scope
matching uses the brain URL, configured and negotiated model identity, input
mode and capture target. It is not a provider account authentication check.
Do not attach secrets. Text you include in a task title, notes, files or a
memo may go to the selected model when you run or continue the task.
