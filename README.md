# Blood Notch

A Mac notch that shows your Claude Code sessions and lets you allow or deny their permission requests. It also shows and controls Spotify. Written in [Blood](https://github.com/anomalyco/blood) 0.0.26.

## Build and run

You need macOS 15 or later (tested only on 26.4), Blood 0.0.26 and Apple's command line tools (`xcode-select --install`). It was made on a Mac with a camera notch.

```sh
./build.sh
open build/Notch.app
```

Hover over the notch to open it. The Agents tab lists sessions (click one to open its Terminal tab, or right-click for more, including End session) with the tokens each has used, the Music tab shows and controls Spotify, and the Today tab lists the meetings left today, each with a Join button, next to a focus timer and the battery. Right-click a meeting to copy its link, write to the organiser, open it in Calendar or take it off this list. Two minutes before a meeting the notch opens with a Join button, which also pauses Spotify. Drag files, links, text or images onto the notch to keep them on the Shelf tab, and drag them out into any app: a chat, a web page, an address bar. This works from Finder, from editors such as VS Code, and from apps that make the file only when it is dropped. The shelf remembers where a file is; it never moves or deletes yours. Things with no file of their own, such as an image from a page, are saved in `~/.blood-notch/dropped` until you take them off the shelf. The open panel is glass, and its colours follow the window you are using.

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
- A web page can put any words on a drag, so text from a browser is never treated as the path of a file on your Mac.
- Dragging a file off the shelf always gives a copy or a link, so the original stays where it is.
- Token counts come from the logs Claude Code keeps on your Mac. Only the numbers are used, and nothing is sent anywhere.
- End session signals a process only if it is still your Claude Code on that session's terminal.
- For the window colours, macOS hands the app a 48 by 48 picture of the window in use when you switch, and about every ten seconds while you are active. One colour is kept; the picture is never saved.

## Benchmarks

Everything that moves is drawn at 120 frames a second on a 120 Hz screen: opening, closing, changing tabs, menus. In a simulated test, opening started about 55 ms after the event that asks for it.

Measured on 30 December 2026 on an Apple M5 with 24 GB, macOS 26.4. The 15 agents are simulated: real hook calls, no real Claude sessions.

| State | CPU, % of one core | Memory |
|---|---|---|
| Closed, nothing running | 0.03 | 26 MB |
| Closed, meeting countdown showing | 0.20 | 71 MB |
| Closed, 15 agents working | 0.15 | 27 MB |
| Closed, all 15 also running tools | 1.7 | 75 MB |
| Agents tab open, 4 working | 8.5 | |
| Music tab open | 0.25 | 85 MB |
| Today tab open, 12 meetings | 0.19 | 84 MB |
| Shelf tab open, 12 files | 0.35 | 84 MB |

| Hook calls | Median | Slowest |
|---|---|---|
| One at a time | 4.8 ms | |
| 15 agents at once, 55 calls, none failed | 21.5 ms | 24 ms |

The Agents tab was measured again after its marks went from 24 to 60 frames a second.

What the work on speed changed, before the Today and Shelf tabs were added:

| | Before | After |
|---|---|---|
| CPU, closed with agents working | 18% | 0.02% |
| CPU, Agents tab open with 15 agents | 10.6% | 3.0% |
| Screen drawing by macOS, agents working | 43% | 17% |
| Hook call | 41 ms | 4 ms |

These are single samples of 3 to 8 seconds, so small differences mean little. macOS's own screen drawing is not in the first table: it depends on whatever else is on screen, and moved between 7% and 25% during the run.

## Contributing

[CLAUDE.md](CLAUDE.md) is the map of the code, for people and for AI agents: what each file does, how an event travels, and the rules that keep it safe. Run `./test.sh` after a change.

The fonts, Hanken Grotesk and Geist Mono, are under the SIL Open Font License in `resources/fonts/`.
