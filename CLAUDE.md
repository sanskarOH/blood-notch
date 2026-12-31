# Blood Notch: a map of the code

A Mac app that lives in the camera notch. It shows Claude Code sessions, answers their permission requests, controls what is playing, lists today's meetings and keeps a shelf of dragged files. The logic and drawing are in [Blood](https://github.com/anomalyco/blood) 0.0.26, and the parts only macOS can do are in Objective-C. For what it does for a user, see [README.md](README.md).

## Commands

```sh
./test.sh                  # everything: types, Blood tests, native checks
./build.sh                 # makes and signs build/Notch.app
./release.sh               # tests, builds, packs build/Notch-<version>.dmg; publishes nothing
open build/Notch.app       # a second copy exits at once, so quit the first
blood check                # types only
blood test -k "countdowns" # tests whose name contains this
blood guide list           # the language manual, by topic
```

`build.sh` signs with a certificate called `Notch Local Signing` if there is one, and macOS may then ask for the keychain password. Without it the app is signed ad hoc, and macOS forgets its permissions at each rebuild.

## One program, three jobs

`src/main.blood` picks one by the first argument.

| Command | Started by | Lifetime |
|---|---|---|
| `notch` | You | The app itself |
| `notch hook` | Claude Code, for each hook event | Milliseconds, or until you answer a request |
| `notch spotify` | The app, when Spotify changes | Reads the track once and exits |

## Layout

Four layers. `core` uses none of the others. `system` uses `core`. `app` and `ui` share the namespace `notch` and use both.

```
src/
  main.blood             picks one of the three jobs
  core/                  rules only: no files, no processes, no drawing
    board.blood          sessions, the request queue, alerts; Event, the message format
    day.blood            reads the day report: meetings, overlaps, countdowns, battery
    shelf.blood          shelf entries: adding, names, symbols
    settings.blood       every setting, its allowed values and how it is saved
  system/                everything outside the program
    paths.blood          the files in ~/.blood-notch
    native.blood         the functions in native/, as Blood sees them
    process.blood        starts a program without waiting for it
    hook.blood           `notch hook`: reads the event, sends it, prints the answer
    playing.blood        Track: what any app is playing, and the buttons other apps accept
    spotify.blood        reads and controls Spotify, fetches the cover
    picture.blood        reads the cover bitmap and finds its colour
    terminal.blood       brings a Terminal tab or a folder forward
  app/                   the running app
    state.blood          State, and what follows from it: which View is showing
    layout.blood         sizes, the window (`shell`), what the system animates
    update.blood         Msg, and `on`: what each click does
    inbox.blood          the socket: reads events, sends answers, drops dead sessions
    storage.blood        saves the shelf, settings and removed meetings, loads the cover
    run.blood            startup and the loop
  ui/                    drawing: reads State, never changes it
    theme.blood          colours, sizes, fonts, motion
    parts.blood          text, buttons, sliders, menus, status marks
    frame.blood          the body, the strip beside the camera, which screen is inside
    notices.blood        alert, meeting about to start, permission request
    agents_tab.blood  music_tab.blood  today_tab.blood  shelf_tab.blood  settings_tab.blood
native/                  Objective-C, one file per feature
  notch.h                all shared and exported functions
  events.m               Spotify and app-switch events; `notch_tell` sends them to the app
  window.m               finds the window, checks the pointer, sets the drawing speed
  lights.m               lights that keep moving while the app sleeps
  colour.m               the colour of the window in use
  calendar.m             meetings and battery; which links may open
  shelf.m                drops onto the notch, drags off it, saved copies
  usage.m                adds up tokens from Claude Code's logs
  media.m                what any app is playing, from the helper; its buttons
  helper/nowplaying.m    built on its own as Resources/playing.dylib and run in perl (see below)
  connect.m              adds Notch to Claude Code's settings and takes it out; opening at login
  session.m              ends a session, finds a terminal, copies text
  tests/native_tests.m   checks for calendar.m, shelf.m, usage.m, connect.m, media.m and the helper
resources/               Info.plist, the icon, the fonts, and dmg/: the disk image's background and its drawing code
docs/                    README pictures, all of made-up data
.github/                 issue forms, and the tests that run on each push
```

Tests sit beside the code, in the same file or in `*_tests.blood`. A function is called by its short name inside its namespace and by its full name elsewhere, such as `notch.board.clip`. There are no imports.

## How an event travels

Everything that happens outside reaches the app one way: a line of JSON on the socket `~/.blood-notch/notch.sock`, read by `State.read` in `inbox.blood`. Its shape is `Event` in `board.blood`.

