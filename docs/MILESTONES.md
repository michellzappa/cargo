# Milestones

The factory reads this file. The house rules for milestones are in
[michellzappa/factory standards/factory.md §4](https://github.com/michellzappa/factory/blob/main/standards/factory.md#4-milestones),
and the Cargo playbook is
[targets/cargo.md](https://github.com/michellzappa/factory/blob/main/targets/cargo.md).
This file holds only Cargo's milestones. The first row that still has open
issues is the active milestone. GitHub milestones with the same names hold
the issues.

`PLAN.md` "Milestones" is the history of the first build. It does not rank
work.

| Rank | Milestone | Meaning | Exit test (mz, by hand) |
|---|---|---|---|
| 1 | Reliable playback | Playback from the resident starts, seeks and recovers on Apple TV and iPhone. Measure first, then fix: stream faults, first-play seeking in MKV, a relaunch warning while a stream plays, scrolling in long Apple TV lists. | A week of normal watching on Apple TV and iPhone with no stall that needs a relaunch. Seeking works on the first play of an MKV. A relaunch while a stream plays warns first. Long Apple TV lists scroll without a hitch. |
| 2 | One title page | One title page and one set of title actions on every surface, from `CargoTitleMenu` and `CargoTitleState`: primary actions, ratings, streaming availability, trailers, filenames, series state, loading placeholders, the wording for following a series. | Open the same movie and the same series on Mac, iPhone and Apple TV. The pages show the same facts, the same primary action and the same More menu, in the same words. |
| 3 | Library and shelves | Shelves and the library behave as a person expects: per-shelf sort and visibility, folders on Apple TV, Trash that waits for Theater links, viewing history that outlives the file, the IMDb Watchlist as intake. | Make a shelf, set its sort, browse its folders on Apple TV, trash a title with a live Theater link, and find the title in History after the file is gone. |
| 4 | Remote and devices | Every device is a good client of one resident: per-device tokens, a second Mac, iPhone as a screen, remote command feedback, Apple TV pairing, refresh, Back, connection warnings and the Discover sidebar. | Pair a new device, revoke it alone, control the iPhone screen from the Mac, and use the Apple TV for a day with no stale warning or lost Back press. |
| 5 | CLI and agents | `cargoctl` and `cargo-mcp` reach every capability: settings, Inbox, transfers, Get, Library trash, a weekly digest, a calendar feed, a viewing diary. | An agent answers "what should I watch tonight" and changes a setting through `cargo-mcp`, with no app open. |
| 6 | Factory standards | Cargo adopts the house standards: every-platform, versioning and changelog, the Mac wire types from CargoRemoteKit, full keyboard navigation on the Mac, and the review of the 2026-12-03 batch. | `node Vendor/factory/features.mjs --check` and CI are green, the adoption issues are closed, and the Mac app works with the keyboard alone. |
| 7 | Verify shipped | Old issues whose features `features.json` marks as `ships`. Triage checks each one against the code and closes it with the commit, or rewrites what is left as a spec. | None. The milestone is empty when every issue is closed or moved. |
| 8 | Later | Everything that no exit test above needs: ideas, RFCs, proposals and features that wait on a decision. Not picked. | None. |

## Decisions

- 2026-12-05: Cargo becomes a factory target. The milestones and their
  order are a default from the agent that set up the target. mz can
  overrule. Reliable playback goes first because playback is the job of
  the Apple TV app and every other milestone depends on it.
- 2026-12-05: issue #232 (Apple TV scrolling) is `ready-for-human`: it needs
  profiling on the physical Apple TV.

## Closed milestones

None yet.
