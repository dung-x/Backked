# Architecture

Backked has three executables plus one injected dylib:

| Target | Install path | Purpose |
| --- | --- | --- |
| `backkedd` | `/usr/libexec/backkedd` | Root LaunchDaemon owning the backup store and privileged restore work |
| `backked-cli` | `/usr/bin/backked-cli` | XPC client for scripting |
| `BackkedUI.dylib` | `/Library/MobileSubstrate/DynamicLibraries/BackkedUI.dylib` | Injected into Sileo (`org.coolstar.SileoStore`) and Zebra (`xyz.willy.Zebra`) |
| `BackkedUI.plist` | `/Library/MobileSubstrate/DynamicLibraries/BackkedUI.plist` | MobileSubstrate filter plist |

On rootless, all paths are staged under `/var/jb`. On RootHide, payload paths are logical jbroot paths and `backkedd` uses `libroothide` (`jbroot()`) to resolve jbroot paths for system APIs and to run bootstrap tools. The LaunchDaemon plist uses the logical `/usr/libexec/backkedd` path on RootHide.

## Components

### Shared C core (`shared/src`, `shared/include`)

Portable C11/POSIX code compiled directly into the tools and tested on the host with ASan/UBSan:

- `bk_util` — buffers, trimming, atomic file writes, path helpers, ISO-8601 timestamps, SHA-256.
- `bk_json` — minimal JSON parser/serializer.
- `bk_zip` — custom ZIP reader/writer with CRC32 (no zlib dependency).
- `bk_dpkg` — dpkg status parsing and package classification (tweak/system/theme/etc.).
- `bk_sources` — APT one-line and deb822 sources parsing and validation.
- `bk_archive` — `.backked` archive writing/validation, manifest checks, checksum verification.

### Objective-C support (`shared/ios`)

- `BKLayout` — scheme detection (`rootful`, `rootless`, `roothide`), bootstrap paths, dpkg/APT paths, preference and App Group discovery, persistent store paths.
- `BKPreferences` — preference plist discovery, classification (matched/unmatched/sensitive), safe read/write.
- `BKTask` — fixed-path `posix_spawn` runner for bootstrap tools (`apt-get`, `apt-cache`, `killall`) with sanitized environment.
- `BKBackupService` — scans packages/sources/preferences, builds manifest and `.backked` archive.
- `BKRestoreEngine` — validates archive, creates restore preview/plan, snapshots sources/settings, adds missing APT source lists, runs apt-get update/install through the daemon, restores selected preferences, and offers Respring.
- `BKDaemonProtocol` / `BKDaemonClient` — typed XPC protocol and client using `NSXPCConnectionPrivileged`.

### Daemon (`daemon`)

`backkedd` runs as root from a LaunchDaemon (`com.backked.daemon`) and advertises Mach service `com.backked.daemon`. It exports only `BKDaemonProtocol` methods: `ping`, `scanBackup`, `createBackup`, archive save/list/load/delete, `restoreArchiveData`, and `respring`.

Client allowlist: `proc_pidpath()` must identify Sileo (`/Sileo.app/`), Zebra (`/Zebra.app/`), or `backked-cli`. Other processes are rejected and logged.

Entitlements (`entitlements/backkedd.entitlements`):

- `platform-application`
- `com.apple.private.security.no-sandbox`
- `com.apple.private.security.storage.AppBundles`
- `com.apple.private.security.storage.AppDataContainers`

### UI (`ui`, `tweak`)

`BackkedUI` is injected by MobileSubstrate into Sileo and Zebra. `BKHostInstaller` waits for the host window and adds:

1. A Backked tab when the tab bar has fewer than five items,
2. a navigation-bar Backked button when the tab bar is full, or
3. a floating Backked button as a fallback.

The UI uses Objective-C, UIKit, and Foundation only (plus QuartzCore for `CALayer`), keeping iOS 12 compatibility. It communicates with `backkedd` via `BKDaemonClient`.

### CLI (`cli`)

`backked-cli` links `BKDaemonClient` plus the shared C core (for archive inspection/validation). Commands: `ping`, `scan`, `list`, `export`, `inspect`, `restore`, `delete`, `respring`.

## Backup store

Store root (real rootfs path): `/var/mobile/Library/Application Support/Backked`

- `Backups/` — saved `.backked` archives created by the daemon.
- `RestoreSnapshots/` — snapshots of current APT sources and preferences taken before a restore.
- `Staging/` — temporary staging directories for restore/inspection/export.

All archive names and extracted paths are validated to stay inside the store: basenames only, `.backked` suffix, no path separators, no `..`, and ZIP entries are checked for zip-slip and size limits.

## Restore flow

1. Validate `.backked` archive (manifest schema, package/source/preference lists, checksums, ZIP safety).
2. Build a restore plan and preview (dry-run available in UI/CLI).
3. Snapshot current APT sources and preference files into `RestoreSnapshots/`.
4. Add missing APT source entries via `etc/apt/sources.list.d/backked-restore-<snapshot>.list` (validated one-line entries).
5. Run `apt-get update` and `apt-get install`/`--reinstall` through the daemon for selected packages, unless packages are disabled.
6. Restore selected preference plists into their scheme-appropriate preference locations.
7. Offer/execute Respring if requested.

## Build and packaging matrix

| Scheme | Layout dir | Payload prefix | Control | Package architecture |
| --- | --- | --- | --- | --- |
| rootful (default) | `layout` | `/` | `control.rootful` → `control` | `iphoneos-arm` |
| `rootless` | `layout-rootless` | `/var/jb` | `control.rootless` → `control` | `iphoneos-arm64` (forced by Theos scheme module) |
| `roothide` | `layout-roothide` | logical jbroot paths | `control.roothide` → `control` | `iphoneos-arm64e` (forced by Theos scheme module) |

`BackkedUI` filter plist must live at the project root as `BackkedUI.plist` (Theos looks for `<TWEAK_NAME>.plist` or `Filter.plist` there). LaunchDaemon plists live inside each layout:

- rootful: `layout/Library/LaunchDaemons/com.backked.daemon.plist`, Program `/usr/libexec/backkedd`
- rootless: `layout-rootless/Library/LaunchDaemons/com.backked.daemon.plist`, Program `/var/jb/usr/libexec/backkedd` (staged at `/var/jb/Library/LaunchDaemons/...`)
- RootHide: `layout-roothide/Library/LaunchDaemons/com.backked.daemon.plist`, logical Program `/usr/libexec/backkedd`

`postinst`/`prerm` load/unload the LaunchDaemon via `launchctl` using scheme-appropriate paths.

## Known limitations / QA caveats

- No physical-device runtime testing has been done here. XPC allowlisting, launchd loading (especially RootHide logical paths), Sileo/Zebra UI injection across versions, and apt restore behavior should be tested on real devices for each layout.
- Binaries are built `arm64` only; packages are `iphoneos-arm64e` on RootHide. Apple Silicon arm64e devices execute arm64 slices, but this should be validated on RootHide hardware.
- Backked v1 archives are unencrypted plain files with a privacy warning; no cloud sync/encryption is provided.
- GitHub Actions artifact publishing to `dungxrepo` requires the `DUNGXREPO_DEPLOY_KEY` secret in the Backked repository.
