# Architecture

## Shape

```
┌──────────────────────────────────── byru (one static binary) ──────────────────────────────────────┐
│  CLI (clap): run · x · init · install · add · remove · update · test · build · parse · spec        │
│                                                                                                    │
│  ┌── tooling (byru-cli) ─────────────────────────────────────────────────────────────────────────┐ │
│  │ gems: index · resolver · lockfile · store · ext loader   test: pool · report   build: pack    │ │
│  └───────────────────────────────────────────────────────────────────────────────────────────────┘ │
│  ┌── engine ─────────────────────────────────────────────────────────────────────────────────────┐ │
│  │ byru-parse   Prism → byru_ast                                                                 │ │
│  │ byru-ast     Byru's own tree (the only AST anyone sees)                                       │ │
│  │ byru-vm      values · heap · GC · shapes · bytecode compiler · interpreter · Ractors          │ │
│  │ byru-core    Rust primitives + core/*.rb (String, Array, Hash, ...) precompiled at build      │ │
│  │ byru-jit     Cranelift backend (phase 6)                                                      │ │
│  │ byru-ext     public API for native extensions (separate crate, versioned ABI)                 │ │
│  └───────────────────────────────────────────────────────────────────────────────────────────────┘ │
│  embedded assets: core bytecode image · vendored pure-Ruby stdlib (zstd) · Ruby shims              │
└────────────────────────────────────────────────────────────────────────────────────────────────────┘
                     │ writes                                       │ reads
                     ▼                                              ▼
   ~/.byru/                                          project/
     stdlib/<ver>-<digest>/        extracted once      Gemfile, Gemfile.lock      (Bundler-compatible)
     store/gems/<name>-<ver>-<platform>-<sha256>/      .byru/gem_home/            (standard RubyGems layout)
     store/ext/<name>-<ver>-<abi>/                     .byru/bytecode/            (compiled .rb cache)
     index/<host>/
```

## Crates

A Cargo workspace. More than one crate because the engine and the tooling have different compile profiles and because `byru-ext` must be a standalone public crate.

