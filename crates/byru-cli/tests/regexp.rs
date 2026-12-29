//! Matching in UTF-16 and UTF-32, and matches that take many steps (#130).
//! Each script in `fixtures/regexp/` must print what ruby 4.0.9 prints with
//! `-W0`, which is the `.out` beside it.

use std::path::Path;
use std::process::Command;

fn prints_what_ruby_does(name: &str) {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/regexp");
    let output = Command::new(env!("CARGO_BIN_EXE_rosicler"))
        .arg("run")
        .arg(fixtures.join(format!("{name}.rb")))
        .env("LANG", "C.UTF-8")
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "{name}.rb failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let expected = std::fs::read(fixtures.join(format!("{name}.out"))).expect("the .out reads");
    let expected = String::from_utf8_lossy(&expected);
    let actual = String::from_utf8_lossy(&output.stdout);
    let differing: Vec<String> = expected
        .lines()
        .zip(actual.lines())
        .enumerate()
        .filter(|(_, (ruby, ours))| ruby != ours)
        .take(20)
        .map(|(at, (ruby, ours))| {
            format!("line {}:\n  ruby:     {ruby}\n  rosicler: {ours}", at + 1)
        })
        .collect();
    assert!(differing.is_empty(), "{name}.rb:\n{}", differing.join("\n"));
    assert_eq!(
        expected.lines().count(),
        actual.lines().count(),
        "{name}.rb"
    );
}

/// Every method that matches, over UTF-16LE, UTF-16BE, UTF-32LE and UTF-32BE,
/// with broken strings, and the two that have not said their byte order.
#[test]
fn a_pattern_in_utf_16_or_utf_32_matches_as_ruby_does() {
    prints_what_ruby_does("wide");
}

/// Patterns that backtrack a lot, over subjects of hundreds to thousands of
/// characters, look-behinds among them.
#[test]
fn a_match_of_many_steps_answers_as_ruby_does() {
    prints_what_ruby_does("places");
}

/// A match that would take for ever, stopped by `Regexp.timeout`, `Timeout`,
/// `Thread#raise`, `Thread#kill` and a signal, while other threads run.
#[test]
fn a_match_without_end_can_be_stopped() {
    prints_what_ruby_does("stop");
}

/// Another thread clears or shortens the String while a match on it runs
/// outside the lock. Not compared with ruby, whose `MatchData` then points at
/// memory the String no longer has: 4.0.9 answers bytes nothing matched, and
/// not always the offset. What is right follows from the text as it was: 98
/// characters, then the fifty `b`s that match.
#[test]
fn a_match_keeps_the_text_it_matched_when_the_string_changes() {
    let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/regexp/changed.rb");
    let output = Command::new(env!("CARGO_BIN_EXE_rosicler"))
        .arg("run")
        .arg(script)
        .output()
        .expect("rosicler runs");
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "98\ntrue\ntrue\ntrue\ntrue\ntrue\ntrue\n\"\"\n\"\"\n",
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert!(output.status.success());
}
