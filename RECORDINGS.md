# Local task recordings

In the connected Mac app, type `/record next` in the request field. The menu bar
shows **Armed** until the next task starts and **Recording** while its frames are
being saved. Consent covers one task. It resets when the task finishes, you stop,
or the session changes. The app handles these commands locally.

| Command | Effect |
| --- | --- |
| `/record next` | Record the next task's video, with no audio. |
| `/record start` | Begin with the active task's next frame, or arm the next task when idle. |
| `/record next mic split=120 tail=3 days=2` | Include existing mic audio, split at two minutes, keep recording for up to three seconds after success, and expire each clip after two days. |
| `/record stop` | Stop and finalize the clip or disarm the recorder. |
| `/record status` | Show state, clip count and the latest clip's ID prefix. |
| `/record play` | Play the latest completed clip in QuickTime Player. |
| `/record play ID` | Play a specific completed clip. |
| `/record folder` | Open the local recording directory in Finder. |
| `/record delete ID` | Permanently remove one matching clip. |

Use the identifier in the filename without `.mov`, or a unique prefix of at
least eight characters. Each rotated clip has its own identifier. Playback and
deletion operate on completed, app-marked movies only. Finalization can take a
moment after stopping.

## Scope and storage

- The recorder uses the same frames as the running session. In Private mode
  it receives only masked frames. In whole-screen mode the entire shared
  display can appear. Check the capture mode before arming.
- `mic` is optional and applies to the active task and its requested tail. It
  includes only audio chunks the app already receives from its microphone.
  It never starts the microphone or records system audio. It excludes audio
  before the first frame, including a spoken request made before the task
  starts. It can include bystanders while Live is on.
- The app saves variable-frame-rate H.264 QuickTime movies under
  `~/Library/Application Support/Freefall/Recordings`. They are local files
  with user-only permissions, not encrypted by Freefall. The recorder does
  not upload them. App history and cloud provider settings are independent.
- `split` defaults to 300 seconds and accepts 1–3600. A new segment also
  starts when the display or image dimensions change. `tail` defaults to 0
  and accepts 0–30 seconds. Stop, disconnection or another active task ends
  the tail immediately. `days` defaults to 7 and accepts 1–365.
- Expired files are removed when Freefall initializes the library, arms a
  recording or accesses saved movies. While the app is closed they remain
  on disk. Only marked, owned regular files are eligible. Moving a file or
  stripping its extended attributes can take it out of managed retention.
- Capture and audio queues are bounded. Under load the recorder can drop
  samples. A task with no delivered frame produces no movie. A crash can
  leave an incomplete `.partial.mov` pending expiry.
