# Changelog updates

Cargo follows the factory
[changelog standard](https://github.com/michellzappa/factory/blob/main/standards/changelog.md).
One visible change is one file in `changelog/updates/`. Write it in the same
PR as the change. Never edit `CHANGELOG.md`: the release cut writes it.

Name the file `YYYY-MM-DD-slug.md` with today's date and a slug no other
session picks (the issue number helps):

```markdown
---
id: 2026-12-05-301-youtube-queue
date: 2026-12-05
kind: new
platforms: [mac, ios, tv]
refs: [cargo#301]
---

**Queue several YouTube videos.** Get now adds a video to a queue. Transfers
shows the queue on the Mac and the iPhone.
```

- `kind`: `new`, `improved`, `fixed` or `removed`.
- `platforms`: one or more of `mac`, `ios` (iPhone and iPad), `tv`. A change
  in the resident or `cargoctl` only is `mac`.
- `refs`: issues and PRs as `cargo#12`, or `[]`.
- Never write `version`. The release cut stamps it.
- The body starts with a bold headline that says what a person sees. Then at
  most a few short sentences. Plain English, active voice, no em dashes, no
  issue numbers or internal paths in the text.

A change that nobody sees (a refactor, tests, CI, docs, scripts) needs no
file. Put the line `Changelog: none` in the PR body or a commit message.

Checks: `node Vendor/factory/changelog.mjs --check` (format) and
`node Vendor/factory/changelog.mjs --require origin/main` (a PR that changes
app code, see `appPaths` in `config.json`, adds an update). `scripts/verify`
runs both.
