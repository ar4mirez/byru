# Architecture

## Shape

```
┌────────────────────────────────── rosicler (one static binary) ────────────────────────────────────┐
│  CLI (clap): run · x · init · install · add · remove · update · test · build · parse · spec        │
│                                                                                                    │
│  ┌── tooling (rosicler-cli) ─────────────────────────────────────────────────────────────────────┐ │
│  │ gems: index · resolver · lockfile · store · ext loader   test: pool · report   build: pack    │ │
│  └───────────────────────────────────────────────────────────────────────────────────────────────┘ │
│  ┌── engine ─────────────────────────────────────────────────────────────────────────────────────┐ │
│  │ rosicler-parse   Prism → rosicler_ast                                                         │ │
│  │ rosicler-ast     Rosicler's own tree (the only AST anyone sees)                               │ │
│  │ rosicler-vm      values · heap · GC · shapes · bytecode compiler · interpreter · Ractors      │ │
│  │ rosicler-core    Rust primitives + core/*.rb (String, Array, Hash, ...) precompiled at build  │ │
│  │ rosicler-jit     Cranelift backend (phase 6)                                                  │ │
│  │ rosicler-ext     public API for native extensions (separate crate, versioned ABI)             │ │
│  └───────────────────────────────────────────────────────────────────────────────────────────────┘ │
│  embedded assets: core bytecode image · vendored pure-Ruby stdlib (zstd) · Ruby shims              │
└────────────────────────────────────────────────────────────────────────────────────────────────────┘
                     │ writes                                       │ reads
                     ▼                                              ▼
   ~/.rosicler/                                      project/
     stdlib/<ver>-<digest>/        extracted once      Gemfile, Gemfile.lock      (Bundler-compatible)
     store/gems/<name>-<ver>-<platform>-<sha256>/      .rosicler/gem_home/        (standard RubyGems layout)
     store/ext/<name>-<ver>-<abi>/                     .rosicler/bytecode/        (compiled .rb cache)
     index/<host>/
```

## Crates

A Cargo workspace. More than one crate because the engine and the tooling have different compile profiles and because `rosicler-ext` must be a standalone public crate.

