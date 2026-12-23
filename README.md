# Backked

Backked is an iOS tweak plus helper daemon that backs up and restores a jailbroken device's **installed tweak package list**, **APT sources**, and **tweak preference property lists**. On Sileo and Zebra it injects a Backked browser directly into the app.

- Sileo repository: <https://dung-x.github.io/dungxrepo/>
- Source repository: <https://github.com/dung-x/Backked>
- Supported layouts: **rootful**, **rootless** (`/var/jb`), and **RootHide** (`roothide`)
- Minimum deployment target: iOS 12 (Objective-C + UIKit + Foundation only; no Swift, SwiftUI, Combine, or SF Symbols)
- Built architectures: `arm64` (packages use `iphoneos-arm`, `iphoneos-arm64`, or `iphoneos-arm64e` as required by each layout)

> **Important:** CI builds, signs, packages, and verifies the package contents, but the UI injection, XPC helper, launchd startup, and restore flows have **not been runtime-tested on physical devices** in this environment. "Every device" cannot be claimed without device QA across iOS 12+, rootful/rootless/RootHide jailbreaks, arm64 and arm64e hardware, and Sileo/Zebra versions.

## Add to Sileo / Zebra

Add this repository URL in Sileo or Zebra:

```text
https://dung-x.github.io/dungxrepo/
```

Then install the variant matching your jailbreak:

| Jailbreak layout | Package | Architecture |
| --- | --- | --- |
| Rootful | `com.backked.backked` (Backked) | `iphoneos-arm` |
| Rootless (`/var/jb`) | `com.backked.backked-rootless` (Backked (Rootless)) | `iphoneos-arm64` |
| RootHide (`roothide`) | `com.backked.backked-roothide` (Backked (RootHide)) | `iphoneos-arm64e` |

The package depends on `mobilesubstrate` (the MobileSubstrate-compatible injection layer provided by your jailbreak). Install only the variant that matches your bootstrap layout; do not install multiple variants together.

## Features

- **Backups include only metadata and preferences** — installed package names/versions, APT source entries, and tweak preference `.plist` files. `.deb` payloads are not included by default.
- **Safe default selection** — preference domains matched to installed tweak packages are selected; unmatched and sensitive domains (for example Apple/system and account-related containers) are shown separately and left deselected.
- **Restore with review and safety snapshots** — archives are validated before restore, current APT sources and preferences are snapshotted, missing APT source files are added as `backked-restore-*.list`, packages are installed/reinstalled through `apt-get`, preferences are restored, and Respring is offered.
- **Sileo and Zebra integration** — a MobileSubstrate dylib injects a Backked tab/button into Sileo and Zebra for browsing, creating, exporting, and restoring archives.
- **Helper daemon (`backkedd`)** — performs privileged archive, APT, and restore work over a typed XPC interface with a client allowlist (Sileo, Zebra, and `backked-cli`). It exposes no arbitrary root command API.
- **CLI (`backked-cli`)** — scriptable access to the daemon for scanning, exporting, inspecting, restoring, deleting, and Respringing.

## Privacy warning

**Backked v1 archives are plain, unencrypted local files.** A backup can contain account names, license keys, device identifiers, or other personal data from tweak preferences. Backked never uploads backups itself, but anyone who can read a backup file can read its contents. The UI displays this warning and asks for confirmation before creating a backup. Keep backups somewhere private and delete old ones you no longer need.

Backups are stored under:

```text
/var/mobile/Library/Application Support/Backked/
├── Backups/            # .backked archives
├── RestoreSnapshots/   # safety snapshots written before restores
└── Staging/            # temporary restore/export staging
```

## Usage in Sileo / Zebra

1. Open Sileo or Zebra after installing Backked (the injected UI is available to the host app process; no separate Home Screen app is required).
2. Open **Backked** from the tab bar or navigation-bar/button entry.
3. **Create Backup**: choose a label, review package/APT source/preference selections, and accept the privacy notice. Unmatched and sensitive preferences stay deselected unless you explicitly enable them.
4. **Archives**: inspect saved backups, export one to a file/sharing sheet, restore it, or delete it.

Changing Backked's own UI requires the host app (Sileo or Zebra) to be relaunched. Respring is offered after a restore.

## CLI

`backked-cli` is installed at `/usr/bin/backked-cli` (rootless: `/var/jb/usr/bin/backked-cli`) and talks to `backkedd` over XPC. Run it as root (`sudo`/root shell via SSH) on the device.

```text
backked-cli ping
backked-cli scan [--json]
backked-cli list [--json]
backked-cli export [--label NAME] [--packages id,id,...] [--settings path,path,...]
                    [--no-settings] [--output FILE] [--json]
backked-cli inspect FILE.backked [--json]
backked-cli restore FILE.backked [--dry-run] [--no-packages] [--no-settings]
                    [--no-sources] [--no-snapshot] [--setting PATH] [--json]
backked-cli delete FILE.backked
backked-cli respring
```

Examples:

