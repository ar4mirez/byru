//! The String methods that read Unicode's tables: `unicode_normalize` and its
//! kin, which are CRuby's own Ruby in `stdlib/unicode_normalize/`, and the
//! grapheme clusters, which are the regex engine's `\X` (#130). Each script in
//! `fixtures/unicode/` must print what ruby 4.0.9 prints, which is the `.out`
//! beside it; two of them read Unicode's own conformance data, `ucd/`.

use std::path::{Path, PathBuf};
use std::process::Command;

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/unicode")
}

/// Run `name.rb`, given a file of `ucd/` if it reads one, and compare.
fn prints_what_ruby_does(name: &str, data: Option<&str>) {
    let mut command = Command::new(ROSICLER);
    command
        .arg("run")
        .arg(fixtures().join(format!("{name}.rb")))
        .env("LANG", "C.UTF-8")
        .env_remove("LC_ALL");
    if let Some(data) = data {
        command.arg(fixtures().join("ucd").join(data));
    }
    let output = command.output().expect("rosicler runs");
    assert!(
        output.status.success(),
        "{name}.rb failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    let expected = std::fs::read(fixtures().join(format!("{name}.out"))).expect("the .out reads");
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

#[test]
fn the_methods_answer_as_ruby_does() {
    prints_what_ruby_does("methods", None);
}

/// `parameterize` normalizes GB18030 text and then asks it for `downcase`.
#[test]
fn case_mapping_past_unicode_answers_as_ruby_does() {
    prints_what_ruby_does("case_mapping", None);
}

/// The normalization tables are a US-ASCII file that joins `""` and `"\u0300"`.
#[test]
fn adjacent_literals_take_an_escapes_encoding() {
    prints_what_ruby_does("adjacent_encoding", None);
}

/// The lines of `NormalizationTest.txt`, in all four forms, and characters it
/// says a form leaves alone; the script says which of the syllables it skips.
#[test]
fn normalization_conforms() {
    prints_what_ruby_does("normalization_test", Some("NormalizationTest.txt"));
}

/// Every line of `GraphemeBreakTest.txt`. CRuby's own UTF-16 and UTF-32 join a
/// control character to a `Prepend` before it, twelve lines the `.out` lists.
#[test]
fn grapheme_clusters_conform() {
    prints_what_ruby_does("grapheme_break_test", Some("GraphemeBreakTest.txt"));
}

/// The normalization tables are read by the first call that needs them, so a
/// program that never normalizes pays nothing for them.
#[test]
fn normalization_loads_on_first_use() {
    let output = Command::new(ROSICLER)
        .args(["run", "-e"])
        .arg(
            r#"loaded = -> { $".grep(/unicode_normalize/).size }
               "e\u0301".grapheme_clusters
               print loaded.call, " ", UnicodeNormalize.name, " "
               "e\u0301".unicode_normalize
               print loaded.call"#,
        )
        .output()
        .expect("rosicler runs");
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "0 UnicodeNormalize 2",
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}
