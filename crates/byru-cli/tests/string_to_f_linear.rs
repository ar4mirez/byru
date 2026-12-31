//! How the time `String#to_f`, `Float()` and `String#to_c` take grows with the
//! digits, on the `byru` binary: they made an Integer of every digit, whose cost
//! is the square of how many there are.
//!
//! The bound is on the clock but far from it on both sides: the fixture takes
//! well under a second, and one of its Strings read as an Integer some twenty
//! seconds in a release build and longer in a debug one.

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const BOUND: Duration = Duration::from_secs(60);

#[test]
fn reading_a_float_grows_linearly_with_its_digits() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/string/to_f_linear.rb");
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
