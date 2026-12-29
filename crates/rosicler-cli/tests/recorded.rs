//! Scripts that must print what ruby 4.0.9 prints with `-W0`, which is the
//! `.out` beside each in `fixtures/recorded/`: what activesupport's own test
//! suite met last in the engine and the core library (#130).

use std::path::Path;
use std::process::Command;

fn prints_what_ruby_does(name: &str) {
    let fixtures = Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/recorded");
    // From the script's own directory: `warn` prints the path it was given.
    let output = Command::new(env!("CARGO_BIN_EXE_rosicler"))
        .current_dir(&fixtures)
        .arg("run")
        .arg(format!("{name}.rb"))
        .env("LANG", "C.UTF-8")
        // The offset the `.out` files were recorded at, as a POSIX rule, which
        // needs no zone file.
        .env("TZ", "EST5")
        .output()
        .expect("rosicler runs");
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert!(output.status.success(), "{name}.rb failed: {stderr}");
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
        "{name}.rb: {stderr}"
    );
}

/// `$~` and what is read off it, in methods, blocks, closures, `eval` strings
/// and bindings, with other methods matching in between.
#[test]
fn the_last_match_is_the_methods_own() {
    prints_what_ruby_does("last_match_scopes");
}

#[test]
fn a_method_that_calls_itself_keeps_its_match() {
    prints_what_ruby_does("last_match_recursion");
}

#[test]
fn the_last_match_through_aliases_threads_and_fibers() {
    prints_what_ruby_does("last_match_aliases");
}

#[test]
fn a_ractor_has_a_last_match_of_its_own() {
    prints_what_ruby_does("last_match_ractor");
}

#[test]
fn constants_are_found_through_what_object_includes() {
    prints_what_ruby_does("constants");
}

#[test]
fn bytesplice_and_append_as_bytes_answer_as_ruby_does() {
    prints_what_ruby_does("bytesplice");
}

#[test]
fn dates_and_times_keep_less_than_a_nanosecond() {
    prints_what_ruby_does("datetime_exact");
}

#[test]
fn warn_is_the_engines_own_beside_rubygems() {
    prints_what_ruby_does("warn");
}

#[test]
fn parameters_have_the_names_ruby_gives_them() {
    prints_what_ruby_does("parameters");
}
