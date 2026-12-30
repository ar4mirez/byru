//! The binary links two releases of Prism (#130): the ruby-prism crate's
//! parses programs, and the prism gem's, built by `build.rs`, answers
//! `require "prism"`. Neither may reach the other's functions, which would
//! read one release's structs with the other's code.

use byru_parse::serialize::{self, Dump};
use std::process::Command;

/// Both answer in one process, in turn, each by its own rules: Prism 2
/// refuses a call without parentheses before `or`, and Ruby 4.0 runs it.
#[test]
fn each_prism_reads_by_its_own_rules() {
    let differs = b"a = foo 1 or b";
    for _ in 0..3 {
        assert!(byru_parse::parse(differs).is_ok());
        assert_eq!(serialize::success(differs, b""), Ok(false));
        assert!(byru_parse::parse(b"def m; end").is_ok());
        let bytes = serialize::dump(Dump::Parse, b"def m; end", b"").unwrap();
        assert_eq!(&bytes[..8], b"PRISM\x02\x03\x00");
    }
    assert_eq!(byru_ast::prism_map::PRISM_VERSION, "1.9.0");
    assert_eq!(serialize::version(), "2.3.0");
}

/// The linker's view: every name the gem's archive defines has the prefix,
/// and none it asks for is an unprefixed Prism one, which the crate's archive
/// would answer. Mach-O puts a `_` before each name.
#[test]
fn the_gems_archive_shares_no_name_with_the_parsers() {
    let out = Command::new("nm")
        .args(["-g", env!("BYRU_PRISM_GEM_ARCHIVE")])
        .output()
        .expect("nm, which comes with the C compiler the build needs");
    assert!(out.status.success(), "{out:?}");
    let listing = String::from_utf8(out.stdout).unwrap();
    let mut defined = 0;
    for line in listing.lines() {
        let fields: Vec<&str> = line.split_whitespace().collect();
        let [.., kind, name] = fields[..] else {
            continue;
        };
        if kind.len() != 1 {
            continue;
        }
        let name = name.strip_prefix('_').unwrap_or(name);
        if kind == "U" {
            assert!(!name.starts_with("pm_"), "asks for {name}");
        } else {
            assert!(name.starts_with("byru_prism_gem_pm_"), "defines {name}");
            defined += 1;
        }
    }
    assert!(defined > 100, "{defined} names:\n{listing}");
}
