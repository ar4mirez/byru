//! `ripper` and `prism` (#837). `require "prism"` loads the prism gem's Ruby
//! half (vendored in `stdlib/` at the release Byru's parser links) over
//! Byru's C half, `lib/prism/prism.rb`, and `require "ripper"` is the
//! gem's Ripper translation over it (`lib/ripper.rb`).
//!
//! `fixtures/ripper/ripper.rb` asks `Ripper.sexp`, `Ripper.lex` and
//! `Ripper.tokenize` what RSpec asks of them, over spec files, and hands
//! them sources that are not Strings; its output must be what ruby 4.0.9
//! prints, `fixtures/ripper/ripper.out`. `fixtures/prism/prism.rb` drives
//! the extension's API, options and errors; its output must be what ruby
//! 4.0.10 prints with the prism 2.3.0 gem's C extension,
//! `fixtures/prism/prism.out`. `fixtures/prism/find.rb` checks `Prism.find`
//! against its own lines, for the reason it gives.

use std::path::PathBuf;
use std::process::Command;

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn fixtures(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures")
        .join(name)
}

/// Run `<name>/<name>.rb` and compare its output with `<name>/<name>.out`.
fn matches_ruby(name: &str) {
    let dir = fixtures(name);
    let output = Command::new(BYRU)
        .arg("run")
        .arg(dir.join(format!("{name}.rb")))
        .output()
        .expect("byru runs");
    assert!(
        output.status.success(),
        "byru failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let expected =
        std::fs::read(dir.join(format!("{name}.out"))).expect("the expected output is readable");
    let actual = output.stdout;
    if actual != expected {
        let expected = String::from_utf8_lossy(&expected);
        let actual = String::from_utf8_lossy(&actual);
        let first = expected
            .lines()
            .zip(actual.lines())
            .position(|(e, a)| e != a)
            .unwrap_or_else(|| expected.lines().count().min(actual.lines().count()));
        panic!(
            "output differs from ruby's at line {}:\n  ruby: {:?}\n  byru: {:?}",
            first + 1,
            expected.lines().nth(first),
            actual.lines().nth(first)
        );
    }
}

#[test]
fn ripper_sexp_and_lex_match_ruby() {
    matches_ruby("ripper");
}

#[test]
fn prism_parses_lexes_and_refuses_as_its_extension_does() {
    matches_ruby("prism");
}

#[test]
fn prism_finds_the_node_of_a_method_or_a_proc_and_never_another() {
    let output = Command::new(BYRU)
        .arg("run")
        .arg(fixtures("prism").join("find.rb"))
        .output()
        .expect("byru runs");
    let said = String::from_utf8_lossy(&output.stdout);
    assert_eq!(
        said,
        "ok\n".repeat(15)
            + "a frame's node cannot be found: Byru keeps its line, find.rb:18\n\
               Expected a Method, UnboundMethod, Proc, or Thread::Backtrace::Location, \
               got Integer\n",
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}
