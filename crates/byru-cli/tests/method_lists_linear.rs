//! How the time a list of methods takes grows with how many there are, on the
//! `byru` binary: each name was searched for among all the ones before it, so
//! a list took the square of its length (#131).
//!
//! The bound is on the clock but far from it on both sides: the fixture takes a
//! few seconds, and took over three minutes in a release build.

use std::path::PathBuf;
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

const BOUND: Duration = Duration::from_secs(60);

#[test]
fn listing_methods_grows_with_how_many_there_are_and_not_its_square() {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/method_lists")
        .join("linear.rb");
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
            panic!("listing 120,000 methods took over {BOUND:?}");
        }
        std::thread::sleep(Duration::from_millis(20));
    }
    let output = child.wait_with_output().expect("byru's output reads");
    assert!(output.status.success());
    assert_eq!(String::from_utf8_lossy(&output.stdout), "listed\n");
}
