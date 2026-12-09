#!/usr/bin/env bash
#
# Builds Lanchon REPIT for the i9100 with the LineageOS 24.0 partition layout:
#
#   ./make-repit-zip.sh [output-dir]
#
# Output: i9100-lanchon-repit-LOS-24.0.zip. Flashed in TWRP it repartitions the
# phone to the layout of i9100-LOS-24.0.pit without erasing data, system or
# recovery; see i9100-los24.sh for the layout and what is wiped. Renaming the
# zip changes the sizes the REPIT way (e.g. ...-system=3G-...).
#
# REPIT and Flashize (the zip wrapper, which adds parted) are fetched at fixed
# commits. Needs git and zip.

set -euo pipefail

here="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
out="${1:-$PWD}"

repit_url=https://github.com/Lanchon/REPIT
repit_rev=8824c5af8c41924a0b22251fbb745ec30748e368
flashize_url=https://github.com/Lanchon/Flashize
flashize_rev=38d9073ab1617ebf7781641f3fd8168e3c3b613f

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fetch() {
    git init -q "$work/$1"
    git -C "$work/$1" fetch -q --depth 1 "$2" "$3"
    git -C "$work/$1" checkout -q FETCH_HEAD
}
fetch repit "$repit_url" "$repit_rev"
fetch flashize "$flashize_url" "$flashize_rev"

r="$work/repit"
script="$work/lanchon-repit-i9100.sh"
{
    # Flashize sets LD_LIBRARY_PATH to "<its bin>:$LD_LIBRARY_PATH"; TWRP has
    # none, and the empty entry makes the linker warn on every command.
    echo 'LD_LIBRARY_PATH="${LD_LIBRARY_PATH%:}"; export LD_LIBRARY_PATH'
    cat "$r/repit.sh"; echo
    cat "$r/repit-par-tools.sh"; echo
    cat "$r/repit-fs-ext4.sh"; echo
    cat "$r/repit-fs-vfat.sh"; echo
    cat "$r/repit-fs-f2fs.sh"; echo
    cat "$r/repit-fs-swap.sh"; echo
    cat "$r/repit-fs-raw.sh"; echo
    cat "$r/device/galaxy-s2/common.sh"; echo
    cat "$r/device/galaxy-s2/exynos-4210/i9100.sh"; echo
    cat "$here/i9100-los24.sh"; echo
    echo "#####################################################"
    echo
    echo "deviceName=i9100"
    echo
    echo 'main "$@"'
} > "$script"

mkdir -p "$out"
out="$(cd -- "$out" && pwd)"
zip="$out/i9100-lanchon-repit-LOS-24.0.zip"
rm -f "$zip"

# Log next to the zip on the phone (<zip>.log), like the stock REPIT builds.
"$work/flashize/flashize-env" "$script" "$r/env/arm.zip" "$zip" /tmp/lanchon-repit.log >/dev/null

echo "$zip"
