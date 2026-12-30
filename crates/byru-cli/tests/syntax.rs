//! What Byru's parser accepts and how it binds, where a newer Prism than Ruby
//! 4.0's differs: `fixtures/syntax/prism_2.rb` says why each line is there.
//! Its output must be what ruby 4.0.10 prints, `prism_2.out`.

use std::path::PathBuf;
use std::process::Command;

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

fn fixture(name: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/syntax")
        .join(name)
}

#[test]
fn programs_are_read_as_ruby_4_0_reads_them_and_not_as_prism_2_does() {
    let output = Command::new(BYRU)
        .arg("run")
        .arg(fixture("prism_2.rb"))
        .output()
        .expect("byru runs");
    let ruby = std::fs::read_to_string(fixture("prism_2.out")).expect("the recorded output");
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        ruby,
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}
