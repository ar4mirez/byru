#!/usr/bin/env bash
#
# Vendor Ruby's pure-Ruby standard library into `stdlib/`.
#
#   scripts/vendor-stdlib.sh           re-vendor, overwriting `stdlib/`
#   scripts/vendor-stdlib.sh --check   fail if `stdlib/` differs from upstream
#
# `stdlib/` is upstream `lib/` flattened to the root, so `stdlib/` is itself a
# `$LOAD_PATH` entry: `stdlib/set.rb`, `stdlib/net/http.rb`. `UPSTREAM` records
# the pins and `LICENSE/` holds the license files; both are written here too,
# so the check covers them. Beside them, `libexec/` holds upstream's
# `libexec/bundle`, Bundler's executable (#71): the binary extracts the
# library to `lib/` and it to `libexec/` next to it, as ruby/ruby has them,
# where `Bundler.setup` looks for the executable it records in
# `BUNDLE_BIN_PATH` (`crates/byru-cli/build.rs`).
#
# Three gems are laid over it the same way. `webrick` (#54) left the standard
# library in Ruby 3.0 but is what the phase 4 milestone serves a Sinatra app
# on. `json` (#55) is a default gem whose Ruby half lives in ruby/ruby's
# `ext/json/lib`, not `lib/`, so it comes from ruby/json at the release Ruby
# bundles; its C half is Byru's, in `lib/json/ext/` (docs/engine.md,
# "Built-in gems"). `io-console` (#110) is the same: its Ruby half,
# `io/console/size.rb`, is in ruby/ruby's `ext/io/console/lib`, and its C half
# is Byru's `lib/io/console.rb`. Each gem's `lib/` lands beside Ruby's, verbatim, at a
# pinned release, and its license in `LICENSE/<gem>/`. No file of one may
# shadow a file of another; the script stops if one would.
#
# Not a `git subtree`: `git subtree add` copies a whole repository, and we want
# one directory out of ruby/ruby. `git subtree split -P lib` could synthesise
# one, but only from a full clone, and the result shares no history with
# upstream, so `git subtree pull` would never merge cleanly. A pinned copy plus
# the drift check below buys everything a subtree would have, for less.
#
# `prism` (#837) is laid over differently: it replaces the copy in Ruby's
# `lib/`. Its Ruby half reads the serialized trees of its own release only,
# byte for byte, so both halves come from one packaged gem on rubygems.org:
# `lib/` here, and the C library, `src/` and `include/`, unmodified, in
# `crates/byru-parse/vendor/prism/`, which that crate builds for
# `require "prism"` alone (#130). Programs are parsed by the ruby-prism
# crate's own copy, of the release Ruby 4.0's syntax needs, and the two need
# not match. The packaged gem and not a git tag, because `node.rb`,
# `serialize.rb`, `node.c` and the other generated files exist only in the
# package. Its `prism/ffi.rb`, the backend for engines without the C
# extension, is left out: Byru's extension is `lib/prism/prism.rb`, embedded,
# and `prism.rb` is patched to load it (see `patch_prism` below).
#
# `fiddle` (#105) is a bundled gem, so it is in neither Ruby's `lib/` nor its
# `ext/`; its Ruby half comes from the packaged gem at the release Ruby 4.0
# bundles, as prism's does, with `fiddle/ffi_backend.rb`, the backend for
# engines without the C extension, left out. Its C half is Byru's
# `lib/fiddle/byru.rb` over `Byru::FFI` (`lib/byru/ffi.rb`), embedded,
# and `fiddle.rb` is patched to load it (see `patch_fiddle`).
#
# `openssl` (#106) is a default gem like json: its Ruby half lives in
# ruby/ruby's `ext/openssl/lib`, so it comes from ruby/openssl at the release
# Ruby bundles. Its C half is Byru's `lib/openssl/byru.rb`, embedded, and
# `openssl.rb` is patched to load it, and to load the Ruby half of each part
# only when that part's C half is there (see `patch_openssl`).
#
# `psych` (#108) is a default gem like json: its Ruby half lives in ruby/ruby's
# `ext/psych/lib`, so it comes from ruby/psych at the release Ruby bundles. Its
# C half is Byru's `lib/psych/byru.rb`, embedded, over libyaml 0.2.5 as
# Rust (`byru-vm/src/psych.rs`), and `psych.rb` is patched to load it (see
# `patch_psych`). `psych_jars.rb`, JRuby's SnakeYAML jars, is left out.
#
# `bigdecimal` (#109) is a bundled gem like fiddle: its Ruby half comes from
# the packaged gem at the release Ruby 4.0 bundles, and its C half is
# Byru's `lib/bigdecimal/byru.rb`, embedded, which `bigdecimal.rb` is
# patched to load (see `patch_bigdecimal`).
#
# json is here twice. An app whose lockfile names json 3 gets that major
# version, whose Ruby half is not the one Ruby bundles, so the packaged gem's
# `lib/` and its licenses are in `gems/json-<version>/`, unmodified and off
# the load path: `byru install` copies them to the app's GEM_HOME
# (`crates/byru-cli/src/builtin_gem.rs`). Its C half is Byru's
# `lib/json/byru/`, embedded.
#
# To bump: edit RUBY_TAG, WEBRICK_TAG, JSON_TAG, JSON3_VERSION (with
# JSON3_SHA256, and the version in `builtin_gem.rs`), IO_CONSOLE_TAG, OPENSSL_TAG,
# PSYCH_TAG, PRISM_VERSION (with PRISM_SHA256), FIDDLE_VERSION (with
# FIDDLE_SHA256) or BIGDECIMAL_VERSION (with BIGDECIMAL_SHA256), run this
# script, commit `stdlib/` and `crates/byru-parse/vendor/` in their own
# commit.

