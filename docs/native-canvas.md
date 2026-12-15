# Drawing and cursor controls on macOS

Type commands into the Freefall text field with a connected session and the overlay visible. These shortcuts are handled locally. They do not send the text to the planner or post mouse or keyboard input. As with other overlay content, marks may be visible to the model when overlay sharing is enabled.

Coordinates use pixels in the current captured image. The upper-left corner is (0, 0). For Private capture this is the top-left of the app crop, which may differ from the display's origin. The overlay clips shapes and labels to the supplied window mask. Changing the capture geometry clears the board to avoid placing old marks over a different window.

## Draw

| Command | Result |
| --- | --- |
| `/ink line 20 50 180 50` | Line between two points |
| `/ink arrow 180 50 20 30` | Arrow pointing to the second point |
| `/ink stroke 10 50 40 60 95 35 160 80` | Path through two to 256 points |
| `/ink box 30 40 100 50` | Rectangle using x, y, width and height |
| `/ink fill 30 40 100 50` | Translucent filled rectangle |
| `/ink ellipse 30 40 100 50` | Ellipse inside the same bounds |
| `/ink arc 150 150 60 0 270` | Arc using center, radius, start and clockwise sweep in degrees |
| `/ink text 120 50 Search here` | One-line caption near a point |

Use `/ink color blue` or `/ink width 4` to style subsequent marks. Colors are orange, blue, red, green and yellow. Widths range from 1 to 24 display points. The board holds up to 128 marks. Each new mark becomes selected.

## Edit

- `/ink select 1` selects the first remaining mark. `/ink select 100 50` chooses the topmost mark whose bounding box covers that point.
- `/ink move 12 -8` shifts the selection right and up in captured pixels. `/ink scale 1.25` expands its geometry around its center. Positions outside the frame are rejected.
- `/ink duplicate` creates a selected copy at the same position. Follow with a move to separate it. `/ink erase` removes the selection.
- `/ink clear`, `/ink undo` and `/ink redo` edit the current board. Up to 32 edits are retained in memory. Escape clears all marks, including undo history.

Native Guide can request the drawing primitives as `ink` lines. They are validated against the source frame, fade after six seconds, and cannot edit your board. Guide batches cannot mix drawing lines with other commands.

## Cursor

Use `/cursor ring` for an outlined target or `/cursor drop` for the companion. `/cursor calm`, `/cursor quick` and `/cursor instant` adjust the next approach. The Speed slider chooses the same three levels. Quick motion takes 80–340 ms according to distance. Very short moves and Reduce Motion skip the flight. A replacement flight or a session interruption cancels the old landing callback. The overlay cannot override input mode or grant click authority.

During streamed commands a dotted blue ring can mark a proposed target. This is a visual preview only. It goes away at readiness, cancellation, a scope change or timeout. A preview never dispatches an action or interrupts a flight.
