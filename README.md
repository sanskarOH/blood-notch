# Blood Notch

A Mac notch that shows your Claude Code sessions and lets you allow or deny their permission requests. It also shows and controls Spotify. Written in [Blood](https://github.com/anomalyco/blood) 0.0.26.

## Build and run

```sh
./build.sh
open build/Notch.app
```

Hover over the notch to see sessions, Spotify and Quit. Click a session to open its Terminal tab. macOS asks once each before the app may control Terminal and Spotify.

## Connect Claude Code

Merge this into `~/.claude/settings.json`, with the full path to your copy. Use the same entry for each of `SessionStart`, `UserPromptSubmit`, `PermissionRequest`, `PostToolUse`, `PostToolUseFailure`, `Stop`, `StopFailure` and `SessionEnd`.

```json
{
  "hooks": {
    "PermissionRequest": [
      { "hooks": [{ "type": "command", "command": "\"/path/to/Notch.app/Contents/MacOS/notch\" hook" }] }
    ]
  }
}
```

## Safety

- Nothing is approved without a click, and Allow ignores clicks for the first 0.6 seconds.
- If the app is closed, crashes or sends no clear answer, the helper prints nothing and Claude Code asks in Terminal as usual.
- Questions, plans and requests over 16,000 bytes can only be answered in Terminal.
- Events travel over a socket in `~/.blood-notch` that only your user can open. Nothing leaves the Mac.

## Code

| File | What it does |
|---|---|
| `board.blood` | Sessions, the request queue and alerts, with no I/O |
| `hook.blood` | The helper Claude Code runs |
| `mac.blood` | Terminal and Spotify |
| `main.blood` | The window and the event loop |

Run `blood test` after a change.
