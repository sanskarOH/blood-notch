# Blood Notch

A Mac notch that shows your Claude Code sessions and lets you allow or deny their permission requests. It also shows and controls Spotify. Written in [Blood](https://github.com/anomalyco/blood) 0.0.26.

## Build and run

```sh
./build.sh
open build/Notch.app
```

Hover over the notch to open it. The Agents tab lists sessions (click one to open its Terminal tab, or right-click for more, including End session) the Music tab shows and controls Spotify, and the Today tab lists the meetings left today, each with a Join button, next to a focus timer and the battery. Right-click a meeting to copy its link, write to the organiser, open it in Calendar or take it off this list. Two minutes before a meeting the notch opens with a Join button, which also pauses Spotify. Drop files on the notch to keep them on the Shelf tab, and drag them out wherever you need them. The shelf remembers where a file is; it never copies, moves or deletes one. The open panel is glass, and its colours follow the window you are using.

Meetings come from the Calendar app, so a Google calendar shows up once its account is added there. Notch asks for the calendar only when you click "Show my meetings", and never changes it. All-day events are left out.

macOS asks before the app may control Terminal and Spotify, and for Screen Recording, which the window colours need. Without that the notch stays violet. To keep these permissions across rebuilds, create a code signing certificate called `Notch Local Signing` in Keychain Access; `build.sh` uses it when it is there.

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
- Events travel over a socket in `~/.blood-notch` that only your user can open. The one thing the app fetches is the current song's cover, from Spotify's own image host.
- Join opens only Google Meet, Zoom and Teams links.
- Dragging a file off the shelf always gives a copy or a link, so the original stays where it is.
- End session signals a process only if it is still your Claude Code on that session's terminal.
- For the window colours, macOS hands the app a 48 by 48 picture of the window in use when you switch, and about every ten seconds while you are active. One colour is kept; the picture is never saved.

## Code

| File | What it does |
|---|---|
| `board.blood` | Sessions, the request queue and alerts, with no I/O |
| `hook.blood` | The helper Claude Code runs |
| `mac.blood` | Terminal and Spotify |
| `shelf.blood` | The files on the shelf |
| `day.blood` | Meetings, countdowns and the battery |
| `main.blood` | The window and the event loop |
| `look.blood` | Everything that is drawn |
| `native.m` | What macOS does for the app: events, resting animations, window colours, the calendar |

The fonts, Hanken Grotesk and Geist Mono, are under the SIL Open Font License in `fonts/`.

Run `blood test` after a change.
