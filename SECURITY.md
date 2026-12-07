# Security

## Report a problem

Open a private report with GitHub's
[Report a vulnerability](https://github.com/michellzappa/cargo/security/advisories/new)
form. Do not open a public issue for a security problem. You get an answer
within a week.

## In scope

- The Mac resident's remote API (`/v1/...`) over Tailscale: pairing, the
  token of each paired device and the shared resident token, the commands a
  paired client can send. The resident stores only a hash of each device
  token. Only a device token or the CLI token can approve or deny a screen;
  the shared token cannot.
- Theater links: what a link can serve, link expiry and revocation.
- Credentials: the Put.io token, the OpenSubtitles password and client tokens
  in the Keychain. They must never reach the state file, logs or the wire.
- The iPhone app, its Share extension, the Apple TV app and its Top Shelf
  extension, and what they store.
- `cargoctl` and `cargo-mcp`, which run inside the app binary.
- The release artifacts on GitHub Releases and the Sparkle update feed.

## Not in scope

- Put.io, TMDB, IMDb, OpenSubtitles, YouTube and Tailscale themselves.
  Report those to their owners.
- An attacker who already controls the Mac that runs the resident, or the
  person's tailnet.
- Files the person adds to their own library.

## After a token rotation

Rotation stops only the shared token. A device paired before the rotation
keeps its own token. After you rotate the shared token, check the paired
devices in Settings > Devices on the Mac (or `cargoctl devices paired`) and
revoke every device you do not know.

## How the repo checks

`scripts/verify` runs gitleaks with `.gitleaks.toml` on every commit
(`.githooks/pre-commit`) and on every pull request in CI. GitHub secret
scanning covers this public repo.
