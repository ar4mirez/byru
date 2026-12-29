#!/usr/bin/env bash
#
# Vendor Unicode's own conformance data for `tests/unicode.rs` (#130):
#
#   crates/rosicler-cli/tests/fixtures/unicode/vendor.sh           re-vendor, overwriting the copies
#   crates/rosicler-cli/tests/fixtures/unicode/vendor.sh --check   fail if a copy differs from upstream
#
# `ucd/` holds the files verbatim, for the version of Unicode the engine's
# tables are made from (`Encoding::UNICODE_VERSION` in `core/encoding.rb`).

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
version="17.0.0"
base="https://www.unicode.org/Public/$version/ucd"
# The published files of a version do not change; its license text does, in the
# copyright years, so that one is held to its checksum and not fetched again.
files="
NormalizationTest.txt $base/NormalizationTest.txt 5019ffd530751a741900c849c0e010332f142a3612234639bd200b82138a87db
GraphemeBreakTest.txt $base/auxiliary/GraphemeBreakTest.txt e2d134d2c52919bace503ebb6a551c1855fe1a1faec18478c78fff254a1793ec
"
license_sha256="e7a93b009565cfce55919a381437ac4db883e9da2126fa28b91d12732bc53d96"

sha256() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }

if ! grep -q "UNICODE_VERSION = \"$version\"" "$here/../../../../../core/encoding.rb"; then
  echo "vendor.sh: core/encoding.rb names another version of Unicode than $version" >&2
  exit 1
fi

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
status=0
if [[ "$(sha256 "$here/ucd/LICENSE.txt")" != "$license_sha256" ]]; then
  echo "vendor.sh: ucd/LICENSE.txt is not the text its checksum names" >&2
  status=1
fi
while read -r name url checksum; do
  [[ -z "$name" ]] && continue
  curl -sSfL --retry 3 -o "$tmp/$name" "$url"
  if [[ "$(sha256 "$tmp/$name")" != "$checksum" ]]; then
    echo "vendor.sh: $url is not the file its checksum names" >&2
    exit 1
  fi
  if [[ "${1:-}" != "--check" ]]; then
    cp "$tmp/$name" "$here/ucd/$name"
  elif ! cmp "$tmp/$name" "$here/ucd/$name" >&2; then
    echo "vendor.sh: ucd/$name differs from Unicode $version's" >&2
    status=1
  fi
done <<<"$files"
[[ $status -eq 0 ]] && echo "ucd/ is Unicode $version's conformance data"
exit $status