| crate | contents | depends on |
|---|---|---|
| `byru-ast` | AST types, spans, the Prism coverage table, and the native stack that walks of a deep tree take (`stack`). No parser. | no other crate here |
| `byru-parse` | `ruby-prism` in, `byru_ast` out. The only place Prism is imported. It also builds the prism gem's own C library, for `require "prism"` alone (engine.md, "Built-in gems"). The lowering matches Prism's node enum exhaustively, so a new upstream node kind is a build failure here rather than a run-time surprise. | ast |
| `byru-vm` | `Value`, `Heap`, GC, shapes, symbols, bytecode, compiler, interpreter, frames, exceptions, fibers, Ractors, the host side of the extension ABI | ast, ext |
| `byru-core` | `core/*.rb` and the loader that compiles and evaluates it into a heap. Depends on `byru-parse` so `byru-vm` does not have to; a `build.rs` producing a serialised bytecode image replaces the runtime compile when boot cost justifies it | vm, parse |
| `byru-ext` | The extension API (#103): the versioned `extern "C"` table and frozen header (`abi`), and the safe wrapper over them — `Context`, handle-based `Value`, `extension!`, `ABI`. Standalone, so an extension builds against it alone; `byru-vm` implements the host side | nothing |
| `byru-jit` | Cranelift lowering from bytecode (phase 6) | vm |
| `byru-cli` | the binary: subcommands, package manager, test runner, build packer | all |

Rule from `CLAUDE.md` restated: nothing outside `byru-parse` sees Prism. That is what keeps "write our own parser later" a contained project.

`byru parse <dir>` sweeps a corpus through that lowering and fails only on
a node it does not handle, never on invalid Ruby. The `sweep` CI job runs it
against ruby/spec and ruby/ruby's `lib/`, which is how the boundary is kept
honest as Ruby grows syntax.

## Binary layout

The release binary is Rust code plus an embedded zstd archive:

- `core.image`: the precompiled bytecode of `core/*.rb`, loaded at boot instead of parsing (this is the startup trick; there is no snapshot of a heap, only of bytecode)
- `stdlib/**/*.rb`: the pure-Ruby standard library, vendored from Ruby's repository (Ruby license / BSD-2, per-file terms in `stdlib/LICENSE/LEGAL`). `erb`, `optparse`, `fileutils`, `json`'s Ruby half, `net/http`, and so on; `prism` is the prism gem's, at the release of the gem's C library in `byru-parse`, rather than Ruby's copy (#837). `set` is not among them: it is a core class as of Ruby 4.0. Extracted once to `~/.byru/stdlib/<ver>-<digest>/lib/` (`$BYRU_HOME` for `~/.byru`), the digest the archive's own so two builds never share a copy, and put on `$LOAD_PATH` after `-I` and `RUBYLIB`, where CRuby has its `rubylibdir` (`crates/byru-cli/src/stdlib.rs`). Beside that `lib/` goes `libexec/`, ruby/ruby's `libexec/bundle` (`stdlib/libexec/`), where `Bundler.setup` finds its executable (docs/cli.md, "Bundler running on Byru"), and `gems/`, the Ruby half of a built-in gem at a second major version (`stdlib/gems/`: json 3), which goes on `$LOAD_PATH` in an app that locks it.
- `shims/*.rb`: Byru's setup, test worker, Gemfile evaluator (cli.md)

Default gems whose parts are C in CRuby (`json` parser, `openssl`, `zlib`, `socket`, `io-console`, `digest`, `date`, `bigdecimal`, `psych`, `etc`, `fiddle`, `monitor`) ship as built-in gems: their Ruby halves in the asset archive, their C halves as Byru primitives. See engine.md, "Built-in gems".

Target size: under 30 MB. No libruby. OpenSSL is the system's, linked for the `openssl` built-in (#106, TLS since #107): OpenSSL 3, found by `openssl-sys` at build time. libpq is the system's too, linked by the pg-byru gem's extension (`gems/pg-byru/ext/pg_byru`, #114), a workspace member left out of `default-members`, so only building that extension (`--workspace`, `--package pg-byru`, or its test) needs it; neither the default build nor the `byru` binary does.

## Dependencies

| crate | used for |
|---|---|
| `ruby-prism` | parsing |
| `cranelift-codegen`, `cranelift-frontend`, `cranelift-jit`, `cranelift-module`, `cranelift-native` | JIT (phase 6) |
| `corosensei` | stackful coroutines for fibers when a primitive must re-enter the interpreter |
| `libffi` | `Byru::FFI` |
| `openssl-sys` | the `openssl` built-in, on the system's OpenSSL 3 |
| `unsafe-libyaml-norway` | the `psych` built-in: libyaml 0.2.5's C, translated to Rust |
| `reqwest`, `tokio`, `serde`, `notify`, `clap`, `zstd` | tooling |
| none — `byru-regex` is this workspace's own | Ruby regex semantics; measured against CRuby by `scripts/regexp-oracle.rb` (see engine.md, "Regex") |

## Repo layout

```
Cargo.toml                  workspace
crates/                     one dir per crate above
core/                       Ruby source for core classes, compiled into core.image
stdlib/                     vendored pure-Ruby stdlib: ruby/ruby `lib/` at a pinned tag, flattened so stdlib/ is a $LOAD_PATH root, with the `lib/` of the gems UPSTREAM names laid over it at pinned releases, UPSTREAM and the LICENSE/ files
shims/                      setup.rb, test_worker.rb, gemfile_eval.rb
spec/
  ruby/                     git submodule: ruby/spec
  mspec/                    git submodule: ruby/mspec, the runner, which runs on Byru
  byru.mspec, byru/         mspec's configuration and formatter for Byru; verify.mspec is the same corpus on a real Ruby
  tags/                     skipped specs with reasons
scripts/                    spec.sh, spec-report.sh, spec-status.sh, verify-passes.rb, bench.sh, release.sh, vendor-stdlib.sh
crates/byru-cli/tests/      tooling integration tests + fixtures/
bench/                      engine benchmarks, spec-status.md (the CI-generated progress bar), yjit-bench/ (the vendored ruby-bench subset and its results.tsv) and README.md, which explains them
docs/
```

Tooling integration tests live inside `byru-cli` rather than a top-level `tests/`
package. Cargo only sets `CARGO_BIN_EXE_byru`, and only guarantees the binary is
rebuilt before the test runs, for tests in the binary's own package; a separate
package has no dependency edge to `byru-cli`, so `cargo test` will happily run
the suite against a stale binary from an earlier build. `byru-cli` is where the
tooling lives anyway, so this is also where its tests belong.
