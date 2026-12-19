# ADR 0005: Plugin setup steps in the cargo.ext.v1 manifest

- **Status:** Accepted
- **Date:** 2026-12-19
- **Refs:** cargo#563, cargo#206, ADR 0004

## Context

Cargo's built-in services (Put.io, Chill, YouTube, OpenSubtitles, TMDB, OMDb) use `CargoServiceSetup` and `CargoServiceCardView` on the Mac (cargo#206): an ordered list of steps (`get`, `enter`, `signIn`, `test`) where each step unlocks the next and the card header shows one of `Not Set Up`, `Needs Attention`, `Connected`, or `Can't Reach`.

A `cargo.ext.v1` extension (ADR 0004) can declare catalogs, destinations, video sources, title actions, jobs, and hooks, but has no way to describe multi-step credential or sign-in setup in its manifest. Today an extension that needs API keys or an account sign-in must be configured outside Cargo.

## Decision

### 1. Additive `setup` section in `GET /v1/manifest`

`CargoExtensionManifest` gains an optional `setup` object. `protocolVersion` stays `1`; extensions without `setup` remain valid and unchanged.

```json
{
  "setup": {
    "blurb": "Connect your account so this extension can search releases.",
    "steps": [
      {
        "id": "get-key",
        "kind": "get",
        "title": "Get an API key",
        "detail": "Open your account page and copy the key.",
        "actionTitle": "Open Account…",
        "url": "https://example.com/account/api"
      },
      {
        "id": "enter-key",
        "kind": "enter",
        "title": "Paste the key",
        "detail": "Paste it here and save.",
        "actionTitle": "Save",
        "fields": [
          { "id": "username", "label": "Username", "kind": "text", "required": true },
          { "id": "apiKey", "label": "API key", "kind": "secret", "required": true }
        ]
      },
      {
        "id": "test",
        "kind": "test",
        "title": "Test",
        "detail": "Checks your account.",
        "actionTitle": "Test"
      }
    ]
  }
}
```

#### Validation rules

- `steps`: 1 to 8 steps. An empty or invalid `steps` array drops `setup` to `nil` rather than rejecting the manifest.
- `id`: valid `cargo.ext.v1` identifier, unique within `setup.steps`.
- `kind`: `"get"`, `"enter"`, `"signIn"`, or `"test"`.
- `title`: required, sanitized, max 80 chars. `detail`: sanitized, max 240 chars. `actionTitle`: optional, max 40 chars (defaults to `"Open…"`, `"Save"`, `"Sign In…"`, `"Test"`).
- `url`: optional; allowed only on `get` and `signIn`. Must be `https://` with no embedded user/password (`user == nil && password == nil`). Non-HTTPS or malformed URLs drop the URL (and drop a `get`/`signIn` step that has no valid URL).
- `fields`: allowed only on `enter`, 1 to 6 fields. Each field has a unique valid `id`, sanitized `label` (max 60 chars), `kind` (`"secret"`, `"text"`, or `"url"`, defaulting to `"secret"`), and `required` (default `true`). An `enter` step with no valid fields is dropped.

### 2. Storage and ownership

The **extension owns its own credentials and configuration**:

- **Saving an `enter` step:** The resident Mac sends `POST /v1/setup/configure` to the extension (using the extension's bearer token from the Keychain) with `{ "stepId": "<id>", "values": { "<fieldId>": "<value>" } }`. The extension validates and stores the values in its own store (or Keychain) and replies with `{ "completedSteps": <Int>, "fieldValues": { "<nonSecretFieldId>": "<value>" } }`.
- **No extension secrets in Cargo:** Cargo never writes extension setup values to `state.json`, never logs them, and clears secret fields in the Mac UI immediately after save (matching `CargoServiceCardView`). Non-secret `fieldValues` returned by the extension are held in memory on the resident only to pre-fill non-secret inputs in Settings.
- **Testing:** The resident Mac sends `POST /v1/setup/test` to the extension. The extension performs one real check and replies with `{ "ok": <Bool>, "message": "<String?>", "completedSteps": <Int> }`.
- **Status on refresh:** `GET /v1/setup/status` returns `{ "completedSteps": <Int>, "testFailed": <Bool>, "fieldValues": { ... } }` so the resident knows how many steps are done after a restart.

### 3. What clients may see

- `CargoRemoteExtensionSummary` (sent in `CargoRemoteSnapshot` to client Macs, iPhone, and Apple TV) may carry only a sanitized `setupStatus` (`completedSteps`, `totalSteps`, `testFailed`) so the UI can show a status badge (`Not Set Up`, `Needs Attention`, `Connected`, `Can't Reach`).
- Clients **never** receive setup field values, secrets, setup URLs, or extension host addresses.
- On a client Mac, Settings > Extensions shows the status badge only; setup cards are resident-only, matching Cargo's own service cards in Accounts & Sources.

## Consequences

- `CargoExtensionSetup` maps directly to `CargoServiceSetup` (`toServiceSetup(id:name:fallbackBlurb:)`), so the Mac reuses `CargoServiceCardView` with no duplicate setup UI.
- Existing `cargo.ext.v1` extensions (`watch-folder`, `documentaries`) need no changes.
- Resident HTTP wiring (`/v1/setup/status`, `/v1/setup/configure`, `/v1/setup/test`) and the Mac Settings > Extensions card rendering can land cleanly on top of these shared types.