| crate | contents | depends on |
|---|---|---|
| `rosicler-ast` | AST types, spans, and the Prism coverage table. No parser. | nothing |
| `rosicler-parse` | `ruby-prism` in, `rosicler_ast` out. The only place Prism is imported. The lowering matches Prism's node enum exhaustively, so a new upstream node kind is a build failure here rather than a run-time surprise. | ast |
| `rosicler-vm` | `Value`, `Heap`, GC, shapes, symbols, bytecode, compiler, interpreter, frames, exceptions, fibers, Ractors, the host side of the extension ABI | ast, ext |
| `rosicler-core` | `core/*.rb` and the loader that compiles and evaluates it into a heap. Depends on `rosicler-parse` so `rosicler-vm` does not have to; a `build.rs` producing a serialised bytecode image replaces the runtime compile when boot cost justifies it | vm, parse |
| `rosicler-ext` | The extension API (#103): the versioned `extern "C"` table and frozen header (`abi`), and the safe wrapper over them — `Context`, handle-based `Value`, `extension!`, `ABI`. Standalone, so an extension builds against it alone; `rosicler-vm` implements the host side | nothing |
| `rosicler-jit` | Cranelift lowering from bytecode (phase 6) | vm |
| `rosicler-cli` | the binary: subcommands, package manager, test runner, build packer | all |

Rule from `CLAUDE.md` restated: nothing outside `rosicler-parse` sees Prism. That is what keeps "write our own parser later" a contained project.

`rosicler parse <dir>` sweeps a corpus through that lowering and fails only on
a node it does not handle, never on invalid Ruby. The `sweep` CI job runs it
against ruby/spec and ruby/ruby's `lib/`, which is how the boundary is kept
honest as Ruby grows syntax.

## Binary layout

The release binary is Rust code plus an embedded zstd archive:

- `core.image`: the precompiled bytecode of `core/*.rb`, loaded at boot instead of parsing (this is the startup trick; there is no snapshot of a heap, only of bytecode)
- `stdlib/**/*.rb`: the pure-Ruby standard library, vendored from Ruby's repository (Ruby license / BSD-2, per-file terms in `stdlib/LICENSE/LEGAL`). `erb`, `optparse`, `fileutils`, `json`'s Ruby half, `net/http`, and so on; `prism` is the prism gem's, at the release `rosicler-parse` links, rather than Ruby's copy (#837). `set` is not among them: it is a core class as of Ruby 4.0. Extracted once to `~/.rosicler/stdlib/<ver>-<digest>/lib/` (`$ROSICLER_HOME` for `~/.rosicler`), the digest the archive's own so two builds never share a copy, and put on `$LOAD_PATH` after `-I` and `RUBYLIB`, where CRuby has its `rubylibdir` (`crates/rosicler-cli/src/stdlib.rs`). Beside that `lib/` goes `libexec/`, ruby/ruby's `libexec/bundle` (`stdlib/libexec/`), where `Bundler.setup` finds its executable (docs/cli.md, "Bundler running on Rosicler").
- `shims/*.rb`: Rosicler's setup, test worker, Gemfile evaluator (cli.md)

Default gems whose parts are C in CRuby (`json` parser, `openssl`, `zlib`, `socket`, `io-console`, `digest`, `date`, `bigdecimal`, `psych`, `etc`, `fiddle`, `monitor`) ship as built-in gems: their Ruby halves in the asset archive, their C halves as Rosicler primitives. See engine.md, "Built-in gems".

Target size: under 30 MB. No libruby. OpenSSL is the system's, linked for the `openssl` built-in (#106, TLS since #107): OpenSSL 3, found by `openssl-sys` at build time. libpq is the system's too, linked by the pg-rosicler gem's extension (`gems/pg-rosicler/ext/pg_rosicler`, #114), a workspace member left out of `default-members`, so only building that extension (`--workspace`, `--package pg-rosicler`, or its test) needs it; neither the default build nor the `rosicler` binary does.

## Dependencies

| crate | used for |
|---|---|
| `ruby-prism` | parsing |
| `cranelift-codegen`, `cranelift-frontend`, `cranelift-jit`, `cranelift-module`, `cranelift-native` | JIT (phase 6) |
| `corosensei` | stackful coroutines for fibers when a primitive must re-enter the interpreter |
| `libffi` | `Rosicler::FFI` |
| `openssl-sys` | the `openssl` built-in, on the system's OpenSSL 3 |
| `unsafe-libyaml-norway` | the `psych` built-in: libyaml 0.2.5's C, translated to Rust |
| `reqwest`, `tokio`, `serde`, `notify`, `clap`, `zstd` | tooling |
| none — `rosicler-regex` is this workspace's own | Ruby regex semantics; measured against CRuby by `scripts/regexp-oracle.rb` (see engine.md, "Regex") |

## Repo layout

```
Cargo.toml                  workspace
crates/                     one dir per crate above
core/                       Ruby source for core classes, compiled into core.image
stdlib/                     vendored pure-Ruby stdlib: ruby/ruby `lib/` at a pinned tag, flattened so stdlib/ is a $LOAD_PATH root, with the `lib/` of the gems UPSTREAM names laid over it at pinned releases, UPSTREAM and the LICENSE/ files
shims/                      setup.rb, test_worker.rb, gemfile_eval.rb
spec/
  ruby/                     git submodule: ruby/spec
  mspec/                    git submodule: ruby/mspec, the runner, which runs on Rosicler
  rosicler.mspec, rosicler/ mspec's configuration and formatter for Rosicler; verify.mspec is the same corpus on a real Ruby
  tags/                     skipped specs with reasons
scripts/                    spec.sh, spec-report.sh, spec-status.sh, verify-passes.rb, bench.sh, release.sh, vendor-stdlib.sh
crates/rosicler-cli/tests/  tooling integration tests + fixtures/
bench/                      engine benchmarks, spec-status.md (the CI-generated progress bar), yjit-bench/ (the vendored ruby-bench subset and its results.tsv) and README.md, which explains them
docs/
```

Tooling integration tests live inside `rosicler-cli` rather than a top-level `tests/`
package. Cargo only sets `CARGO_BIN_EXE_rosicler`, and only guarantees the binary is
rebuilt before the test runs, for tests in the binary's own package; a separate
package has no dependency edge to `rosicler-cli`, so `cargo test` will happily run
the suite against a stale binary from an earlier build. `rosicler-cli` is where the
tooling lives anyway, so this is also where its tests belong.
