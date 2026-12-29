#!/usr/bin/env bash
#
# Vendor upstream concurrent-ruby into this gem and its test:
#
#   gems/concurrent-ruby-rosicler/vendor.sh           re-vendor, overwriting upstream's files
#   gems/concurrent-ruby-rosicler/vendor.sh --check   fail if anything vendored differs from upstream
#
# `lib/` is the concurrent-ruby gem's own, from the packaged gem at the release
# this gem stands in for, checked against the SHA-256 rubygems.org lists, with
# the patches in `patches/` applied in order and nothing else changed: each
# says what it changes and why. `concurrent_ruby.jar`, which only JRuby loads,
# is left out. `LICENSE-concurrent-ruby` is upstream's `LICENSE.txt`.
#
# concurrent-ruby's test suite is not in its gem, so the specs of the patched
# parts, and what they load, come from the source archive GitHub serves for
# the release's tag, checked against the SHA-256 below, into
# `crates/rosicler-cli/tests/fixtures/concurrent-ruby/app/spec/`, verbatim,
# where `tests/concurrent_ruby.rs` runs them. The one spec there that is not
# the release's is the first patch's own, `synchronized_map_backend_spec.rb`,
# from the same pull request, checked against its SHA-256.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
specs="$here/../../crates/rosicler-cli/tests/fixtures/concurrent-ruby/app/spec"
version="1.3.8"
gem_sha256="b2f1be836e968ccc78ccfce277ea79c72a88633f22306782c16ff23fb415d1e1"
source_sha256="ebe39e7dc15793d24161a04283f2f3ed634a4b4c1fa57ea916adf4dc57de40e3"
vendored_specs=(
  spec_helper.rb
  support/example_group_extensions.rb
  support/threadsafe_test.rb
  concurrent/collection_each_shared.rb
  concurrent/map_spec.rb
  concurrent/set_spec.rb
  concurrent/atomic/fiber_local_var_spec.rb
  concurrent/atomic/lock_local_var_spec.rb
  concurrent/atomic/thread_local_var_spec.rb
)
patch_spec="concurrent/collection/map/synchronized_map_backend_spec.rb"
patch_spec_sha256="118c2967523a59d54bcb00d64cb3d51ac5fbe4ab934b7243834f90dcd62a8321"

sha256() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -sSfL -o "$tmp/concurrent-ruby.gem" "https://rubygems.org/gems/concurrent-ruby-$version.gem"
if [[ "$(sha256 "$tmp/concurrent-ruby.gem")" != "$gem_sha256" ]]; then
  echo "vendor.sh: concurrent-ruby-$version.gem is not the gem its checksum names" >&2
  exit 1
fi
curl -sSfL -o "$tmp/source.tar.gz" \
  "https://github.com/ruby-concurrency/concurrent-ruby/archive/refs/tags/v$version.tar.gz"
if [[ "$(sha256 "$tmp/source.tar.gz")" != "$source_sha256" ]]; then
  echo "vendor.sh: concurrent-ruby v$version's source archive is not the one its checksum names" >&2
  exit 1
fi
mkdir -p "$tmp/gem" "$tmp/data" "$tmp/source" "$tmp/spec"
tar -xf "$tmp/concurrent-ruby.gem" -C "$tmp/gem"
tar -xzf "$tmp/gem/data.tar.gz" -C "$tmp/data" lib LICENSE.txt
tar -xzf "$tmp/source.tar.gz" -C "$tmp/source" --strip-components=1 "concurrent-ruby-$version/spec"
rm "$tmp/data/lib/concurrent-ruby/concurrent/concurrent_ruby.jar"
for patch in "$here"/patches/*.patch; do
  # A patch that no longer applies exactly fails here.
  patch --quiet --directory "$tmp/data" --strip 1 --fuzz 0 --input "$patch"
done
for file in "${vendored_specs[@]}"; do
  mkdir -p "$tmp/spec/$(dirname "$file")"
  cp "$tmp/source/spec/$file" "$tmp/spec/$file"
done

if [[ "${1:-}" == "--check" ]]; then
  status=0
  compare() { # what, upstream dir, vendored dir, file to leave out of the vendored side
    local what="$1" upstream="$2" vendored="$3" skip="${4:-}"
    local theirs mine
    theirs="$(cd "$upstream" && find . -type f | sort)"
    mine="$(cd "$vendored" && find . -type f | grep -vxF "./$skip" | sort)"
    if [[ "$theirs" != "$mine" ]]; then
      echo "vendor.sh: $what has other files than upstream concurrent-ruby $version's:" >&2
      diff <(echo "$theirs") <(echo "$mine") >&2 || true
      status=1
    fi
    while read -r file; do
      if ! cmp -s "$upstream/$file" "$vendored/$file"; then
        echo "vendor.sh: $what/${file#./} differs from upstream concurrent-ruby $version's" >&2
        status=1
      fi
    done <<<"$theirs"
  }
  compare "gems/concurrent-ruby-rosicler/lib, its patches aside," "$tmp/data/lib" "$here/lib"
  compare "crates/rosicler-cli/tests/fixtures/concurrent-ruby/app/spec" "$tmp/spec" "$specs" "$patch_spec"
  if [[ "$(sha256 "$specs/$patch_spec")" != "$patch_spec_sha256" ]]; then
    echo "vendor.sh: $patch_spec is not the one its checksum names" >&2
    status=1
  fi
  if ! cmp -s "$tmp/data/LICENSE.txt" "$here/LICENSE-concurrent-ruby"; then
    echo "vendor.sh: LICENSE-concurrent-ruby differs from upstream concurrent-ruby $version's LICENSE.txt" >&2
    status=1
  fi
  [[ $status -eq 0 ]] && echo "gems/concurrent-ruby-rosicler/lib is upstream concurrent-ruby $version's with patches/ applied, and the concurrent-ruby fixture's spec/ is upstream's"
  exit $status
fi

mkdir -p "$here/lib" "$specs"
cp -R "$tmp/data/lib/." "$here/lib/"
cp "$tmp/data/LICENSE.txt" "$here/LICENSE-concurrent-ruby"
cp -R "$tmp/spec/." "$specs/"
echo "vendored upstream concurrent-ruby $version's lib/, patched, into gems/concurrent-ruby-rosicler and the patched parts' specs into the concurrent-ruby fixture"