set -euo pipefail

# The language version Byru targets. README.md: "one Ruby language version at
# a time, the latest stable".
RUBY_TAG="v4.0.6"
RUBY_REPO="https://github.com/ruby/ruby.git"

# The gems vendored beside it, at release tags.
WEBRICK_TAG="v1.9.2"
WEBRICK_REPO="https://github.com/ruby/webrick.git"
# The json Ruby 4.0 bundles (ext/json/lib/json/version.rb at RUBY_TAG), so the
# built-in is the version Byru claims to be.
JSON_TAG="v2.18.0"
JSON_REPO="https://github.com/ruby/json.git"
# The json an app that locks json 3 gets, and the package's SHA-256 as
# rubygems.org publishes it.
JSON3_VERSION="3.3.2"
JSON3_SHA256="c0bb984ea82012f44b89384d10769b0898030c1068acc5f1cd1b4f2d7ff17759"
JSON3_URL="https://rubygems.org/downloads/json-$JSON3_VERSION.gem"
# The io-console Ruby 4.0 bundles (its gemspec in ext/io/console at RUBY_TAG).
IO_CONSOLE_TAG="v0.8.2"
IO_CONSOLE_REPO="https://github.com/ruby/io-console.git"
# The openssl Ruby 4.0 bundles (ext/openssl/lib/openssl/version.rb at
# RUBY_TAG).
OPENSSL_TAG="v4.0.2"
OPENSSL_REPO="https://github.com/ruby/openssl.git"
# The psych Ruby 4.0 bundles (ext/psych/lib/psych/versions.rb at RUBY_TAG).
PSYCH_TAG="v5.3.1"
PSYCH_REPO="https://github.com/ruby/psych.git"

# The prism gem `require "prism"` is, and the package's SHA-256 as
# rubygems.org publishes it. Programs are parsed by the ruby-prism crate
# instead, whatever release this is.
PRISM_VERSION="2.3.0"
PRISM_SHA256="1a12f07cfc8627ae13036759d3b02347752badaadd596a2e98b88d12f38d3ad3"
PRISM_URL="https://rubygems.org/downloads/prism-$PRISM_VERSION.gem"

# The fiddle Ruby 4.0 bundles (gems/bundled_gems at RUBY_TAG), and the
# package's SHA-256 as rubygems.org publishes it.
FIDDLE_VERSION="1.1.8"
FIDDLE_SHA256="7fa8ee3627271497f3add5503acdbc3f40b32f610fc1cf49634f083ef3f32eee"
FIDDLE_URL="https://rubygems.org/downloads/fiddle-$FIDDLE_VERSION.gem"

# The bigdecimal Ruby 4.0 bundles (gems/bundled_gems at RUBY_TAG), and the
# package's SHA-256 as rubygems.org publishes it.
BIGDECIMAL_VERSION="4.0.1"
BIGDECIMAL_SHA256="8b07d3d065a9f921c80ceaea7c9d4ae596697295b584c296fe599dd0ad01c4a7"
BIGDECIMAL_URL="https://rubygems.org/downloads/bigdecimal-$BIGDECIMAL_VERSION.gem"

