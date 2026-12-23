# Backked archive format

A `.backked` file is a plain ZIP archive stored in the Backked store. It is not encrypted and is not a Debian package. The archive intentionally contains **no `.deb` payloads** by default.

## ZIP entries

```text
manifest.json        required, JSON object
packages.txt         required, text (package list)
sources.txt          required, text (APT source entries)
settings/            optional directory with preference plists
checksums.json       required, JSON object with SHA-256 hashes
```

All paths are relative ZIP paths. The reader rejects absolute paths, `..` components, backslashes, duplicate entries, oversized entries/archives, and entries outside the expected set/prefixes.

## manifest.json

Required canonical fields:

| Field | Type | Meaning |
| --- | --- | --- |
| `format` | integer | Archive format version (`1`) |
| `id` | string | Unique archive identifier (UUID) |
| `createdAt` | string | ISO-8601 creation timestamp (UTC) |
| `label` | string | User-visible label |
| `ios` | string | iOS version string reported by the device |
| `layout` | string | `rootful`, `rootless`, or `roothide` |
| `arch` | string | Package architecture: `iphoneos-arm`, `iphoneos-arm64`, `iphoneos-arm64e` |
| `packageManager` | string | Source package manager identifier |
| `packages` | array | Selected package entries (`id`, `version`, `architecture`, `role`, `manual`, `selected`, optional `source`) |
| `sources` | array | Selected APT source entries (`type`, `uri`, `suite`, optional `options`, `components`) |
| `settings` | array | Selected preference entries (`kind`: `tweak-prefs` or `app-group`, `domain`, optional `groupId`, `archivePath`, `size`, `sha256`, optional `matchedPackage`, `sensitive`, `selected`) |
| `warnings` | array of strings | Non-fatal warnings recorded during backup |
| `privacy` | string | `plain-local` with v1 archives |

For compatibility with early test builds, the C validator also accepts legacy aliases `iosVersion` (for `ios`), `jailbreak` (for `layout`), and `architecture` (for `arch`).

## packages.txt

One selected package per line in `package=version` form (for example `com.example.tweak=1.2.3`). The daemon/restore engine validates package identifiers and versions before using them with `apt-get`.

## sources.txt

APT source lines in either one-line format:

```text
deb [arch=iphoneos-arm64] https://repo.example/ ./ stable
```

or serialized deb822 (`Types:`, `URIs:`, `Suites:`, `Components:`, `Enabled:`) entries. `manifest.json` stores parsed source objects; `sources.txt` stores the human-readable lines. Only safe `deb` entries are accepted; restore adds missing entries into a dedicated `backked-restore-<id>.list` file rather than rewriting existing sources.

## settings/…

Preference files selected by the user, stored with their semantic domain paths preserved under `settings/`:

- `settings/tweak-prefs/<domain>.plist`
- `settings/app-groups/<group-id>/<domain>.plist`

Apple/system domains (`com.apple.*`, `.GlobalPreferences`, `NSGlobalDomain`) and Backked's own domains are rejected from archives. Unmatched and sensitive domains are shown separately and deselected by default in the UI. Each settings entry in `manifest.json` records the archive path, kind, domain, optional group ID, size, and SHA-256 checksum.

## checksums.json

```json
{
  "algorithm": "sha256",
  "files": {
    "manifest.json": "<lowercase 64-hex sha256 of manifest.json>",
    "packages.txt": "<lowercase 64-hex sha256 of packages.txt>",
    "sources.txt": "<lowercase 64-hex sha256 of sources.txt>",
    "settings/tweak-prefs/<domain>.plist": "<lowercase 64-hex sha256>"
  }
}
```

All entries in `files` (manifest, text payloads, and settings blobs) are verified against their SHA-256 hashes; settings entries are also checked against the `size`/`sha256` recorded in the manifest. All checks run before a restore plan is built or any device state is changed.

## Store paths

Archives accepted by the daemon must be basename-only names ending in `.backked` (letters, digits, dashes, dots) and are confined to:

```text
/var/mobile/Library/Application Support/Backked/Backups/
```

Restore snapshots are written to `RestoreSnapshots/`; staging uses `Staging/`.

## Privacy

An archive can contain sensitive preference values (tokens, account names, license keys). V1 does not encrypt archives. Users are warned in the UI, and the CLI prints a reminder when exporting. Treat `.backked` files as private local data.
