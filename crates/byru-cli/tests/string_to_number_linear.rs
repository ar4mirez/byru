//! How the time a String takes to read as a number grows with its digits, on
//! the `byru` binary: an Integer was built a digit at a time, and a Float was
//! made of that Integer, so both took the square of how many there are.
//!
//! The bound is on the clock but far from it on both sides: each fixture takes
//! about a second or less, and one of its Strings read a digit at a time some
//! twenty seconds in a release build and longer in a debug one.

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const BOUND: Duration = Duration::from_secs(60);

fn reads_in_time(fixture: &str) {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/string")
        .join(fixture);
    let mut child = Command::new(env!("CARGO_BIN_EXE_byru"))
        .arg("run")
        .arg(&script)
        .stdout(Stdio::piped())
        .spawn()
        .expect("byru runs");
    let start = Instant::now();
    while child.try_wait().expect("byru is waited for").is_none() {
        if start.elapsed() > BOUND {
            child.kill().expect("byru stops");
            child.wait().expect("byru is waited for");
            panic!("reading 200,000 digits took over {BOUND:?}");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let output = child.wait_with_output().expect("byru's output reads");
    assert!(output.status.success());
    assert_eq!(String::from_utf8_lossy(&output.stdout), "read\n");
}

#[test]
fn reading_a_float_grows_linearly_with_its_digits() {
    reads_in_time("to_f_linear.rb");
}

/// Not linear, but near enough to it for the bound: see `inum.rs`.
#[test]
fn reading_an_integer_does_not_take_the_square_of_its_digits() {
    reads_in_time("to_i_linear.rb");
}
