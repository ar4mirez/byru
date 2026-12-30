//! How Byru reads a file where Prism 2.3.0, which it parses with, and Ruby
//! 4.0's own Prism 1.8 differ (#130; `docs/engine.md`, "Syntax that differs
//! from Ruby 4.0").

use std::path::{Path, PathBuf};
use std::process::{Command, Output};

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/syntax")
}

fn prints_what_was_recorded(name: &str) {
    let output = Command::new(BYRU)
        .arg("run")
        .arg(fixtures().join(format!("{name}.rb")))
        .env("LANG", "C.UTF-8")
        .env_remove("LC_ALL")
        .output()
        .expect("byru runs");
    assert!(
        output.status.success(),
        "{name}.rb failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let expected =
        std::fs::read_to_string(fixtures().join(format!("{name}.out"))).expect("the .out is UTF-8");
    let actual = String::from_utf8_lossy(&output.stdout);
    for (ruby, ours) in expected.lines().zip(actual.lines()) {
        assert_eq!(ours, ruby, "{name}.rb");
    }
    assert_eq!(actual.lines().count(), expected.lines().count(), "{name}");
}

/// The `.out` is what ruby 4.0.10 prints.
#[test]
fn an_encoding_comment_is_read_as_ruby_4_0_reads_it() {
    prints_what_was_recorded("encoding_comments");
}

/// The `.out` is what `ruby --parser=parse.y` 4.0.10 prints.
#[test]
fn an_encoding_may_have_line_endings_after_its_name() {
    prints_what_was_recorded("encoding_line_endings");
}

/// Run `source` as a script on its standard input.
fn run(source: &str) -> Output {
    use std::io::Write as _;
    let mut child = Command::new(BYRU)
        .arg("-")
        .stdin(std::process::Stdio::piped())
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::piped())
        .spawn()
        .expect("byru runs");
    child
        .stdin
        .take()
        .expect("stdin is piped")
        .write_all(source.as_bytes())
        .expect("byru reads the script");
    child.wait_with_output().expect("byru ends")
}

/// Nothing of `source` runs, and the error names its line 3.
fn refused_at_line_3(source: &str) {
    let out = run(&format!("puts 1\n\n{source}\n"));
    let said = String::from_utf8_lossy(&out.stderr);
    assert!(!out.status.success(), "{source} ran");
    assert!(out.stdout.is_empty(), "{source}: something of it ran");
    assert!(
        said.contains("-:3:") && said.contains("(SyntaxError)"),
        "{source}: {said}"
    );
}

/// ruby 4.0.10 runs these; `ruby --parser=parse.y` refuses them. A Prism that
/// takes them again is good news: the changelog and the table change with it.
#[test]
fn an_endless_method_cannot_end_in_a_bare_call_with_a_do_block() {
    refused_at_line_3("def pairs(a) = a.each_slice 2 do |x| p x end");
    refused_at_line_3("def self.foo = bar :a, b: 1 do end");
    refused_at_line_3("def foo = super 1 do end");

    // What to write in their place.
    for def in [
        "def pairs(a) = a.each_slice(2) do |x| p x end",
        "def pairs(a) = (a.each_slice 2 do |x| p x end)",
        "def pairs(a) = a.each_slice(2) { |x| p x }",
        "def pairs(a)\n  a.each_slice 2 do |x| p x end\nend",
    ] {
        let out = run(&format!("{def}\npairs [1, 2, 3]\n"));
        assert_eq!(
            String::from_utf8_lossy(&out.stdout),
            "[1, 2]\n[3]\n",
            "{def}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
}

/// The smaller rows: what ruby 4.0.10 makes a `NameError` when it runs, and
/// what it refuses.
#[test]
fn the_smaller_differences_are_the_ones_the_docs_list() {
    refused_at_line_3("def foo=.bar; end");
    refused_at_line_3("def m(**k) = k; m(A!:)");

    for (source, answer) in [
        ("p '[]a'.scan(/[]a]/)", "[\"]\", \"a\"]\n"),
        ("p [\"x\"]\n[\"x\"] => String,", "[\"x\"]\n"),
    ] {
        let out = run(source);
        assert_eq!(
            String::from_utf8_lossy(&out.stdout),
            answer,
            "{source}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
    }
}
