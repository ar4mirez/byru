# Byru

**A Ruby engine and toolchain built from scratch in Rust, shipped as one binary.**

Byru runs Ruby programs on its own virtual machine and does the work you would otherwise use several tools for: it installs gems from a Bundler-compatible `Gemfile.lock`, runs Minitest and RSpec suites in parallel, runs a gem's executable without installing it, and packs an app into a single executable. No CRuby, mruby or other Ruby VM code is linked, vendored or called. The parser is Prism, and most of the core library is written in Ruby. The target is full compatibility with Ruby 4.0, measured against [ruby/spec](https://github.com/ruby/spec). Byru is for Ruby developers who want to try a new engine on their scripts, tools and small web apps, and for anyone who wants to help build one.

## Status

**Early and experimental.** It is not ready for production use. The project was named Spinel until 28 December 2026, then Rosicler for one day, with no release, and is now Byru: the letters of `ruby` in another order. The first release under this name is not published yet ([Install](#install)).

- **What works.** Ordinary Ruby programs run, and most of ruby/spec passes. The pass counts for each directory are in [`bench/spec-status.md`](bench/spec-status.md), which CI regenerates; nothing is marked as an expected failure. Sinatra apps install from rubygems.org and serve requests.
- **Performance.** The JIT has only started: behind `BYRU_JIT=force` it compiles a few instructions and makes nothing faster yet ([#120](https://github.com/ar4mirez/byru/issues/120)), so Byru is an interpreter, and it is slower than CRuby's own interpreter on most of the benchmarks measured. See [`bench/README.md`](bench/README.md) for the numbers.
- **Not yet:** Rails ([#130](https://github.com/ar4mirez/byru/issues/130), [#131](https://github.com/ar4mirez/byru/issues/131)), the Cranelift JIT ([#120](https://github.com/ar4mirez/byru/issues/120)–[#125](https://github.com/ar4mirez/byru/issues/125)), a generational moving GC ([#126](https://github.com/ar4mirez/byru/issues/126)), CRuby C extensions (never: see [Compatibility](#compatibility)), Windows ([#139](https://github.com/ar4mirez/byru/issues/139)), `byru fmt` and `byru lint` ([#136](https://github.com/ar4mirez/byru/issues/136), [#137](https://github.com/ar4mirez/byru/issues/137)).

Planned work is in [`docs/roadmap.md`](docs/roadmap.md) and the [milestones](https://github.com/ar4mirez/byru/milestones).

## Install

**No release has been published under the name Byru yet.** The only release, [v0.1.0](https://github.com/ar4mirez/byru/releases/tag/v0.1.0), is from when the project was named Spinel: it installs the command `spinel`, not `byru`, and this page does not describe it. For `byru`, [build from source](#building-from-source), then put the binary on your `PATH`:

```sh
export PATH="$PWD/target/release:$PATH"    # in the clone, after cargo build --release
byru --version                             # byru 0.1.0 (ruby 4.0.0) [x86_64-linux]
```

The version number has not changed with the name, and the part in brackets names your platform. The binary links the system's OpenSSL 3, so the machine that runs it needs the OpenSSL 3 shared libraries (on macOS, Homebrew's `openssl@3`).

Releases are built for four platforms: x86_64 and arm64, on Linux and macOS.

## Quick start

```sh
mkdir hello && cd hello
byru init                       # Gemfile, .byru-version, test/, .gitignore
byru add sinatra rackup webrick # resolve, install, write Gemfile.lock

cat > app.rb <<'RUBY'
require "sinatra/base"

class App < Sinatra::Base
  set :server, "webrick"
  get("/") { "Hello from #{RUBY_ENGINE} #{RUBY_ENGINE_VERSION}" }
end

App.run!
RUBY
byru run app.rb                 # serves on http://localhost:4567
```

Tests, tools and packaging:

```sh
byru add minitest
mkdir -p test && cat > test/hello_test.rb <<'RUBY'
require "minitest/autorun"
class HelloTest < Minitest::Test
  def test_engine = assert_equal "byru", RUBY_ENGINE
end
RUBY
byru test                       # parallel workers; --watch, -j N, FILE:LINE

byru x rake --version           # run a gem's executable without adding it to the project
byru build --compile app.rb -o hello   # one self-contained executable
./hello
byru -e 'puts RUBY_VERSION'     # ruby's own command-line flags work too
```

`byru install` installs from an existing `Gemfile.lock`, and `--frozen` refuses to change it, as Bundler's frozen mode does. Run `byru help` to see every command.

A gem's executables are installed in `.byru/gem_home/bin/`. Run one in the project with `byru run .byru/gem_home/bin/<name>` (for example `byru run .byru/gem_home/bin/puma`). `byru x` runs a gem outside the project instead.

[spinel-demo](https://github.com/ar4mirez/spinel-demo) has examples: this quick start, a command-line tool and a Rack app on Puma, with run steps and a smoke test. It still uses v0.1.0 and the name Spinel, so its commands are `spinel`'s.

## What works today

Each item below is covered by tests in this repository: ruby/spec under `spec/`, and integration tests in `crates/byru-cli/tests/` that run the built `byru` binary.

| Area | What is there |
|---|---|
| Engine | A bytecode VM with inline caches and shapes for instance variables, and a precise mark-sweep GC with one heap per Ractor. It has exceptions, fibers, threads on OS threads, and Ractors that run in parallel. The core classes are written in Ruby (`core/*.rb`) over Rust primitives. |
| Standard library | Ruby 4.0's pure-Ruby standard library is vendored. The libraries whose CRuby versions are written in C ship built in: `json` (2.18.0, and 3.3.2 for an app whose lockfile names json 3), `openssl` (digests, HMAC, ciphers, key derivation, keys, certificates, TLS, so `net/https` works), `psych`/`yaml`, `bigdecimal`, `zlib`, `socket`, `date`, `digest`, `etc`, `io/console`, `fiddle` and more. |
| Gems | `byru install`, `add`, `remove` and `update` read and write `Gemfile.lock` as Bundler 4 does, keep a global content-addressed gem store, and set gems up in a standard `GEM_HOME` (`.byru/gem_home/`), so `require "bundler/setup"` and CRuby's `bundle exec` work in the same project. For a gem Byru ships built in, such as `json`, each Ruby there runs its own copy, so CRuby's `json` may be another major version than the lockfile names. |
| `byru test` | Minitest and RSpec suites, run on forked parallel workers with the slowest files handed out first. It can re-run a single `FILE:LINE`, re-run tests on file changes with `--watch`, and report as `json` or `junit` for CI. |
| `byru x` | Runs a gem's executable from a cached environment of its own, like `gem exec` or `uvx`. Gems that need a C extension do not work here yet. |
| `byru build` | `--compile` packs the project, its gems and a warmed bytecode cache into one executable. `--target <triple>` builds for another of the four release platforms from that platform's release binary, so it has nothing to download until a release under the name Byru is published ([docs/build.md](docs/build.md#cross-compiling)). |
| Native code | `byru-ext`, a Rust API with a versioned ABI for extensions loaded by `require`, and `Byru::FFI` on libffi, which `fiddle` is built on. |

## Compatibility

- **Ruby version.** Byru implements one language version at a time, currently Ruby 4.0: `RUBY_VERSION` is `"4.0.0"` and `RUBY_ENGINE` is `"byru"`. Behavior is checked against ruby/spec first, then against CRuby 4.0.9. A `.ruby-version` or Gemfile `ruby` line that asks for a later Ruby, or a `.byru-version` that asks for a later Byru, only prints a warning, unless you pass `byru run --strict-ruby-version` ([docs/cli.md](docs/cli.md)).
- **Platforms.** Linux x86_64 and aarch64, macOS x86_64 and arm64. CI builds Byru and runs `cargo test` on Linux x86_64 and macOS arm64, and generates the ruby/spec table on Linux. There is no Windows support.
- **C extensions.** CRuby C extensions do not load, and Byru has no CRuby C API. `byru install` does not compile gems' C extensions. The default gems that are C in CRuby are built in (see above). Other gems with C extensions need a Byru-native replacement: `byru install` fails, naming the gem, on one that has none.
- **Sinatra** works. It installs from rubygems.org and serves on WEBrick (`crates/byru-cli/tests/install.rs`).
- **Puma** runs through `puma-byru` (with `nio4r-byru`). On Linux, Puma's own test suite gets the same result as on CRuby 4.0.10, test for test, apart from tests that neither runtime can run (`tests/puma.rs`). Like the other Byru-native gems in [`gems/`](gems/) (`sqlite3-byru`, which a Sinatra app reads and writes SQLite through in `tests/sqlite3.rs`, and `pg-byru`), it is **not published to rubygems.org yet**. Until it is, you build both gems yourself and serve them from a gem source of your own ([docs/package-manager.md](docs/package-manager.md), section 6):
  1. Use the clone you built `byru` from, at the same commit, so that the gems match the binary ([Building from source](#building-from-source)).
  2. In that clone, build both gems: `byru run gems/nio4r-byru/build.rb --out DIR` and `byru run gems/puma-byru/build.rb --out DIR`. They write `nio4r-byru-2.8.1.1-<platform>.gem` and `puma-byru-8.2.1.1-<platform>.gem`.
  3. Serve a compact index, the format rubygems.org serves, with rubygems.org's `/info` lines for `puma` 8.2.1 and `nio4r` 2.8.1 (the versions the substitutes stand in for), lines for the two substitutes, and their `.gem` files. Byru reads a substitute only from the source the locked gem comes from, so pin both gems to that source in the Gemfile: `source "http://127.0.0.1:9293" do gem "puma", "8.2.1"; gem "nio4r", "2.8.1" end`.
  4. Install with `BYRU_SUBSTITUTES=puma,nio4r byru install`. `.byru/substitutions.json` lists what was substituted, and the lockfile still names upstream's `puma` and `nio4r`. The gem source is needed whenever `byru install` runs, not when the app does.
  5. Start Puma with `byru run .byru/gem_home/bin/puma`.

  [spinel-demo](https://github.com/ar4mirez/spinel-demo) works through these steps with v0.1.0, under the names of that release (`spinel`, `puma-spinel`).

  Until [#894](https://github.com/ar4mirez/byru/issues/894) is fixed, `byru install --frozen` rejects a lockfile whose gems come from a `source` block.
- **Rails** does not boot yet. `byru install` can install a `rails new` lockfile, and `zeitwerk`'s own test suite passes. `activesupport` needs `concurrent-ruby-byru`, which is built, served and asked for as Puma's gems above are (`BYRU_SUBSTITUTES=concurrent-ruby`), in place of `concurrent-ruby` 1.3.8. Any other version is installed as upstream's gem, which still deadlocks, and `byru install` warns of it: lock 1.3.8. `activesupport`'s own suite runs in CI, and passes but for what needs `msgpack`, `nokogiri`, `ffi` or CRuby itself ([#130](https://github.com/ar4mirez/byru/issues/130)). Loading Rails waits on a first boot ([#131](https://github.com/ar4mirez/byru/issues/131)).

## Building from source

You need Rust 1.85 or newer, a C compiler, `pkg-config`, and OpenSSL 3 with its headers. The build refuses older OpenSSL versions and LibreSSL.

```sh
# Debian/Ubuntu: sudo apt-get install build-essential pkg-config libssl-dev
# macOS:         brew install openssl@3 && export OPENSSL_DIR="$(brew --prefix openssl@3)"

git clone https://github.com/ar4mirez/byru && cd byru
cargo build --release          # target/release/byru
cargo test                     # Rust unit tests and the CLI integration tests

git submodule update --init    # ruby/spec and mspec, needed only for the spec runs
scripts/spec.sh core/array     # run one ruby/spec directory on Byru
scripts/bench.sh               # benchmarks; see bench/README.md
```

## Documentation

- [Design](docs/design.md): the settled decisions and why the engine is built from scratch
- [Architecture](docs/architecture.md): crates, binary layout and dependencies
- [Engine](docs/engine.md): values, heap and GC, bytecode, the interpreter, the core library, Ractors, extensions
- [CLI and runtime](docs/cli.md): `byru run`, how Byru identifies itself, the bytecode cache, Bundler interop
- [Package manager](docs/package-manager.md): Gemfile and lockfile compatibility, resolver, store, substitutes
- [Test runner](docs/test-runner.md) and [Build](docs/build.md): `byru test` and `byru build`
- [Roadmap](docs/roadmap.md): the phases, as slices that can each be checked
- [Changelog](CHANGELOG.md)

## Contributing

Issues and pull requests are welcome. Work is planned as small slices in [`docs/roadmap.md`](docs/roadmap.md), each tracked as an issue under a phase [milestone](https://github.com/ar4mirez/byru/milestones). Each slice gets its own pull request and its own check.

- **Engine changes** are done when they make more of ruby/spec pass: name the spec files or directories that newly pass. Never mark a failing spec as expected. Either fix it, or skip it with a reason in `spec/tags/`, in the format described in [`spec/tags/README.md`](spec/tags/README.md).
- **Tooling changes** are done when there is an integration test in `crates/byru-cli/tests/` that runs the built `byru` against a fixture.
- If a method can be written in Ruby, it goes in `core/*.rb`. Rust is only for what Ruby cannot express.
- The settled decisions and working rules are in [`CLAUDE.md`](CLAUDE.md): no CRuby code, no global mutable VM state, and compatibility with Bundler's file formats. Please don't reopen those decisions in a pull request.

## License

Byru is released under the [MIT License](LICENSE), Copyright (c) 2026 Angel Ramirez. Vendored code keeps its own license: the Ruby standard library under [`stdlib/LICENSE/`](stdlib/LICENSE/) (Ruby's license or the 2-clause BSD license, with per-library files), the prism gem's C library under its [`LICENSE.md`](crates/byru-parse/vendor/prism/LICENSE.md) (MIT), and the upstream gems in `gems/*-byru/` under the `LICENSE-*` file in each directory.
