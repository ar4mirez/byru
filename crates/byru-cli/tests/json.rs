//! The built-in `json` (#55): ruby/json 2.18.0's Ruby half, vendored in
//! `stdlib/json/`, over Byru's parser (`crates/byru-vm/src/json.rs`) and
//! generator (`lib/json/ext/`). ruby/spec has no `library/json`, so this is
//! the check: `fixtures/json/json.rb` parses valid, malformed and truncated
//! documents under every parser option, generates under every generator
//! option, and prints 2,000 random doubles, and its output must be what ruby
//! 4.0.9 prints, which is `fixtures/json/json.out`.
//!
//! json 3, which an app that locks it gets in place of that one, is the
//! packaged gem's Ruby half, in `stdlib/gems/`, over `lib/json/byru/` and
//! `crates/byru-vm/src/json3.rs`. `fixtures/json/json3.rb` is its check, run
//! with that Ruby half on the load path; `builtin_gem.rs` checks that a lock
//! puts it there.

use std::path::PathBuf;
use std::process::Command;

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn fixtures() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/json")
}

#[test]
fn json_parses_and_generates_as_ruby_does() {
    let mut byru = Command::new(BYRU);
    byru.arg("run").arg(fixtures().join("json.rb"));
    prints(byru, "json.out");
}

/// Byru with json 3's Ruby half first on the load path.
fn byru3() -> Command {
    let lib = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../stdlib/gems/json-3.3.2/lib");
    let mut byru = Command::new(BYRU);
    byru.arg("-I").arg(lib);
    byru
}

#[test]
fn json_3_parses_and_generates_as_ruby_does() {
    let mut byru = byru3();
    byru.arg(fixtures().join("json3.rb"));
    prints(byru, "json3.out");
}

/// `byru` succeeds and prints what CRuby printed to `fixtures/json/<expected>`.
fn prints(mut byru: Command, expected: &str) {
    let output = byru.output().expect("byru runs");
    assert!(
        output.status.success(),
        "byru failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let expected = std::fs::read(fixtures().join(expected)).expect("the output is readable");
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

/// What CRuby cannot be asked, because its parser recurses: a document a
/// million levels deep, with nesting unchecked, parses without running out
/// of stack, and with the default limit is refused at 101. Under `on_load`
/// the Ruby half builds the objects, also without recursing.
#[test]
fn a_million_levels_deep_parses_without_recursing() {
    let script = r#"
        require "json"
        n = 1_000_000
        x = JSON.parse("[" * n + "]" * n, max_nesting: false)
        depth = 0
        x, depth = x[0], depth + 1 while Array === x && !x.empty?
        p depth + 1
        m = 100_000
        x = JSON.parse("[" * m + "1" + "]" * m, max_nesting: false, on_load: ->(v) { v })
        depth = 0
        x, depth = x[0], depth + 1 while Array === x
        p [depth, x]
        begin
          JSON.parse("[" * n + "]" * n)
        rescue JSON::NestingError => e
          p e.message
        end
    "#;
    let output = Command::new(BYRU)
        .args(["-e", script])
        .output()
        .expect("byru runs");
    assert!(
        output.status.success(),
        "byru failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "1000000\n[100000, 1]\n\"nesting of 101 is too deep\"\n"
    );
}

/// The same of json 3's parser: with nesting unchecked no depth runs out of
/// stack, nor in a parser called back at every value or fed in pieces.
#[test]
fn json_3_parses_a_million_levels_deep_without_recursing() {
    let script = r#"
        require "json"
        depth = ->(x) { n = 0; x, n = x[0], n + 1 while Array === x; [n, x] }
        n = 1_000_000
        p depth[JSON.parse("[" * n + "1" + "]" * n, max_nesting: 0)]
        m = 100_000
        p depth[JSON.parse("[" * m + "1" + "]" * m, max_nesting: 0, on_load: ->(v) { v })]
        parser = JSON::ResumableParser.new(max_nesting: 0)
        ("[" * m).scan(/.{1,1000}/) { |piece| parser << piece; parser.parse }
        parser << "1" + "]" * m
        p parser.parse, depth[parser.value]
        begin
          JSON.parse("[" * n + "1" + "]" * n)
        rescue JSON::NestingError => e
          p e.message
        end
    "#;
    let output = byru3().args(["-e", script]).output().expect("byru runs");
    assert!(
        output.status.success(),
        "byru failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "[1000000, 1]\n[100000, 1]\ntrue\n[100000, 1]\n\"nesting of 101 is too deep\"\n"
    );
}

/// The built-in is the json Byru claims: the running binary reports
/// json 2.18.0, the release Ruby 4.0 bundles.
#[test]
fn the_built_in_json_is_the_pinned_release() {
    let output = Command::new(BYRU)
        .args(["-e", "require 'json'; print JSON::VERSION"])
        .output()
        .expect("byru runs");
    assert_eq!(String::from_utf8_lossy(&output.stdout), "2.18.0");
}
