#!/usr/bin/env bash
#
# Vendor upstream Active Support, and the gems its test suite runs on, for
# `tests/activesupport.rs` (#130):
#
#   crates/rosicler-cli/tests/fixtures/activesupport/vendor.sh           re-vendor, overwriting upstream's files
#   crates/rosicler-cli/tests/fixtures/activesupport/vendor.sh --check   fail if anything vendored differs from upstream
#
# `app/` holds Rails' own files, verbatim, from the source archive GitHub
# serves for the release's tag (the packaged gem does not carry the suite),
# checked against the SHA-256 below: Active Support's `lib/`, `test/` and
# `MIT-LICENSE`, and the files of Rails' `tools/` and `railties/` the suite
# requires. The `.gem`s go to `../install/gems/`, each checked against the SHA-256
# rubygems.org lists.

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
gems_dir="$here/../install/gems"
# The tag is commit 3f290b759c8e2ffe7c257951b1255740751355e4.
version="8.1.4.1"
source_sha256="a08256f76b83d174466ac9d7d75816922d5ad69fd03f3a2881cd7957a77fe457"
# What Active Support depends on and its suite requires, at the versions the
# release's own Gemfile.lock has, but concurrent-ruby at the version
# `gems/concurrent-ruby-rosicler` is built from.
gems="
minitest-6.1.0 ff373595aa8888631e8a5463986a76b3845346ae6d7fa46e139c1633d418076e
minitest-mock-5.27.0 7040ed7185417a966920987eaa6eaf1be4ea1fc5b25bb03ff4703f98564a55b0
concurrent-ruby-1.3.8 b2f1be836e968ccc78ccfce277ea79c72a88633f22306782c16ff23fb415d1e1
connection_pool-2.5.5 e54ff92855753df1fd7c59fa04a398833355f27dd14c074f8c83a05f72a716ad
i18n-1.14.8 285778639134865c5e0f6269e0b818256017e8cde89993fdfcbfb64d088824a5
tzinfo-2.0.6 8daf828cc77bcf7d63b0e3bdb6caa47e2272dcfaf4fbfe46f8c3a9df087a829b
rake-13.4.2 cb825b2bd5f1f8e91ca37bddb4b9aaf345551b4731da62949be002fa89283701
drb-2.3.2 14c535ddc25c0a3eebace5b61d30697bd55762d6accf53fa95bca18109e318ef
base64-0.3.0 27337aeabad6ffae05c265c450490628ef3ebd4b67be58257393227588f5a97b
logger-1.7.0 196edec7cc44b66cfb40f9755ce11b392f21f7967696af15d274dde7edff0203
builder-3.3.0 497918d2f9dca528fdca4b88d84e4ef4387256d984b8154e9d5d3fe5a9c8835f
rexml-3.4.4 19e0a2c3425dfbf2d4fc1189747bdb2f849b6c5e74180401b15734bc97b5d142
rack-3.2.6 5ed78e1f73b2e25679bec7d45ee2d4483cc4146eb1be0264fc4d94cb5ef212c2
dalli-4.3.3 ae58aa3442b0d9e129898f56bc6e3a0f8b6149523e723b3eb124a05ae9a2da0c
redis-6.0.0 de71c10edd106986b759ec7ecdd08b63b9c0ee7414a0d0c1da73d31ba2bccda6
redis-client-0.30.1 5151bc5c7bbfe48623732cdae3b900d8a22dc691cc7cdfacfb351ac55116522d
listen-3.10.0 c6e182db62143aeccc2e1960033bebe7445309c7272061979bb098d03760c9d2
rb-inotify-0.11.1 a0a700441239b0ff18eb65e3866236cd78613d6b9f78fea1f9ac47a85e47be6e
"

sha256() { (sha256sum "$1" 2>/dev/null || shasum -a 256 "$1") | cut -d' ' -f1; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
curl -sSfL -o "$tmp/source.tar.gz" "https://github.com/rails/rails/archive/refs/tags/v$version.tar.gz"
if [[ "$(sha256 "$tmp/source.tar.gz")" != "$source_sha256" ]]; then
  echo "vendor.sh: rails v$version's source archive is not the one its checksum names" >&2
  exit 1
fi
mkdir -p "$tmp/app"
tar -xzf "$tmp/source.tar.gz" -C "$tmp/app" --strip-components=1 \
  "rails-$version/activesupport/lib" "rails-$version/activesupport/test" "rails-$version/activesupport/MIT-LICENSE" \
  "rails-$version/tools/strict_warnings.rb" "rails-$version/tools/test_common.rb" \
  "rails-$version/railties/lib/minitest/rails_plugin.rb" "rails-$version/railties/lib/rails/test_unit/reporter.rb" \
  "rails-$version/railties/lib/rails/test_unit/runner.rb" "rails-$version/railties/lib/rails/test_unit/test_parser.rb"

if [[ "${1:-}" == "--check" ]]; then
  status=0
  if ! diff -r "$tmp/app" "$here/app" >&2; then
    echo "vendor.sh: the activesupport fixture's app/ differs from upstream rails $version's" >&2
    status=1
  fi
  while read -r gem checksum; do
    [[ -z "$gem" ]] && continue
    if [[ "$(sha256 "$gems_dir/$gem.gem")" != "$checksum" ]]; then
      echo "vendor.sh: $gem.gem is not the gem its checksum names" >&2
      status=1
    fi
  done <<<"$gems"
  [[ $status -eq 0 ]] && echo "the activesupport fixture's app/ is upstream rails $version's, and its gems rubygems.org's"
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
echo "vendored upstream rails $version's Active Support, its suite and license, and the gems the suite runs on"
