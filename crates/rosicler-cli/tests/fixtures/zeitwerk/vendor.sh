#!/usr/bin/env bash
#
# Vendor upstream Zeitwerk, and the gems its test suite runs on, for
# `tests/zeitwerk.rs` (#130):
#
#   crates/rosicler-cli/tests/fixtures/zeitwerk/vendor.sh           re-vendor, overwriting upstream's files
#   crates/rosicler-cli/tests/fixtures/zeitwerk/vendor.sh --check   fail if anything vendored differs from upstream
#
# `app/lib/`, `app/test/` and `app/MIT-LICENSE` are Zeitwerk's own, verbatim,
# from the source archive GitHub serves for the release's tag (its packaged gem
# does not carry the suite), checked against the SHA-256 below. The `.gem`s go
# to `../install/gems/`, each checked against the SHA-256 rubygems.org lists.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gems_dir="$here/../install/gems"
# The version the Rails 8.1 lockfile fixture locks (`../lockfile/cases/rails`),
# whose tag is commit 607973fc0bd8c3131d1651d2558ebcd006dbf69b.
version="2.8.3"
source_sha256="a902312092acaa336907801f8efd91df35455b2481d7a0a75d758dcbd5f31db4"
# What `app/test/test_helper.rb` requires, and what that requires: minitest at
# the version the same lockfile locks.
gems="
minitest-6.1.0 ff373595aa8888631e8a5463986a76b3845346ae6d7fa46e139c1633d418076e
minitest-focus-1.4.1 394517cbe2dcb2d992d8ffc41a3b2b6315777a4daa69239de4fefe7110dd810e
minitest-mock-5.27.0 7040ed7185417a966920987eaa6eaf1be4ea1fc5b25bb03ff4703f98564a55b0
minitest-proveit-1.0.1 d3e741695d012c935b7b8c9b5512e6f5e1335ecd94a2d4de559c688773190721
minitest-reporters-1.8.0 8ce5280fb73ad3178ae525454df169b6f28c1b38b1d088ea91815d3a370ba384
ansi-1.6.1 0465a830a375a15f513096d7bbc1ff9fd49e5db94b6c598e5c25e63d1f3e55a9
warning-1.6.0 a49cdfae19fb77d19afff2efbe45f8ab759e9cd25b4e4ce2c79dbaf46bdb6c9e
"

sha256() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -sSfL -o "$tmp/source.tar.gz" "https://github.com/fxn/zeitwerk/archive/refs/tags/v$version.tar.gz"
if [[ "$(sha256 "$tmp/source.tar.gz")" != "$source_sha256" ]]; then
  echo "vendor.sh: zeitwerk v$version's source archive is not the one its checksum names" >&2
  exit 1
fi
mkdir -p "$tmp/app"
tar -xzf "$tmp/source.tar.gz" -C "$tmp/app" --strip-components=1 \
  "zeitwerk-$version/lib" "zeitwerk-$version/test" "zeitwerk-$version/MIT-LICENSE"

if [[ "${1:-}" == "--check" ]]; then
  status=0
  if ! diff -r "$tmp/app" "$here/app" >&2; then
    echo "vendor.sh: the zeitwerk fixture's app/ differs from upstream zeitwerk $version's" >&2
    status=1
  fi
  while read -r gem checksum; do
    [[ -z "$gem" ]] && continue
    if [[ "$(sha256 "$gems_dir/$gem.gem")" != "$checksum" ]]; then
      echo "vendor.sh: $gem.gem is not the gem its checksum names" >&2
      status=1
    fi
  done <<<"$gems"
  [[ $status -eq 0 ]] && echo "the zeitwerk fixture's app/ is upstream zeitwerk $version's, and its gems rubygems.org's"
  exit $status
fi

rm -rf "$here/app"
cp -R "$tmp/app" "$here/app"
while read -r gem checksum; do
  [[ -z "$gem" || -f "$gems_dir/$gem.gem" ]] && continue
  curl -sSfL -o "$tmp/$gem.gem" "https://rubygems.org/gems/$gem.gem"
  if [[ "$(sha256 "$tmp/$gem.gem")" != "$checksum" ]]; then
    echo "vendor.sh: $gem.gem is not the gem its checksum names" >&2
    exit 1
  fi
  cp "$tmp/$gem.gem" "$gems_dir/"
done <<<"$gems"
echo "vendored upstream zeitwerk $version's lib/, test/ and license, and the gems its suite runs on"