| `kind` | Sent by | `detail` |
|---|---|---|
| A Claude Code hook name, such as `Stop` | `hook.blood` | The prompt or what the tool would do |
| `spotify` | `notch spotify` | 12 lines, read by `parse_track` |
| `playing` | `media.m` | 11 lines, read by `notch.playing.parse`; the last two are shuffle and repeat, empty when the app does not offer them. Empty when nothing plays |
| `day` | `calendar.m` | Access, battery, then a tab-separated meeting per line, read by `day.parse` |
| `colour` | `colour.m` | Red, green, blue on three lines |
| `usage` | `usage.m` | Session, then input, cache write, cache read and output tokens, one a line |
| `drag` | `shelf.m` | `in`, `out` or `done` |
| `drop` | `shelf.m` | Shelf entries, one a line |

A permission request, from start to finish:

1. Claude Code runs `notch hook` and writes the event to its input.
2. `hook.parse` turns it into an `Event`. `hook.send` sends it and waits.
3. `Board.apply` queues the request. Its `id` is the connection.
4. `State.view` now gives `.Request`, so the notch opens and `draw_request` shows it.
5. A click sends `.Allow` or `.Deny` to `on`, and `State.answer` writes the word back.
6. The helper prints the decision for Claude Code and exits. If the connection closes first, the request goes away.

## The loop

In `run.blood`, `r.next` waits for an event, runs `on` for each message, then calls `shell` (the window) and `draw` (its contents). The steps after it follow the pointer, check meetings and the focus timer, resize, and hand animation to the system. The app sleeps in between. Few things wake it on a timer: every 8 ms while something moves, every 100 ms while the pointer holds the panel open, once a second while something is open, every 5 seconds while there are sessions or a countdown, and a look at the front window's colour every 10 seconds while you are at the keyboard (`events.m`). Avoid adding more.

`State.view` is the one place that decides what is showing. In order: a request, a meeting about to start, the panel, an alert, nothing.

## On disk

All in `~/.blood-notch`, which only the user can open (mode 0700, the socket 0600). The one file changed outside it is `~/.claude/settings.json`, and only by the Connect and Disconnect buttons.

| File | What |
|---|---|
| `notch.sock` | The socket |
| `shelf` | One entry a line: a path (folders end in `/`), a web address, or `text:` with `%` as `%25` and line breaks as `%0A` |
| `settings` | One `key=value` a line. Unknown lines are skipped. No file means the defaults |
| `dropped/<id>/` | Dropped things that had no file. Deleted once off the shelf |
| `removed-meetings` | Keys of meetings hidden here. The calendar is never changed |
| `cover.bmp`, `cover.bmp.jpg`, `cover.bmp.url` | Spotify's current cover and where it came from |
| `playing.bmp` | The cover of what any other app is playing |

## Rules that must hold

Changing one of these is a security or privacy change. Say so in the pull request.

- **Never approve by accident.** Only `.Allow` on the request in front counts, and not in its first 0.6 seconds (`Board.can_allow`).
- **Fail to Terminal.** If anything goes wrong, the helper prints nothing, and Claude Code asks as usual.
- **Show everything that is approved.** `hook.describe` shows unknown fields as they came. Requests that are too long cannot be allowed here.
- **Invitations are written by strangers.** `meeting_link`, `mail_link` and `notch_page` decide what may open.
- **Web pages choose what a drag says.** `from_browser` keeps text from a page from becoming a file path. `editor_files` must survive any bytes.
- **Touch only our own copies.** `notch_tidy` deletes only inside `dropped/`, and the user's files are never moved.
- **End the right process.** `notch_end` checks the user, the terminal and the program before it signals.
- **Other people's settings survive.** `connect.m` keeps a dated copy, changes only its own hooks, leaves a file it cannot read alone, and does nothing without a click.
- **A missing app breaks nothing.** The hook command first checks that the app is still there.
- **Ask late.** Screen Recording and the calendar are asked for only by a click. Spotify is asked about when it is running, Terminal when a tab is opened.
- **Screen pictures stay in memory.** `colour.m` keeps one colour.
- **Only numbers leave a log.** `usage.m` reads whole conversations but passes on nothing but token counts.
- **Players are named by strangers.** A web page chooses the title, times and cover of what plays. `field_of` in `media.m` makes each field one line of at most 300 characters, times are kept to 100 days so `song_ms` cannot overflow, and covers are decoded in the helper, never in the app, and only up to 4096 a side.
- **No shell code from data.** `process.start` passes arguments as they are. Text from outside must not go into an AppleScript string.

## Adding something

