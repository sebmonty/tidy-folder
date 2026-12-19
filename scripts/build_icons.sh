#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
tmp="$(mktemp -d "${TMPDIR:-/tmp}/tidy-icons.XXXXXXXX")"
trap 'rm -rf "$tmp"' EXIT
icons="$tmp/TidyFolder.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
    for scale in 1 2; do
        suffix=""
        if [[ "$scale" == 2 ]]; then suffix="@2x"; fi
        sips -Z "$((size * scale))" Branding/TidyFolder.png \
            --out "$icons/icon_${size}x${size}${suffix}.png" >/dev/null
    done
done
iconutil -c icns "$icons" -o Branding/TidyFolder.icns

# Windows can embed PNG frames directly in an ICO directory.
swift - "$icons" <<'SWIFT'
import Foundation

let directory = URL(fileURLWithPath: CommandLine.arguments[1])
let sizes = [16, 32, 64, 128, 256]
var header = Data([0, 0, 1, 0, UInt8(sizes.count), 0])
var payload = Data()
func appendWord(_ value: Int) {
    withUnsafeBytes(of: UInt32(value).littleEndian) { header.append(contentsOf: $0) }
}
for size in sizes {
    let name = size == 64 ? "icon_32x32@2x.png" : "icon_\(size)x\(size).png"
    let frame = try Data(contentsOf: directory.appendingPathComponent(name))
    let dim = UInt8(size == 256 ? 0 : size)
    header.append(contentsOf: [dim, dim, 0, 0, 1, 0, 32, 0])
    appendWord(frame.count)
    appendWord(6 + 16 * sizes.count + payload.count)
    payload.append(frame)
}
try (header + payload).write(to: URL(fileURLWithPath: "Windows/TidyFolder.ico"), options: .atomic)
SWIFT