```bash
# Check the helper daemon and detected layout
backked-cli ping

# Preview which packages, sources, and preferences would be backed up
backked-cli scan

# Export a backup to a specific path (still a plain local file; keep it private)
backked-cli export --label "Before tweak update" --output /var/mobile/Documents/before.backked

# Validate an archive and show its contents without restoring
backked-cli inspect /var/mobile/Documents/before.backked

# Dry-run a restore, then perform it after reviewing the report
backked-cli restore /var/mobile/Documents/before.backked --dry-run
backked-cli restore /var/mobile/Documents/before.backked
```

## Archive format

A `.backked` archive is a plain ZIP stored only inside the Backked store. It is not an installable `.deb` and is not encrypted. The store validates names, sizes, ZIP safety, JSON structure, and SHA-256 text hashes before restore.

```text
manifest.json          # format, id, createdAt, label, ios, layout, arch, packageManager,
                       # packages, sources, settings, warnings, privacy
packages.txt           # installed package id/version/section metadata
sources.txt            # APT source entries
settings/...           # selected preference plists and App Group preference files
checksums.json         # SHA-256 checksums for text files and settings entries
```

See [docs/BACKUP_FORMAT.md](docs/BACKUP_FORMAT.md) and [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) for details.

## Building

Builds use the [RootHide Theos fork](https://github.com/roothide/theos) pinned by `.github/workflows/build.yml`:

```bash
export THEOS=/path/to/roothide-theos
make clean package FINALPACKAGE=1 DEBUG=0 ARCHS=arm64                     # rootful
make clean package FINALPACKAGE=1 DEBUG=0 ARCHS=arm64 THEOS_PACKAGE_SCHEME=rootless
make clean package FINALPACKAGE=1 DEBUG=0 ARCHS=arm64 THEOS_PACKAGE_SCHEME=roothide
```

For non-rootful builds, copy the matching control template over `control` first:

```bash
cp control.rootful control    # rootful (also the committed default)
cp control.rootless control   # rootless
cp control.roothide control   # RootHide
```

The RootHide Theos fork supplies the `rootless` and `roothide` package schemes, forced package architectures, layout prefixing, and the `libroothide` library used by `backkedd`. The `backkedd` binary is signed with `entitlements/backkedd.entitlements` via `ldid` so it can run as an unsandboxed RootHide helper.

Host-side C core tests can be run on Linux/macOS without Theos:

```bash
bash scripts/test-host.sh
```

## CI and publishing

`.github/workflows/build.yml`:

1. Runs the shared C core tests under AddressSanitizer and UndefinedBehaviorSanitizer on Ubuntu.
2. Builds all three variants on macOS with RootHide Theos.
3. Runs `scripts/verify-package.sh` against each `.deb` to check package name, architecture, layout payload paths, executable permissions, LaunchDaemon plist paths, filter plist bundles, `ldid` entitlements, and `arm64` slices.
4. Uploads per-variant `.deb` artifacts.
5. On `main` (not pull requests), publishes the built `.deb` files to the `dung-x/dungxrepo` Sileo repository, regenerates its `Packages` index and `Release` file, and pushes the change. Publishing uses the `DUNGXREPO_DEPLOY_KEY` repository secret (a write-enabled SSH deploy key on `dung-x/dungxrepo`).

## Repository layout

```text
BackkedUI.plist             # MobileSubstrate filter for Sileo + Zebra
Makefile                    # Theos multi-target build (backkedd, backked-cli, BackkedUI)
control, control.*          # per-variant deb control files (0.1.0-1)
layout/                     # rootful LaunchDaemon + DEBIAN maintainer scripts
layout-rootless/            # rootless launchd/scripts (staged under /var/jb)
layout-roothide/            # RootHide logical-path launchd/scripts
entitlements/               # backkedd signing entitlements
shared/src, shared/include  # portable C core (JSON, ZIP, dpkg, sources, archive)
shared/ios                  # Objective-C layout, prefs, task, daemon client, backup/restore engines
daemon/                     # backkedd XPC service and main
cli/                        # backked-cli
tweak/                      # injector constructor
ui/                         # UIKit UI injected into Sileo/Zebra
tests/                      # host C core tests
scripts/                    # host test and package verification scripts
docs/                       # architecture and archive format notes
```

## Security notes

- The daemon accepts only typed XPC operations (ping, scan, create/save/list/load/delete archive, restore, respring) from allowed client processes.
- Archive and restore paths are confined to the Backked store; file names, manifest fields, source entries, and plists are validated in the shared C core / Objective-C engine before use.
- Restore never trusts archive contents for arbitrary filesystem writes outside the store, APT sources directory, and explicitly selected preference locations.
- `backkedd` runs as root with a minimal set of entitlements: `platform-application`, `com.apple.private.security.no-sandbox`, `com.apple.private.security.storage.AppBundles`, and `com.apple.private.security.storage.AppDataContainers`.
- Backked does not encrypt archives in v1 and does not upload them anywhere.
