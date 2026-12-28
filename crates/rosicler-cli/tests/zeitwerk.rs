//! Zeitwerk's own test suite on Rosicler (#130): upstream's `test/` at 2.8.3,
//! vendored in `fixtures/zeitwerk/app` with its `lib/`
//! (`fixtures/zeitwerk/vendor.sh`), every file of it. Each test ends as it
//! ended on CRuby 4.0.9, which `fixtures/zeitwerk/build.rb` recorded in
//! `suite.txt`: passed. No test is left out.
//!
//! The suite and the gems it runs on, unpacked from
//! `fixtures/install/gems`, go on the load path, as in the recorded run:
//! nothing is installed and nothing touches the network.

#![cfg(target_os = "linux")]

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");

/// What the suite's `test_helper.rb` requires, and what that requires.
/// `build.rb` has the same list.
const GEMS: &[&str] = &[
    "minitest-6.1.0",
    "minitest-focus-1.4.1",
    "minitest-mock-5.27.0",
    "minitest-proveit-1.0.1",
    "minitest-reporters-1.8.0",
    "ansi-1.6.1",
    "warning-1.6.0",
];

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
}

/// A scratch directory with no hidden directory in its path, removed with
/// it. Zeitwerk ignores what is under a hidden one, and the suite manages
/// files under its own `test/tmp/`, so in a checkout such as
/// `~/.cache/rosicler` its tests fail on CRuby too: Cargo's directory for
/// tests is used unless it has one, and the system's then.
struct Scratch(PathBuf);

impl Scratch {
    fn new() -> Scratch {
        let hidden = |path: &Path| {
            path.components()
                .any(|part| part.as_os_str().as_encoded_bytes().starts_with(b"."))
        };
        let root = [
            PathBuf::from(env!("CARGO_TARGET_TMPDIR")),
            std::env::temp_dir(),
        ]
        .into_iter()
        .filter_map(|dir| dir.canonicalize().ok())
        .find(|dir| !hidden(dir))
        .expect("a directory for tests outside any hidden one: set TMPDIR to one");
        let root = root.join(format!("rosicler-zeitwerk-{}", std::process::id()));
        fs::create_dir_all(&root).unwrap();
        Scratch(root)
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

fn copy_tree(from: &Path, to: &Path) {
    fs::create_dir_all(to).unwrap();
    for entry in fs::read_dir(from).unwrap().flatten() {
        let target = to.join(entry.file_name());
        if entry.file_type().unwrap().is_dir() {
            copy_tree(&entry.path(), &target);
        } else {
            fs::copy(entry.path(), &target).unwrap();
        }
    }
}

/// The `lib/` of `fixtures/install/gems/<gem>.gem`, unpacked under `into`.
fn unpack(gem: &str, into: &Path) -> PathBuf {
    let dir = into.join(gem);
    fs::create_dir_all(&dir).unwrap();
    let data = Command::new("tar")
        .arg("-xOf")
        .arg(fixtures().join(format!("install/gems/{gem}.gem")))
        .arg("data.tar.gz")
        .output()
        .expect("tar runs");
    assert!(data.status.success(), "{data:?}");
    let mut untar = Command::new("tar")
        .args(["--no-same-owner", "-xzf", "-", "lib"])
        .current_dir(&dir)
        .stdin(Stdio::piped())
        .spawn()
        .expect("tar runs");
    untar.stdin.take().unwrap().write_all(&data.stdout).unwrap();
    assert!(untar.wait().unwrap().success(), "{gem}.gem has no lib/");
    dir.join("lib")
}

/// Each test's mark by name, from the `<mark> <Class>#<test>` lines
/// `suite.rb` writes, and the message of each that did not pass.
fn results(text: &str) -> BTreeMap<String, (String, String)> {
    let mut results: BTreeMap<String, (String, String)> = BTreeMap::new();
    let mut last = String::new();
    for line in text.lines() {
        if let Some(message) = line.strip_prefix('\t') {
            if let Some((_, said)) = results.get_mut(&last) {
                said.push_str(&format!("\n    {message}"));
            }
        } else if let Some((mark, name)) = line.split_once(' ') {
            last = name.to_owned();
            results.insert(last.clone(), (mark.to_owned(), String::new()));
        }
    }
    results
}

#[test]
fn zeitwerks_own_suite_passes_as_on_cruby() {
    let scratch = Scratch::new();
    let project = scratch.0.join("project");
    copy_tree(&fixtures().join("zeitwerk/app"), &project);
    let written = scratch.0.join("results.txt");

    let mut command = Command::new(ROSICLER);
    command.current_dir(&project).arg("run");
    for gem in GEMS {
        let lib = unpack(gem, &scratch.0.join("gems"));
        command.arg(format!("-I{}", lib.display()));
    }
    // What would change what is loaded, or which reporter
    // minitest-reporters picks.
    for var in [
        "RUBYOPT",
        "RUBYLIB",
        "GEM_HOME",
        "GEM_PATH",
        "BUNDLE_GEMFILE",
        "MINITEST_REPORTER",
        "TM_PID",
        "RM_INFO",
        "TEAMCITY_VERSION",
        "VIM",
    ] {
        command.env_remove(var);
    }
    let out = command
        .args(["-Ilib", "-Itest"])
        .arg(fixtures().join("zeitwerk/suite.rb"))
        .env("ROSICLER_HOME", scratch.0.join("home"))
        .env("ZEITWERK_SUITE_RESULTS", &written)
        // Upstream's test_utf8.rb defines its tests only when the filesystem
        // encoding is UTF-8.
        .env("LC_ALL", "C.UTF-8")
        .output()
        .expect("rosicler runs");
    let report = format!(
        "{}\nstderr: {}",
        String::from_utf8_lossy(&out.stdout),
        String::from_utf8_lossy(&out.stderr)
    );

    let ran = results(&fs::read_to_string(&written).unwrap_or_default());
    let recorded = results(&fs::read_to_string(fixtures().join("zeitwerk/suite.txt")).unwrap());
    let differ: Vec<String> = recorded
        .keys()
        .chain(ran.keys())
        .collect::<BTreeSet<_>>()
        .into_iter()
        .filter(|name| ran.get(*name).map(|r| &r.0) != recorded.get(*name).map(|r| &r.0))
        .map(|name| {
            let (mark, said) = ran
                .get(name)
                .map_or(("did not run", ""), |r| (r.0.as_str(), r.1.as_str()));
            let on_cruby = recorded.get(name).map_or("did not run", |r| r.0.as_str());
            format!("{name}: CRuby {on_cruby}, Rosicler {mark}{said}")
        })
        .collect();
    assert!(
        differ.is_empty(),
        "{} of {} tests ended otherwise than on CRuby:\n{}\n\n{report}",
        differ.len(),
        recorded.len(),
        differ.join("\n")
    );
    assert_eq!(recorded.len(), 528, "suite.txt is not the whole suite's");
    assert!(
        recorded.values().all(|(mark, _)| mark == "."),
        "suite.txt records a test that did not pass"
    );
    assert!(out.status.success(), "{report}");
}
