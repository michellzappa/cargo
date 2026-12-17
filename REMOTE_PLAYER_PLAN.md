# Remote player plan

Status: decided 2026-12-01. Build issues are listed at the end.

## Goal

Cargo plays the Library on a TV, and a phone controls it. The Cargo app on
Apple TV stays open as the household screen. The phone selects a title,
starts it on the TV, and pauses, seeks or changes subtitles from the couch.

The setup is mz's, but nothing in it is specific to mz. It works for any
household with these parts:

- One always-on Mac with a media folder (the **resident**).
- One or more Apple TVs with Cargo installed (**screens**).
- One or more iPhones or Macs with Cargo installed (**controllers**).

Put.io, Chill, Tailscale, TMDB ratings and Theater are optional. A user with
only a folder of movies and an Apple TV must get a working remote player.

## Decisions

1. **The Apple TV app is a full browser and a receiver.** It shows the same
   Discover, Watchlist and Library as the iPhone. When a controller sends a
   play command, the TV opens the player on top of the current screen.
2. **Infuse is retired (done 2026-12-01).** Cargo on Apple TV is the only
   TV player. The Infuse code and settings are removed.
3. **The iPhone remote is a mini player and a sheet.** The tab bar stays
   Discover, Watchlist, Library, More. A Now Playing bar shows above the tab
   bar while any screen plays. A tap opens the full remote sheet.
4. **Commands go through the resident.** A controller never talks to a
   screen directly.
5. **The resident is the authority** for playback state, progress, viewing
   history and the device list.

## Roles

| Role | Device | Does |
| --- | --- | --- |
| Resident | Mac (mz: mz-mini) | Holds the Library, serves streams, keeps progress and history, relays commands, wakes screens. |
| Screen | Apple TV, iPhone | Plays a stream, executes player commands, reports player state. |
| Controller | iPhone, Mac | Browses, picks a screen, sends player commands, shows Now Playing. |

An iPhone is a controller and also a screen ("This iPhone"). A Mac client
is a controller only.

### iPhone as a screen (#65, built 2026-12-06)

While the iPhone player is open and the app is not in the background, the
iPhone is a screen. It posts its player state and long-polls for commands
through `CargoScreenChannel` in CargoRemoteKit, the same code the Apple TV
runs. The channel holds the one copy of the command rules (`run`), the
state reports (change, jump, 5 s heartbeat) and the long-poll loop. Each
device supplies only its player (`CargoScreenPlayer`) and its host
(`CargoScreenHost`). Track IDs (`sub-<n>`, `aud-<n>`) come from
`CargoScreenTracks` in CargoShared on both.

