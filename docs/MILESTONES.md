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
- 2026-12-08 (milestone review): Library and shelves, CLI and agents and
  Verify shipped have no open issues. Their exit tests wait for mz. One
  title page took the new Find Releases filter and sort (#467), because
  the release search opens from the title page Search button.
- 2026-12-08: #196 (playback reliability) is `ready-for-human`. Phase 1
  (measure) shipped in #330. Phase 2 is the fault checklist on the real
  Apple TV and iPhone.

## Closed milestones

The agent records a milestone here when it has no open issues. mz closes
the GitHub milestone after the exit test passes.

### Library and shelves (review 2026-12-08, exit test waits for mz)

Delivered: per-shelf sort (#118), Home and All visibility and the clean-up
exemption per shelf (#238), real folders on Apple TV (#210), Trash that
waits for live Theater links (#39), viewing history that outlives the file
(#38), the IMDb Watchlist as intake (#263), one video shelf layout for a
few or hundreds of videos (#346), and the YouTube gaps after the first
release (#309: #387, #390, #391, #392). Left open: nothing. Smart shelves
(#116) and per-shelf metadata (#117) stay in Later.

Reopened and empty again (2026-12-17): a new season with a year in the
release name now goes into the series folder that exists (#574, PR #576).

### CLI and agents (review 2026-12-08, exit test waits for mz)

Delivered: settings through `cargoctl` (#215), Inbox, transfers, Get and
Library trash commands (#216), the weekly digest and tonight picker (#107,
#362), the calendar feed (#108) and the viewing diary with year in review
and export (#106), with the Diary and Year in Review tabs on Mac and
iPhone (#405). Left open: nothing.

### Verify shipped (review 2026-12-08, no exit test)

Triage checked 23 old issues against the code and closed each as
completed: the resident architecture and remote API (#2, #3, #4, #7, #8),
subscriptions and Follow (#13, #15, #18, #19, #26), the iPhone acquisition
flow and IMDb Lite (#20 to #24, #28 to #32, #34, #35) and iPhone playback
with subtitles (#47). Left open: the codec table that #47 asked for shipped
in #432 (#413 closed). The milestone can close now.
