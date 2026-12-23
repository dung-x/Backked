#!/usr/bin/env bash
set -euo pipefail

variant="${1:-}"
deb="${2:-}"
if [[ -z "$variant" || -z "$deb" || ! -f "$deb" ]]; then
    echo "usage: $0 <rootful|rootless|roothide> <path-to-deb>" >&2
    exit 2
fi

case "$variant" in
    rootful)
        prefix=""
        expected_arch="iphoneos-arm"
        expected_package="com.backked.backked"
        expected_program="/usr/libexec/backkedd"
        ;;
    rootless)
        prefix="var/jb/"
        expected_arch="iphoneos-arm64"
        expected_package="com.backked.backked-rootless"
        expected_program="/var/jb/usr/libexec/backkedd"
        ;;
    roothide)
        prefix=""
        expected_arch="iphoneos-arm64e"
        expected_package="com.backked.backked-roothide"
        expected_program="/usr/libexec/backkedd"
        ;;
    *)
        echo "unknown variant: $variant" >&2
        exit 2
        ;;
esac

fail() {
    echo "verify-package ($variant): $*" >&2
    exit 1
}

command -v dpkg-deb >/dev/null 2>&1 || fail "dpkg-deb is required"
command -v python3 >/dev/null 2>&1 || fail "python3 is required"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
dpkg-deb -x "$deb" "$work/root"
dpkg-deb -e "$deb" "$work/control"

pkg="$(dpkg-deb -f "$deb" Package)"
arch="$(dpkg-deb -f "$deb" Architecture)"
version="$(dpkg-deb -f "$deb" Version)"
[[ "$pkg" == "$expected_package" ]] || fail "package is $pkg, expected $expected_package"
[[ "$arch" == "$expected_arch" ]] || fail "architecture is $arch, expected $expected_arch"
[[ -n "$version" ]] || fail "missing Version"
echo "package=$pkg version=$version arch=$arch"

required_files=(
    "usr/libexec/backkedd"
    "usr/bin/backked-cli"
    "Library/MobileSubstrate/DynamicLibraries/BackkedUI.dylib"
    "Library/MobileSubstrate/DynamicLibraries/BackkedUI.plist"
    "Library/LaunchDaemons/com.backked.daemon.plist"
)
for rel in "${required_files[@]}"; do
    path="$work/root/${prefix}${rel}"
    [[ -f "$path" ]] || fail "missing ${prefix}${rel}"
done

for bin in "usr/libexec/backkedd" "usr/bin/backked-cli"; do
    path="$work/root/${prefix}${bin}"
    [[ -x "$path" ]] || fail "${prefix}${bin} is not executable"
    [[ -x "$path" ]] && [[ ! -u "$path" ]] || fail "${prefix}${bin} must not be setuid"
done

if [[ "$variant" == "rootless" ]]; then
    [[ ! -e "$work/root/usr/libexec/backkedd" ]] || fail "rootless payload leaked to /usr/libexec"
    [[ ! -e "$work/root/Library" ]] || fail "rootless payload leaked to /Library"
else
    [[ ! -e "$work/root/var/jb" ]] || fail "$variant payload unexpectedly contains /var/jb"
fi

[[ -x "$work/control/postinst" ]] || fail "missing executable DEBIAN/postinst"
[[ -x "$work/control/prerm" ]] || fail "missing executable DEBIAN/prerm"

python3 - "$work" "$prefix" "$expected_program" <<'PY'
import plistlib
import sys
from pathlib import Path

work = Path(sys.argv[1])
prefix = sys.argv[2]
expected_program = sys.argv[3]

launchd = work / "root" / (prefix + "Library/LaunchDaemons/com.backked.daemon.plist")
with launchd.open("rb") as fh:
    info = plistlib.load(fh)
assert info.get("Label") == "com.backked.daemon", info
assert info.get("Program") == expected_program, info
assert info.get("ProgramArguments") == [expected_program], info
assert info.get("MachServices", {}).get("com.backked.daemon") is True, info
assert info.get("RunAtLoad") is True, info

filt = work / "root" / (prefix + "Library/MobileSubstrate/DynamicLibraries/BackkedUI.plist")
with filt.open("rb") as fh:
    filter_info = plistlib.load(fh)
bundles = set(filter_info.get("Filter", {}).get("Bundles", []))
assert {"org.coolstar.SileoStore", "xyz.willy.Zebra"} <= bundles, filter_info
print("plists ok")
PY

if command -v ldid >/dev/null 2>&1; then
    ents="$(ldid -e "$work/root/${prefix}usr/libexec/backkedd")"
    for key in platform-application com.apple.private.security.no-sandbox \
               com.apple.private.security.storage.AppBundles com.apple.private.security.storage.AppDataContainers; do
        grep -q "$key" <<<"$ents" || fail "backkedd missing entitlement $key"
    done
    echo "backkedd entitlements ok"
fi

if command -v lipo >/dev/null 2>&1; then
    for bin in "usr/libexec/backkedd" "usr/bin/backked-cli" "Library/MobileSubstrate/DynamicLibraries/BackkedUI.dylib"; do
        archs="$(lipo -archs "$work/root/${prefix}${bin}" 2>/dev/null || true)"
        [[ " $archs " == *" arm64 "* ]] || fail "${prefix}${bin} is missing the arm64 slice (got: ${archs:-none})"
    done
    echo "mach-o slices ok"
fi

echo "verify-package ($variant): OK"