- **A button:** add a case to `Msg` and to `on` in `update.blood`, then draw it with `symbol`, `pill` or `menu_item`.
- **A tab:** add it to `Tab`, to the strip and the match in `frame.blood`, and give it a file in `ui/`.
- **A setting:** add it to `Settings`, `set` and `text` in `settings.blood`, and draw it in `settings_tab.blood`. If the Mac must be told, do that in `State.apply_setting`.
- **A font:** add `name-400.ttf`, `-500`, `-600` and `name-OFL.txt` to `resources/fonts`, scaled to be about as wide as Classic, and add it to `choices`. The font list shows eight.
- **A native function:** write it in `native/`, then add it to `notch.h` and `native.blood`. Names start with `notch_`. End text with `\0` when calling. A new `.m` file also goes in `package.blood`.
- **An event from macOS:** send it with `notch_tell`, handle it in `State.read`, and add it to the table above.

## Things that will surprise you

- `v.on_input_masked` attaches to the node that was just closed, so it comes after the block. `on_click`, `on_right_click` and `on_drag` attach to the open one.
- Blood follows the pointer only over clickable nodes, so the whole notch is one (`.Background`). It can lose the pointer when a clicked node disappears, and miss it leaving when the window resizes, so `follow_pointer` also asks `notch_over` where the pointer is, ten times a second while the panel is open.
- The window must reach above the menu bar's level and at least 64 points down before Blood will place it. See `shell`.
- Anything that moves makes Blood draw at up to 120 frames a second. `notch_pace` sets the speed: 120 for opening, fades and anything under the pointer, 60 for marks on the open panel, 24 for marks on the closed notch, where `lights.m` takes over at rest. A new animation started by something other than a click or the pointer must set `fast_until`, or it runs slowly.
- `sh.frame()` loops again at once, without waiting for the screen. Asked for on every turn it takes a whole core, so use `sh.every` with `.Step` while something moves. Measure CPU after adding motion.
- The open size is a zoom of the whole window (`Settings.zoom`), so everything in `ui/` is laid out as if there were none, and `notch_w` and `notch_h` are divided by it. Blood zooms a window's size but not its position, and native code sees real points, so `shell` and `State.lights` multiply. The closed size is separate (`Settings.shut`) and takes the zoom out again.
- A window sits 30 points above the screen (`OVER`) to hide the glass's round top corners. `y = -30` is right.
- Claude Code writes one reply on several log lines and repeats its token usage on each, so `usage.m` counts a reply once. The log is not a documented format and may change.
- macOS thinks `.ts` files are video. Some apps rename them for that reason; the shelf passes on the right name.
- Setting the position in Spotify also starts the song, so `seek` pauses it again.
- Since macOS 15.4 only Apple's own programs may read Now Playing or send it commands; others get nothing and no error. So `media.m` runs `helper/nowplaying.m` inside `/usr/bin/perl`. The script is fixed and what to do goes in as arguments. One helper watches for as long as the app runs, and each button starts another for a moment. If Apple closes this, the helper reports nothing and Spotify works as before.
- An app's shuffle and repeat are not in its Now Playing info but in the commands it offers (25 and 26), which the helper reads with each report. Browsers offer neither.
- Spotify shows in Now Playing too, but its own report has shuffle, repeat and volume, so a `playing` event from Spotify only sets `State.source`, and `media.m` asks Spotify instead.

## Testing by hand

Run a copy with its own home folder, so it does not meet the one you use:

```sh
mkdir -p /tmp/notch-home
HOME=/tmp/notch-home build/Notch.app/Contents/MacOS/notch &
echo '{"hook_event_name":"UserPromptSubmit","session_id":"a","cwd":"/tmp/demo","prompt":"Hello"}' \
  | HOME=/tmp/notch-home build/Notch.app/Contents/MacOS/notch hook
```

It draws over the notch you already have. Quit it by its process id. The automated tests cover the rules but not the screens, dragging, Spotify, Now Playing or a real calendar, so try those by hand after changing them.

## Releasing

Raise both versions in `resources/Info.plist` and the one in `package.blood`, run `./release.sh` (eject any disk called Notch first; macOS asks once to let it control Finder, which lays out the disk's window), open the disk image and try the app from it, then attach the `.dmg` and `.sha256` to a GitHub release tagged `v<version>`. The app is not notarised, so macOS stops it on first opening. The README tells people what to do.

## Style

Small functions, plain names, and a comment only for a reason the code cannot show. Text in the app is short and in sentence case. Do not add a package or a setting without a need. Keep this file true: update it with the change that makes it wrong.
