# Build from source

Cargo uses Xcode and [XcodeGen](https://github.com/yonaskolb/XcodeGen). `Cargo.xcodeproj` is generated from [project.yml](../project.yml) and is not tracked in git.

## Prerequisites

1. Xcode with macOS 14+ SDK, iOS 26 SDK, and the tvOS 26 component installed (if building `CargoTVOS`).
2. `xcodegen` (`brew install xcodegen`) and `gitleaks` (`brew install gitleaks`, required by the pre-commit/verify hooks).
3. Clone [EasySubsKit](https://github.com/michellzappa/easysubs) as a sibling directory next to this repo named `easysubs` (`../easysubs`). `HouseKit` and `SwiftNIO` resolve remotely via `project.yml`, and `ItsytvCore` and `CargoRemoteKit` are included in the repository.

## Versioning and verify gate

One release version in [VERSION](../VERSION) covers all five targets (Mac app, iPhone app, Share extension, Apple TV app, Top Shelf). Only `scripts/cut-release.sh` changes `VERSION`.

Before running `xcodebuild` directly, stamp `Config/Version.xcconfig` using `scripts/build-number.sh` (which computes the build number from commit count and refuses shallow clones):

```sh
./scripts/build-number.sh
```

Enable the repo git hooks once per clone:

```sh
git config core.hooksPath .githooks
```

Cargo's verification entry point is [scripts/verify](../scripts/verify):

- `scripts/verify --staged`: pre-commit cheap checks (version file, five `Info.plist` version keys, changelog format, feature map, `gitleaks`, and `VERSION` guard)
- `scripts/verify --changed` (pre-push): cheap checks + changelog/parity coverage against `origin/main`, plus the unit tests that the change reaches
- `scripts/verify --pr` (CI on a pull request): a Debug build and tests of each platform that the change reaches
- `scripts/verify`: everything, with the Release build (CI on `main`)
- `scripts/verify --only checks` or `scripts/verify --only build`: run either half (`checks.yml` runs `--only checks` on Linux; `build.yml` runs `--only build` on `mz-mini`)

## Generate, build, and test

```sh
./scripts/build-number.sh
xcodegen generate
swift test --package-path Packages/CargoRemoteKit
xcodebuild test -project Cargo.xcodeproj -scheme Cargo -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Cargo.xcodeproj -scheme Cargo -configuration Release -derivedDataPath build/DerivedData CODE_SIGNING_ALLOWED=NO
xcodebuild build -project Cargo.xcodeproj -scheme CargoIOS -sdk iphonesimulator -derivedDataPath build/DerivedDataIOS CODE_SIGNING_ALLOWED=NO
```

To build the Apple TV client (`CargoTVOS`):

```sh
xcodebuild build -project Cargo.xcodeproj -scheme CargoTVOS -sdk appletvsimulator -destination 'generic/platform=tvOS Simulator' -derivedDataPath build/DerivedDataTVOS CODE_SIGNING_ALLOWED=NO
```

## Apple TV Top Shelf architecture

The Top Shelf row displays up to 20 titles: titles playing or paused on any Cargo screen, then Continue Watching, then Recently Added (the Continue Watching section holds 2 titles, playing ones first), using `cargo://title?id=` and `cargo://play?id=` deep links. A movie or show appears as a poster. A YouTube video appears with its thumbnail in the 16:9 shape. A local video does not appear: its thumbnail is on the resident over plain HTTP, and the extension holds no token.

- Each time the `CargoTVOS` snapshot refreshes, it writes `topshelf.json` inside `Library/Caches` in the App Group container (`group.app.cargo.CargoTVOS`) and asks tvOS to reload Top Shelf. (tvOS permits writes under `Library/Caches` only, not the container root.)
- The `CargoTVOSTopShelf` extension uses XcodeGen type `app-extension` (linking `_NSExtensionMain`; `tv-app-extension` links legacy `_TVExtensionMain`, which tvOS 26 ignores). It reads only `topshelf.json`, makes no network requests, and holds no token. If the cache is empty, tvOS displays the static Top Shelf asset.
- Resident credentials stay in the shared Keychain access group (`$(AppIdentifierPrefix)app.cargo.CargoTVOS.shared`).
- Signed device builds need the App Groups capability enabled on both App IDs (`app.cargo.CargoTVOS` and `app.cargo.CargoTVOS.TopShelf`), which automatic signing registers.

## Signed local install

For a signed Mac install at `~/Applications/Cargo.app`, set your Apple Development team in [project.yml](../project.yml) and run:

```sh
./scripts/build-app.sh
```

Before quitting Cargo to reinstall, `./scripts/build-app.sh` checks `cargoctl players` and `cargoctl streams` so an active stream is not interrupted silently (`--force` skips the check). Keep the signing identity and install path stable so macOS retains Keychain and folder permissions across rebuilds. `./scripts/build-app.sh` also installs the `cargoctl` and `cargo-mcp` wrapper scripts into `~/.local/bin` pointing at the installed `Cargo.app` binary.

To build and install signed companion apps onto paired devices:

```sh
./scripts/install-ios.sh <paired-device>
./scripts/install-tvos.sh <paired-device>
```

## Mac widget

`CargoMacWidget` is a WidgetKit extension (XcodeGen type `app-extension`, embedded in `Cargo`). A WidgetKit extension must be sandboxed, so it cannot reach the resident or its token. The Mac app writes `now-playing.json` into the App Group container `$(CARGO_APP_GROUP)` (`992N457T8D.app.cargo.shared`, set in `project.yml`) (at most once every 5 seconds, and only when the rows change) and asks WidgetKit to reload. The widget reads that file and makes no request. Both Info.plists carry the group in the `CargoAppGroup` key, so the entitlement and the code name one group. The release workflow signs `Contents/PlugIns` with Developer ID and keeps each extension's entitlements. The Mac app itself stays unsandboxed.

## Unattended resident checklist

The resident runs for days with nobody at the Mac. Run these checks by hand after a release that changes the
resident, the remote API or the library volume code. Each check has the command that shows the result.

1. **Launch at login.** Turn it on in Settings, log out and log in. Run `cargoctl status` within a minute: it answers
   and shows the build you expect.
2. **A night with no user.** Leave the Mac alone with the screen locked for a night. In the morning, run
   `cargoctl status` and `cargoctl logs 600`. The log has no crash and no repeated error, and `counts.transfers`
   and `counts.jobs` moved on.
3. **Sleep and wake.** Put the Mac to sleep, wake it, then run `cargoctl status` and `cargoctl players`. The resident
   answers, and a paired screen shows again under `cargoctl devices`.
4. **Library SSD unmounted and mounted again.** Eject the library volume and run `cargoctl disk`. Mount it again and run
   `cargoctl disk` again. After the mount, the library volume and the cache sizes show again, and `cargoctl library find <title>`
   lists titles.
5. **Rotate the shared token.** Click Rotate on the shared token in Settings > Network and access. An old client that uses the shared
   token gets 401. Run `cargoctl devices paired`: every paired device is still listed, and each one still connects.

The route table that backs these checks is `Tests/CargoTests/RemoteRouteContractTests.swift`. A new route needs a row
there, or that test fails.

## Developer notes

- [Working on Cargo (AGENTS.md)](../AGENTS.md): build rules, traps, shared title logic, and feature-map checks
- [Milestones (docs/MILESTONES.md)](MILESTONES.md): active factory milestone order
- [Product plan (PLAN.md)](../PLAN.md): initial build milestone log and surface boundaries
- [Build issues (BUILD_ISSUES.md)](../BUILD_ISSUES.md): known platform risks and architecture notes
- [Changelog (CHANGELOG.md)](../CHANGELOG.md): release history
- [Security (SECURITY.md)](../SECURITY.md): reporting security issues
