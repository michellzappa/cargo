# 0001. Watching together

Superseded: removed on 2026-12-03. mz decided that the household model is
overkill. Cargo has one viewer. The text below is kept as history.

Status: accepted 2026-12-03 (revised the same day: people, not two fixed
audiences). Issue: #129.

## Problem

mz watches some shows with a partner. Each person has an own iPhone. The
Apple TV and the Mac resident are shared. When mz watches an episode alone,
the shared show moves ahead, because Cargo keeps one progress and one watched
state for the household. `REMOTE_PLAYER_PLAN.md` lists "user profiles" as a
non-goal. This note narrows that non-goal. Cargo gets people and audiences. It
does not get accounts.

## Decision

### People

- The household is a list of people on the resident (`people` in the personal
  catalog). Each person has a stable ID and a display name. `CargoPersonID`
  is a string wrapper in CargoRemoteKit. Two people ship: `me` and `partner`.
  The default names are "Me" and "Partner". Settings edits the partner's name
  (`cargoctl audience name partner <text>`).
- The resident accepts only known people. A third person is a code change,
  not a data migration.

### Audience

- An **audience** is a set of people who watch one viewing together:
  {me}, {partner} or {me, partner}. `CargoAudienceID` is the set as a sorted
  string joined with `+`: `me`, `partner`, `me+partner`.
- Every viewing event (saved position, finish, history) stores the audience.
  This keeps a per-person taste profile possible later (out of scope here).

### Devices

- Each paired device sends an optional `owner` (a person) when it registers.
  An iPhone belongs to one person. Its default audience is that person alone.
  Its chip can add the other person ("Me & Anna"), for example when both watch
  on one iPhone or iPad.
- The Apple TV and the Mac resident are shared. They have no owner. Their
  audience comes from the chip. Cargo never reads tvOS user profiles or
  iCloud accounts to decide the audience.
- The owner field is not a login. It is a label that the device sets. Real
  per-device credentials are a separate decision (#73).

### Chip

- A chip shows the people of the current audience (names, or initials in a
  tight space) and switches with one tap or click. It shows on Apple TV Home
  (top), the Apple TV title page and player, the iPhone Now Playing bar, remote
  sheet and player, and the Mac Now Playing section.
- On a shared screen one tap cycles Me, Partner, Both. On an iPhone with an
  owner one tap cycles the owner alone and both.
- A title page chip shows the result before playback starts.

### Data

Each field is new and optional on decode. A missing audience means {me}.

| Record | Change |
| --- | --- |
| `CargoPersonalCatalog` | `people`, `titleAudiences` (default audience per title key). |
| `CargoPersonalMediaEntry` | `audiences`: the audiences that watched it. `isWatched` stays and means "watched by any audience". |
| `CargoViewingEvent` | `audience`. |
| `CargoRemotePlaybackProgress` | `audience`. The progress ID gets the suffix `@<audience>` for any audience except {me}, so every stored key stays valid. |
| Playback session and request | `audience`. |
| `CargoRemotePlayerState` | `audience`, so every controller shows it. |
| Player action `play` | `audience`. New action `setAudience`. |
| Presence registration and peer | `owner`. |

### Migration

No migration step runs. Decode fills the gap:

- An entry with `isWatched == true` and no `audiences` decodes as {me}.
- An event or progress record with no `audience` decodes as {me}.
- A missing `people` decodes as the two default people. A missing
  `titleAudiences` decodes as empty. A device with no `owner` is shared.

The resident writes the new fields on the next save. A unit test decodes the
old shape.

### Rules (CargoRemoteKit)

- **Watched by a person**: any event whose audience contains that person.
- **Title Watched** (the Watchlist and Watched rule): watched by the viewer.
  The viewer is the owner on an iPhone, and the current audience on a shared
  screen. A title is watched for an audience when any person of it watched it.
  With no viewer (the resident, the CLI) a title is watched when anyone
  watched it. A watched title is never on the Watchlist for that viewer.
  Watchlists stay shared (see Out of scope).
- **Seen by an audience**: an event whose audience contains every person of
  it. A solo viewing counts as seen for that person, for any audience that
  person is in, but never for the shared audience.
- **Up Next** for an audience is the first episode after the last episode
  that the audience has seen, and not yet seen by that exact audience
  together. A solo viewing never moves a shared audience forward. A shared
  viewing moves each person's own Up Next forward, because it counts as seen
  for each. The partner's solo progress is tracked the same way as mine.
- **Resume** reads only the saved position of that exact audience.
- **Rows.** Continue Watching for an audience lists a title only when that
  audience has its own part in it: a saved position, or a watched episode.
- **Default audience** of a title: the remembered choice in `titleAudiences`,
  else the device audience (the owner on an iPhone, the current audience on
  Apple TV, {me} on the Mac). The "Watch together" toggle and the Play
  question write the same value. The choice is stored under every key of the
  title (TMDB and IMDb).
- **Current audience** (Apple TV): kept on the device, reported to the
  resident, also while idle. Home rows and Play follow it. The per-show
  default still applies when a show starts. A Continue row plays for its own
  audience.
- **Ask first** (iPhone and Mac): a show that another audience started, with
  no remembered choice, asks who watches in the Play menu.
- **Finish.** Playback past the end mark marks the episode watched for the
  session's audience only, and records one viewing event with that audience.

### Edit commands

- `setWatched` and `recordRewatch` get an optional `audience`. Marking with no
  audience means {me}. Unmarking with no audience clears every audience.
- New: `setDefaultAudience(title, audience?)` and `setPersonName(person, name?)`.
- Removing a viewing event removes its audience from the entry, only when no
  other event of that audience still covers the entry.

### Switching in the player

`setAudience` closes the current session and opens a new one for the same
episode, with the new audience, at the current position. Progress saved before
the switch stays with the old audience. Closing the old player during the
switch skips its final checkpoint.

### Surfaces

- Apple TV: Home chip and rows (current audience first), title page chip and
  toggle, chip and switch in the player.
- iPhone: "Who You Are" setting, chip in the player, Now Playing bar and
  remote, Play question, title page toggle and progress lines.
- Mac: Settings partner name, Now Playing button, title page toggle, Watched
  menu per audience.
- `cargoctl`: `watched set|default`, `audience`, `player ... --audience`.
  `cargo-mcp` exposes the same.

## Out of scope

- Per-person watchlists (#131). The watchlist stays shared.
- Per-device tokens (#73).
- A per-person taste profile, exportable (#130). Every event keeps its audience.
- Reading the audience from tvOS profiles or iCloud accounts. Never.
- A third person and a picker for it.
- Top Shelf and Live Activity audience. Top Shelf keeps {me}.