# Bundler's executable, copied to `stdlib/libexec/`.
LIBEXEC_FILES=(bundle)

# Upstream's license files, copied to `stdlib/LICENSE/`. LEGAL is not optional
# paperwork: `lib/` mixes licenses, and LEGAL is the per-file record of which.
LICENSE_FILES=(COPYING COPYING.ja BSDL LEGAL)

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
stdlib="$repo_root/stdlib"
prism_c="$repo_root/crates/byru-parse/vendor/prism"

check_only=false
if [[ "${1:-}" == "--check" ]]; then
  check_only=true
elif [[ $# -gt 0 ]]; then
  echo "usage: $(basename "$0") [--check]" >&2
  exit 2
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# A blobless, depth-1, sparse fetch: ruby/ruby is large and we want one
# directory of one commit from it.
fetch_upstream() {
  git init --quiet "$work/ruby"
  cd "$work/ruby"
  git remote add origin "$RUBY_REPO"
  git config core.sparseCheckout true
  {
    echo 'lib/'
    printf '/libexec/%s\n' "${LIBEXEC_FILES[@]}"
    printf '/%s\n' "${LICENSE_FILES[@]}"
  } > .git/info/sparse-checkout
  git fetch --quiet --depth 1 --filter=blob:none origin "refs/tags/$RUBY_TAG"
  git checkout --quiet FETCH_HEAD
  cd "$repo_root"
}

echo "fetching ruby/ruby at $RUBY_TAG"
fetch_upstream
sha="$(git -C "$work/ruby" rev-parse FETCH_HEAD)"

# The same fetch for a gem: its `lib/` and the license files named. Its tags
# are annotated, so the commit is the tag's, peeled.
fetch_gem() {
  local name="$1" repo="$2" tag="$3"
  shift 3
  git init --quiet "$work/$name"
  cd "$work/$name"
  git remote add origin "$repo"
  git config core.sparseCheckout true
  {
    echo 'lib/'
    printf '/%s\n' "$@"
  } > .git/info/sparse-checkout
  git fetch --quiet --depth 1 --filter=blob:none origin "refs/tags/$tag"
  git checkout --quiet FETCH_HEAD
  cd "$repo_root"
}

WEBRICK_LICENSES=(LICENSE.txt)
echo "fetching ruby/webrick at $WEBRICK_TAG"
fetch_gem webrick "$WEBRICK_REPO" "$WEBRICK_TAG" "${WEBRICK_LICENSES[@]}"
webrick_sha="$(git -C "$work/webrick" rev-parse 'FETCH_HEAD^{commit}')"

# json is under Ruby's license or the 2-clause BSDL, as Ruby is. Its LEGAL
# names the C files its extension vendors, none of which land here; it is
# kept because it is the gem's own record of its terms.
JSON_LICENSES=(COPYING BSDL LEGAL)
echo "fetching ruby/json at $JSON_TAG"
fetch_gem json "$JSON_REPO" "$JSON_TAG" "${JSON_LICENSES[@]}"
json_sha="$(git -C "$work/json" rev-parse 'FETCH_HEAD^{commit}')"

# io-console is under Ruby's license or the 2-clause BSDL. Its `lib/ffi/` is
# JRuby's backend, the C half in Ruby over FFI; ruby/ruby does not ship it and
# neither does Byru, so only `lib/io/` is laid over.
IO_CONSOLE_LICENSES=(COPYING BSDL)
echo "fetching ruby/io-console at $IO_CONSOLE_TAG"
fetch_gem io-console "$IO_CONSOLE_REPO" "$IO_CONSOLE_TAG" "${IO_CONSOLE_LICENSES[@]}"
io_console_sha="$(git -C "$work/io-console" rev-parse 'FETCH_HEAD^{commit}')"
rm -rf "$work/io-console/lib/ffi"

# openssl is under Ruby's license or the 2-clause BSDL.
OPENSSL_LICENSES=(COPYING BSDL)
echo "fetching ruby/openssl at $OPENSSL_TAG"
fetch_gem openssl "$OPENSSL_REPO" "$OPENSSL_TAG" "${OPENSSL_LICENSES[@]}"
openssl_sha="$(git -C "$work/openssl" rev-parse 'FETCH_HEAD^{commit}')"

# psych is MIT-licensed. `psych_jars.rb` loads JRuby's SnakeYAML jars, and is
# required only on JRuby; ruby/ruby does not ship it and neither does Byru.
PSYCH_LICENSES=(LICENSE)
echo "fetching ruby/psych at $PSYCH_TAG"
fetch_gem psych "$PSYCH_REPO" "$PSYCH_TAG" "${PSYCH_LICENSES[@]}"
psych_sha="$(git -C "$work/psych" rev-parse 'FETCH_HEAD^{commit}')"
rm "$work/psych/lib/psych_jars.rb"

# json 3 is under the same terms, with the same files to say so.
JSON3_FILES=(lib COPYING BSDL LEGAL)

# prism is MIT-licensed. A `.gem` is a tar of a gzipped `data.tar.gz`; only
# its `lib/`, `src/`, `include/`, `prism.gemspec` and license are wanted.
PRISM_LICENSES=(LICENSE.md)

# Fetch a packaged gem from rubygems.org to `$work/<name>-gem/<name>.gem` and
# stop unless its SHA-256 is the one pinned.
fetch_package() {
  local name="$1" url="$2" pinned="$3" got
  mkdir -p "$work/$name-gem" "$work/$name"
  curl -fsSL -o "$work/$name-gem/$name.gem" "$url"
  if command -v sha256sum >/dev/null; then
    got="$(sha256sum "$work/$name-gem/$name.gem" | cut -d' ' -f1)"
  else
    got="$(shasum -a 256 "$work/$name-gem/$name.gem" | cut -d' ' -f1)"
  fi
  if [[ "$got" != "$pinned" ]]; then
    echo "::error::$(basename "$url") is $got, not $pinned" >&2
    exit 1
  fi
}

echo "fetching json $JSON3_VERSION from rubygems.org"
fetch_package json3 "$JSON3_URL" "$JSON3_SHA256"
tar -xf "$work/json3-gem/json3.gem" -C "$work/json3-gem" data.tar.gz
tar -xzf "$work/json3-gem/data.tar.gz" -C "$work/json3" "${JSON3_FILES[@]}"

echo "fetching prism $PRISM_VERSION from rubygems.org"
fetch_package prism "$PRISM_URL" "$PRISM_SHA256"
tar -xf "$work/prism-gem/prism.gem" -C "$work/prism-gem" data.tar.gz
tar -xzf "$work/prism-gem/data.tar.gz" -C "$work/prism" lib src include prism.gemspec "${PRISM_LICENSES[@]}"
# The C library, as `prism_c` holds it.
staged_c="$work/prism-c"
mkdir -p "$staged_c"
cp -R "$work/prism/src" "$work/prism/include" "$staged_c/"
for file in "${PRISM_LICENSES[@]}"; do cp "$work/prism/$file" "$staged_c/$file"; done
cat > "$staged_c/UPSTREAM" <<EOF
The C library of the prism gem, vendored verbatim: what \`require "prism"\`
parses with. crates/byru-parse/build.rs builds it, with its names prefixed so
it links beside the Prism that parses programs, the ruby-prism crate's.

    upstream  $PRISM_URL
    sha256    $PRISM_SHA256
    files     src/, include/, LICENSE.md

Do not edit it by hand: CI diffs this tree against the package. Its Ruby half,
stdlib/prism.rb and stdlib/prism/, is from the same package, and both change
together: edit PRISM_VERSION in scripts/vendor-stdlib.sh and run it.
EOF
rm "$work/prism/lib/prism/ffi.rb"
# ruby/ruby keeps the gemspec beside the library, in `lib/prism/`.
mv "$work/prism/prism.gemspec" "$work/prism/lib/prism/prism.gemspec"

# Replace the one line of `file` that is exactly `from` with `to`. The script
# stops if the line is not there exactly once, so an upstream change to it is
# looked at rather than patched blind.
patch_line() {
  local file="$1" from="$2" to="$3"
  if [[ "$(grep -cxF "$from" "$file")" != 1 ]]; then
    echo "::error::$file no longer has the line a patch replaces: $from" >&2
    exit 1
  fi
  local patched="$file.patched"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" == "$from" ]]; then printf '%s\n' "$to"; else printf '%s\n' "$line"; fi
  done < "$file" > "$patched"
  mv "$patched" "$file"
}

# `prism.rb` loads the C extension only on CRuby (`RUBY_ENGINE == "ruby"`) and
# the FFI backend everywhere else; on Byru the extension is
# `lib/prism/prism.rb`, embedded, so Byru takes the extension's branch.
# Upstream's own words, an engine added to its condition.
patch_prism() {
  patch_line "$1" \
    'if RUBY_ENGINE == "ruby" and !ENV["PRISM_FFI_BACKEND"]' \
    'if (RUBY_ENGINE == "ruby" || RUBY_ENGINE == "byru") and !ENV["PRISM_FFI_BACKEND"]'
}
patch_prism "$work/prism/lib/prism.rb"

# fiddle is under Ruby's license or the 2-clause BSDL, in one file.
FIDDLE_LICENSES=(LICENSE.txt)
echo "fetching fiddle $FIDDLE_VERSION from rubygems.org"
fetch_package fiddle "$FIDDLE_URL" "$FIDDLE_SHA256"
tar -xf "$work/fiddle-gem/fiddle.gem" -C "$work/fiddle-gem" data.tar.gz
tar -xzf "$work/fiddle-gem/data.tar.gz" -C "$work/fiddle" lib "${FIDDLE_LICENSES[@]}"
rm "$work/fiddle/lib/fiddle/ffi_backend.rb"

# `fiddle.rb` requires `fiddle.so` on CRuby and the FFI backend elsewhere. On
# Byru the C half is `fiddle/byru`, embedded, and `last_error` is kept as
# `fiddle.so` keeps it, so Byru takes CRuby's branches.
patch_fiddle() {
  local lib="$1"
  patch_line "$lib/fiddle.rb" \
    "if RUBY_ENGINE == 'ruby'" \
    "if RUBY_ENGINE == 'ruby' || RUBY_ENGINE == 'byru'"
  patch_line "$lib/fiddle.rb" \
    "  require 'fiddle.so'" \
    "  require RUBY_ENGINE == 'byru' ? 'fiddle/byru' : 'fiddle.so'"
  patch_line "$lib/fiddle.rb" \
    "  if RUBY_ENGINE != 'ruby' # FFI backend" \
    "  if RUBY_ENGINE != 'ruby' && RUBY_ENGINE != 'byru' # FFI backend"
}
patch_fiddle "$work/fiddle/lib"

# bigdecimal is under Ruby's license or the 2-clause BSDL, in one file.
BIGDECIMAL_LICENSES=(LICENSE)
echo "fetching bigdecimal $BIGDECIMAL_VERSION from rubygems.org"
fetch_package bigdecimal "$BIGDECIMAL_URL" "$BIGDECIMAL_SHA256"
tar -xf "$work/bigdecimal-gem/bigdecimal.gem" -C "$work/bigdecimal-gem" data.tar.gz
tar -xzf "$work/bigdecimal-gem/data.tar.gz" -C "$work/bigdecimal" lib "${BIGDECIMAL_LICENSES[@]}"

# `bigdecimal.rb` requires `bigdecimal.so`, the C half, on every engine but
# JRuby. On Byru the C half is `bigdecimal/byru`, embedded.
patch_bigdecimal() {
  patch_line "$1" \
    "  require 'bigdecimal.so'" \
    "  require RUBY_ENGINE == 'byru' ? 'bigdecimal/byru' : 'bigdecimal.so'"
}
patch_bigdecimal "$work/bigdecimal/lib/bigdecimal.rb"

# `openssl.rb` requires `openssl.so`, the whole C half, and then the Ruby
# half of every part of it. Byru's C half is `openssl/byru`, embedded,
# and has the parts of one phase at a time (#106 has digests, HMAC and
# random bytes; TLS is #107), so each Ruby half that reopens a class only
# the C half defines is required only when the C half defined it. On CRuby
# every condition holds. `const_defined?`, not `defined?`, so the condition
# is answered even in a heap a spec fixture left partial.
patch_openssl() {
  local file="$1" part constant
  patch_line "$file" \
    "require 'openssl.so'" \
    "require RUBY_ENGINE == 'byru' ? 'openssl/byru' : 'openssl.so'"
  for part in bn:BN cipher:Cipher pkcs5:KDF pkey:PKey ssl:SSL x509:X509; do
    constant="${part#*:}"
    part="${part%%:*}"
    patch_line "$file" \
      "require_relative 'openssl/$part'" \
      "require_relative 'openssl/$part' if OpenSSL.const_defined?(:$constant, false)"
  done
}
patch_openssl "$work/openssl/lib/openssl.rb"

# `psych.rb` requires `psych.so`, the C half, on every engine but JRuby. On
# Byru the C half is `psych/byru`, embedded.
patch_psych() {
  patch_line "$1" \
    "  require 'psych.so'" \
    "  require RUBY_ENGINE == 'byru' ? 'psych/byru' : 'psych.so'"
}
patch_psych "$work/psych/lib/psych.rb"

# RubyGems puts its own `Kernel#warn` in place of the engine's, for one whose
# `uplevel:` would count RubyGems' `require` among the callers, and hides that
# `require` as `<internal:` on an engine that leaves such frames out. Byru
# leaves them out, as CRuby does. Upstream's own words, an engine added to its
# condition: with the replacement, `Kernel.instance_method(:warn).parameters`
# names no `category:`, and prism's polyfill then makes `warn` a public method
# of every object.
patch_rubygems() {
  patch_line "$1" \
    '   RUBY_ENGINE == "ruby"' \
    '   RUBY_ENGINE == "ruby" || RUBY_ENGINE == "byru"'
}
patch_rubygems "$work/ruby/lib/rubygems.rb"

# Bundler reads an explicit BUNDLE_PATH's gems from `<path>/<engine>/<version>`.
# In the GEM_HOME `byru install` makes, which is one for every engine, that
# directory holds only symlinks back into the path (docs/cli.md, "Bundler
# running on Byru"). `require` records a file under its real path, so with
# `Gem.path` the scope, no gem's `__FILE__` would start with it, and Rails'
# backtrace cleaner would know no gem's frame. On Byru such a path is read as
# itself; any other keeps its scope.
patch_bundler() {
  patch_line "$1" \
    '        path = File.join(path, Bundler.ruby_scope) unless use_system_gems?' \
    '        path = File.join(path, Bundler.ruby_scope) unless use_system_gems? || (RUBY_ENGINE == "byru" && File.symlink?(File.expand_path("#{path}/#{Bundler.ruby_scope}/gems", Bundler.root)))'
}
patch_bundler "$work/ruby/lib/bundler/settings.rb"

# Assemble what `stdlib/` should look like, then either install it or diff
# against it. Building it once and comparing keeps the two modes honest: the
# check tests the same tree the vendor step would write.
staged="$work/staged"
mkdir -p "$staged"
cp -R "$work/ruby/lib/." "$staged/"
mkdir -p "$staged/LICENSE"
for file in "${LICENSE_FILES[@]}"; do
  cp "$work/ruby/$file" "$staged/LICENSE/$file"
done
if [[ -e "$staged/libexec" ]]; then
  echo "::error::ruby/ruby's lib/ has a libexec/, which would clash with Bundler's executable" >&2
  exit 1
fi
mkdir -p "$staged/libexec"
for file in "${LIBEXEC_FILES[@]}"; do
  cp -p "$work/ruby/libexec/$file" "$staged/libexec/$file"
done
# Lay a fetched gem's `lib/` over the staged tree, refusing to replace a file
# already there, and copy its licenses to `LICENSE/<gem>/`.
lay_over() {
  local name="$1"
  shift
  local clashes
  clashes="$(cd "$work/$name/lib" && find . -type f | while read -r file; do
    if [[ -e "$staged/$file" ]]; then echo "$file"; fi
  done)"
  if [[ -n "$clashes" ]]; then
    echo "::error::ruby/$name would replace files already vendored:" >&2
    echo "$clashes" >&2
    exit 1
  fi
  cp -R "$work/$name/lib/." "$staged/"
  mkdir -p "$staged/LICENSE/$name"
  for file in "$@"; do
    cp "$work/$name/$file" "$staged/LICENSE/$name/$file"
  done
}
lay_over webrick "${WEBRICK_LICENSES[@]}"
lay_over json "${JSON_LICENSES[@]}"
lay_over io-console "${IO_CONSOLE_LICENSES[@]}"
lay_over openssl "${OPENSSL_LICENSES[@]}"
lay_over psych "${PSYCH_LICENSES[@]}"
# Ruby's own prism goes first: the gem's replaces it rather than mixing two
# releases' files (see PRISM_VERSION).
rm -rf "$staged/prism.rb" "$staged/prism"
lay_over prism "${PRISM_LICENSES[@]}"
lay_over fiddle "${FIDDLE_LICENSES[@]}"
lay_over bigdecimal "${BIGDECIMAL_LICENSES[@]}"
# Beside the library rather than laid over it.
if [[ -e "$staged/gems" ]]; then
  echo "::error::ruby/ruby's lib/ has a gems/, which would clash with the packaged gems" >&2
  exit 1
fi
mkdir -p "$staged/gems"
cp -R "$work/json3" "$staged/gems/json-$JSON3_VERSION"
cat > "$staged/UPSTREAM" <<EOF
Ruby's pure-Ruby standard library, vendored verbatim but for the patches below.

    upstream  $RUBY_REPO
    tag       $RUBY_TAG
    commit    $sha
    path      lib/ (flattened to this directory, so stdlib/ is a \$LOAD_PATH root)
              libexec/bundle (to libexec/, Bundler's executable,
              extracted beside the library rather than in it)

Two files of it are patched: rubygems.rb takes CRuby's branch when RUBY_ENGINE
is "byru", which leaves Kernel#warn as the engine has it, and
bundler/settings.rb reads a GEM_HOME \`byru install\` made as it is, not through
its symlinks for Bundler.

Laid over it, also verbatim, the lib/ of three gems that are not in Ruby's
lib/: webrick, which left the standard library, and json and io-console,
default gems whose Ruby halves ruby/ruby keeps in ext/json/lib and
ext/io/console/lib. Their C halves are Byru's own, in the repository's
lib/json/ext/ and lib/io/console.rb, embedded in the binary.

Also laid over it, the default gem openssl's lib/, which ruby/ruby keeps in
ext/openssl/lib. Its C half is Byru's lib/openssl/byru.rb, embedded in
the binary, which has digests, HMAC and random bytes so far. One file is
patched: openssl.rb requires openssl/byru in place of openssl.so when
RUBY_ENGINE is "byru", and requires the Ruby half of BN, Cipher, PKCS5,
PKey, SSL and X509 only when the C half defined the class it reopens
(OpenSSL::KDF for PKCS5), which on CRuby it always has.

Also laid over it, the default gem psych's lib/, which ruby/ruby keeps in
ext/psych/lib. Its C half is Byru's lib/psych/byru.rb, embedded in the
binary, over libyaml 0.2.5 in Rust; psych_jars.rb, JRuby's, is left out. One
file is patched: psych.rb requires psych/byru in place of psych.so when
RUBY_ENGINE is "byru".

Also laid over it, the bundled gem fiddle's lib/, from the packaged gem at
the release Ruby bundles. Its C half is Byru's lib/fiddle/byru.rb, over
Byru::FFI (lib/byru/ffi.rb), embedded in the binary; fiddle/ffi_backend.rb,
the FFI backend, is left out. One file is patched: fiddle.rb takes CRuby's
branches when RUBY_ENGINE is "byru", requiring fiddle/byru in place of
fiddle.so.

Also laid over it, the bundled gem bigdecimal's lib/, from the packaged gem
at the release Ruby bundles. Its C half is Byru's lib/bigdecimal/byru.rb,
embedded in the binary. One file is patched: bigdecimal.rb requires
bigdecimal/byru in place of bigdecimal.so when RUBY_ENGINE is "byru".

Beside it, in gems/, the packaged gem json 3's lib/ and licenses, verbatim:
what an app whose lockfile names json 3 loads in place of json.rb and json/.
It is not on the load path; \`byru install\` copies it to the app's GEM_HOME.
Its C half is Byru's lib/json/byru/, embedded in the binary.

In place of Ruby's own prism.rb and prism/, the prism gem's lib/. Its C
library is in the repository's crates/byru-parse/vendor/prism/, from the same
package, and its extension is lib/prism/prism.rb, embedded in the binary. Its prism.gemspec is in prism/, where ruby/ruby
keeps it. One file is patched: prism.rb loads the C extension when
RUBY_ENGINE is "byru" as well as "ruby", rather than prism/ffi.rb, the
FFI backend, which is left out.

    upstream  $WEBRICK_REPO
    tag       $WEBRICK_TAG
    commit    $webrick_sha
    files     webrick.rb, webrick/

    upstream  $JSON_REPO
    tag       $JSON_TAG
    commit    $json_sha
    files     json.rb, json/

    upstream  $JSON3_URL
    sha256    $JSON3_SHA256
    files     gems/json-$JSON3_VERSION/

    upstream  $IO_CONSOLE_REPO
    tag       $IO_CONSOLE_TAG
    commit    $io_console_sha
    files     io/console/size.rb (not lib/ffi/, JRuby's backend)

    upstream  $OPENSSL_REPO
    tag       $OPENSSL_TAG
    commit    $openssl_sha
    files     openssl.rb (patched), openssl/

    upstream  $PSYCH_REPO
    tag       $PSYCH_TAG
    commit    $psych_sha
    files     psych.rb (patched), psych/ (not psych_jars.rb, JRuby's)

    upstream  $PRISM_URL
    sha256    $PRISM_SHA256
    files     prism.rb (patched), prism/ (not prism/ffi.rb, the FFI backend)

    upstream  $FIDDLE_URL
    sha256    $FIDDLE_SHA256
    files     fiddle.rb (patched), fiddle/ (not
              fiddle/ffi_backend.rb, the FFI backend)

    upstream  $BIGDECIMAL_URL
    sha256    $BIGDECIMAL_SHA256
    files     bigdecimal.rb (patched), bigdecimal/

Licenses are upstream's, in LICENSE/. LEGAL records the per-file terms for the
files here from ruby/ruby that are not under Ruby's own license; each gem's own
are in LICENSE/<gem>/, or beside its lib/ in gems/.

Do not edit anything under stdlib/ by hand. CI diffs this tree against the tags
above and fails on any difference. To update, edit RUBY_TAG, WEBRICK_TAG,
JSON_TAG, JSON3_VERSION, IO_CONSOLE_TAG, OPENSSL_TAG, PSYCH_TAG,
PRISM_VERSION, FIDDLE_VERSION or BIGDECIMAL_VERSION in scripts/vendor-stdlib.sh and run it.
EOF

if $check_only; then
  # `stdlib/` must match the staged tree exactly. Every difference is a failure,
  # which is stricter than "unexplained drift" and needs no allowlist to keep
  # honest. When a patch to a vendored file is genuinely needed, this is the
  # place to add one, with the reason next to it.
  if diff -r -q "$staged" "$stdlib" && diff -r -q "$staged_c" "$prism_c"; then
    files="$(find "$stdlib" -name '*.rb' | wc -l | tr -d ' ')"
    echo "stdlib/ matches ruby/ruby $RUBY_TAG, ruby/webrick $WEBRICK_TAG, ruby/json $JSON_TAG, json $JSON3_VERSION, ruby/io-console $IO_CONSOLE_TAG, ruby/openssl $OPENSSL_TAG, ruby/psych $PSYCH_TAG, prism $PRISM_VERSION, fiddle $FIDDLE_VERSION and bigdecimal $BIGDECIMAL_VERSION ($files .rb files)"
  else
    echo "::error::stdlib/ or crates/byru-parse/vendor/prism/ has drifted from ruby/ruby $RUBY_TAG ($sha), ruby/webrick $WEBRICK_TAG, ruby/json $JSON_TAG, json $JSON3_VERSION, ruby/io-console $IO_CONSOLE_TAG, ruby/openssl $OPENSSL_TAG, ruby/psych $PSYCH_TAG, prism $PRISM_VERSION, fiddle $FIDDLE_VERSION or bigdecimal $BIGDECIMAL_VERSION" >&2
    echo "run scripts/vendor-stdlib.sh and commit the result" >&2
    exit 1
  fi
else
  rm -rf "$stdlib"
  mv "$staged" "$stdlib"
  rm -rf "$prism_c"
  mkdir -p "$(dirname "$prism_c")"
  mv "$staged_c" "$prism_c"
  files="$(find "$stdlib" -name '*.rb' | wc -l | tr -d ' ')"
  echo "vendored ruby/ruby $RUBY_TAG, ruby/webrick $WEBRICK_TAG, ruby/json $JSON_TAG, json $JSON3_VERSION, ruby/io-console $IO_CONSOLE_TAG, ruby/openssl $OPENSSL_TAG, ruby/psych $PSYCH_TAG, prism $PRISM_VERSION, fiddle $FIDDLE_VERSION and bigdecimal $BIGDECIMAL_VERSION into stdlib/ ($files .rb files)"
fi