- The iPhone accepts every command: play (opens the title in the open
  player), pause, resume, seek, skip, subtitles, audio, Next Episode, stop
  (closes the player) and the sleep timer. A play or Next Episode command
  swaps the session inside the open player, as a recovery (#195) does.
- The iPhone stops being a screen when the player closes (after a 1.5 s
  grace, so a swapped session keeps the role) or the scene goes to the
  background. It calls `POST /v1/players/state/withdraw`. The resident
  drops the state and the queue of that screen. An older resident without
  the route gets an idle state with `inFront: false`.
- **Decision: an iPhone shows in "Play on" and "Send to" lists on other
  devices only while its player is open and in front**
  (`CargoScreenList.isPlayTarget`). An Apple TV shows while it is connected.
  Lists put Apple TVs first. An iPhone never becomes the automatic play
  target (`CargoPlayTargetRule` reads Apple TVs only), and it never shows in
  its own mini player or Send to list.
- Receipts (#64) work unchanged: a command to an iPhone that closed its
  player expires and the sender shows "<screen> did not respond".
- The screen name is the presence name ("Cargo iPhone"). A setting to
  rename it, and "Use as a screen" in Settings, are not built.

## Command path

Controllers and screens already pair with the resident, register presence
and poll the revisioned event feed. The remote player adds one channel on
the same connection.

- **Player state.** Each screen posts its state to the resident on every
  change and every 5 s while it plays: `idle`, `loading`, `playing`,
  `paused`, `ended` or `failed`, plus item, season, episode, position,
  duration, subtitle track, audio track and the available tracks. The
  resident publishes all screens in the snapshot as `players`.
- **Player commands.** A controller posts a command for one screen ID. The
  resident queues it for that screen. The screen holds a long-poll request
  open (25 s) and receives the command at once. A command that is not
  delivered in 60 s expires and the controller shows "Living Room did not
  respond".
- **Receipts.** The resident keeps one receipt for each command:
  `pending`, `delivered` (the screen took it from its long-poll) or
  `expired`. `acknowledgedAt` is set when the screen confirms the command
  with `after` on its next poll. A receipt stays 2 minutes after its command
  expires. `GET /v1/players/commands` serves them, and `cargoctl players
  commands` and `cargo_player_commands` print them. iPhone and Mac watch each
  command they send (`CargoPlayerCommandNotices` in CargoRemoteKit), read the
  receipts 2 s after the expiry, and show the toast through the shared toast
  host. The resident logs each expired command.
- **Commands:** `play(itemID, season?, episode?, startAt?)`, `pause`,
  `resume`, `seek(seconds)`, `skip(seconds)`, `setSubtitle(trackID|off)`,
  `setAudio(trackID)`, `nextEpisode`, `stop`, `sleepTimer(15|30|60 min |
  endOfItem | off)`, `useSubtitle(language)` (save the language as the
  subtitle choice and open the item again at the same position, cargo#523).
- **Latency target:** a command shows on a screen in less than 500 ms on the
  local network.
- **Progress:** screens keep sending progress through the existing
  `/v1/playback/progress` route. Player state does not replace it.

Why the resident and not phone to TV direct: one pairing and one token per
device, it works away from the local network over Tailscale, the resident
already knows presence and progress, and a second Mac or a future web
controller gets the remote with no extra work.

The CLI comes first, as in `AGENTS.md`: `cargoctl players` lists screens
and their state, and `cargoctl player <screen> <command>` sends a command.
`cargoctl handoff <from> <to>` moves a title between screens.
`cargo-mcp` exposes all three (`cargo_players`, `cargo_player`, `cargo_handoff`).

## Always open

tvOS suspends an app in the background and lets the TV sleep. Cargo cannot
keep a connection open in that state. The resident closes the gap with the
Companion connection it already has through ItsytvCore:

1. A controller sends `play` to a screen that is offline or suspended.
2. The resident wakes that Apple TV and launches `app.cargo.CargoTVOS`
   over Companion.
3. The Cargo TV app starts, connects, and receives the queued command.

So the Companion pairing stays after Infuse is gone. Its job changed from
sending a deep link to the old player to waking the TV and opening Cargo. The Apple TV
remote and the Siri Remote keep working inside the Cargo player as usual.

## Infuse retirement (done 2026-12-01)

mz waived the retirement gate on 2026-12-01 and removed Infuse (#54). The
Mac, iPhone and iPad playback UI, the resident deep-link code, and the
`playLibraryItem` and `playLibraryEpisode` commands (resident, CLI, MCP and
CargoRemoteKit) are gone. Companion only wakes an Apple TV and opens Cargo.

## Surfaces

### iPhone

- **Tabs:** Discover, Watchlist, Library, More. The Pipeline pages
  (Chill, Subscriptions, Transfers, Inbox, Put.io Files, Theater, History)
  and Settings stay in More.
- **Play target.** There is one **Play** button. With no screen it plays on
  this device. With a screen it opens a menu: this device and each screen,
  the current target first. The current target is the last one used that is
  online, or the default screen from Settings. A long-press on a poster shows
  the same choices.
- **Resume.** The same prompt on every screen: "Resume at 1:12:04" or
  "Start from Beginning". The resident's progress decides it.
- **Mini player.** It shows above the tab bar while any screen plays or is
  paused: artwork, title, screen name, play/pause.
- **Remote sheet.** Screen picker, artwork, scrubber with elapsed and
  remaining time, back 10 s, play/pause, forward 30 s, subtitle and audio
  pickers, Next Episode for series, Stop. Haptics on each command.
- **Progress line.** The mini player shows how far the title has played.
- **Sleep timer.** The remote sheet and the iPhone player offer 15, 30 or 60
  minutes, or the end of the episode. The timer runs on the screen that plays,
  not on the resident, so a lost link does not cancel it. The screen reports
  `sleepTimerEndsAt` and `sleepAtEndOfItem` in its player state, so every
  controller shows it. At the end the screen pauses and saves the position.
  Apple TV also closes the player, so the TV follows its own sleep setting.
  Cargo does not power the TV off.
- **Handoff.** The remote sheet has Continue Here (play on this iPhone at the
  screen's position, then stop the screen) and Send to (play on another screen,
  then stop the first). The iPhone player has Send to for local playback. The
  source stops only after the target accepted the command. A position within
  15 s of the end restarts at 0. The logic is `CargoHandoff` in CargoRemoteKit.
- **Lock screen.** Later: a Live Activity for the current screen (#124).

### Apple TV

- **Tabs:** Home (Continue Watching, Recently Added, Watchlist titles in the
  Library), Discover, Watchlist, Library, Search, Settings. Status: Home
  (Continue Watching, Recently Added, Movies, TV Shows), Library, Search and
  Settings are built (#72). Discover, Watchlist and Start On stay with #62.
- A play command from a controller opens the full-screen player from any
  tab. When playback stops, the TV returns to the tab it showed before.
- The TV shows a short banner when a controller takes over: "Playing from
  mz's iPhone".

### Mac

- The sidebar keeps Catalog and Pipeline. The Library title card, episode rows
  and row menus use the same single Play. This Mac (resident only) opens the
  file in the default video app.
- The menu bar menu shows a Now Playing section when a screen plays: play or
  pause, back, forward, next episode, Sleep Timer, Send to, Continue on This
  Mac and Stop. The main window shows the same section at the bottom of the
  sidebar, with a progress line. Continue on This Mac opens the file in the
  default video app and cannot carry the position. An in-app Mac player (#126)
  would fix that and add a sleep timer for local Mac playback.

## Settings map

Settings are grouped by job, not by provider. Each platform shows only what
that device owns. The resident owns everything shared.

### Resident Mac

| Page | Holds |
| --- | --- |
| Library | Library folder, Movies and TV Shows folder names, TMDB and OMDb keys. |
| Sources | Put.io, Chill, subscription feeds, IMDb watchlist URL. Each is optional. Today these are separate Put.io and Chill pages. |
| Automation | Transfer, import, organize and cleanup steps (unchanged). |
| Playback | FFmpeg and FFprobe paths, remux policy, default subtitle and audio language, subtitle style, "mark as watched" threshold. |
| Devices | Pair a device, list of paired devices with role (screen, controller), rename, revoke, wake method per Apple TV (Companion pairing), network scope, token rotation. Merges today's Remote Access and Apple TV pages. |
| Theater | Unchanged. |
| General, About | Unchanged. |

### iPhone (More → Settings)

- Resident: name, address, status, Forget.
- This device: name, "Use as a screen" (on by default). Not built: the
  iPhone is always a screen while its player is open (#65).
- Default screen: Automatic (last used) or a fixed screen.
- Subtitles: overrides of the resident defaults for this device.
- Haptics.

### Apple TV

- Resident: name, address, status, Forget.
- Screen name, for example "Living Room". Controllers show this name.
- Start on: Home or Library.
- Subtitle style overrides.

## Pairing a screen

Typing a pairing link on a TV is slow. The TV pairs through a paired iPhone
or the resident Mac instead. Status: built (#53).

1. The resident advertises `_cargo._tcp` on Bonjour when Network is Local
   network. The TXT record holds the instance ID, the name and the API
   version. It holds no secret.
2. The unpaired TV browses Bonjour and asks the resident for a request
   (`POST /v1/pairing/requests`, no token). The resident returns a request
   ID, a 6-digit code and a 32-byte secret that only the TV keeps. A request
   expires after 5 minutes. The resident limits each address to 5 requests a
   minute and keeps at most 8 open requests.
3. The TV shows a QR code and the code as text. The QR code carries
   `cargo://approve-screen?resident=<instanceID>&request=<id>&code=<code>`.
   It carries no secret and no token.
4. On a paired iPhone, the Camera app opens the link in Cargo, or the user
   scans in Cargo (Settings, Scan Screen Code). Cargo checks that the
   resident ID matches its own resident, shows "Add <name> as a screen?" and
   calls `POST /v1/pairing/approve` with its bearer token. That token must be
   the iPhone's own device token: the resident answers 403
   `pairing_needs_device_token` to the shared token (#358). On the Mac,
   Settings, Remote Access lists the open requests with Approve and Deny, and
   takes the 6-digit code. `cargoctl pairing` and `cargo_pairing` do the same.
5. The TV polls `POST /v1/pairing/poll` every 2 s with its secret. After
   approval, the first poll returns the token. Later polls return nothing.

The resident has one shared bearer token. The TV receives that token in the
poll response, once, bound to its secret. It never appears in a QR code or a
URL. Per-device tokens, so that one device can be revoked alone, stay an open
item. The pairing link stays as a fallback for phones and Macs, and for a
resident that Bonjour cannot reach.

## Non-goals

- User profiles. One household shares one progress and history.
- AirPlay as the transport. Cargo streams to its own player.
- A volume level. The TV or the HDMI receiver owns it. The remote sends volume up and down presses
  through the Apple TV link of the Mac, and mutes the Cargo player (#521).
- Playing on screens that do not run Cargo.

## Build order

1. #48 Player channel on the resident: state, commands, long-poll, snapshot
   `players`, `cargoctl` and MCP. Builds on #9.
2. #49 Apple TV screen: register as a screen, run commands, report state,
   screen name. Builds on the tvOS client.
3. #50 iPhone remote: play target, mini player, remote sheet.
4. #51 Wake and launch Cargo on Apple TV over Companion.
5. #52 Settings regroup on Mac, iPhone and Apple TV.
6. #53 Code pairing for screens.
7. #54 Infuse retirement. Done 2026-12-01.
