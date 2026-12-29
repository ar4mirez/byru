//! Active Support's own test suite on Rosicler (#130): upstream's `test/` at
//! 8.1.4.1, vendored in `fixtures/activesupport/app` with its `lib/`
//! (`fixtures/activesupport/vendor.sh`), every one of its 170 files. Each test
//! ends as it ended on CRuby 4.0.9, which `fixtures/activesupport/build.rb`
//! recorded in `cruby/`, but the ones `differs/` names, each under the reason:
//! a gem with a C extension Rosicler has no build of, `OpenSSL::Cipher`, what
//! only CRuby has, and one the garbage collector decides. A test that stops
//! ending as recorded fails here, and so does one in `differs/` that no longer
//! differs: take it out.
//!
//! The suite runs in four groups of files, which `suite.rb` names, a process
//! and a test here for each. The gems it runs on are unpacked from
//! `fixtures/install/gems` into a `GEM_HOME`, real directories as RubyGems
//! makes them, with concurrent-ruby as `gems/concurrent-ruby-rosicler`
//! patches it. Nothing touches the network, and the addresses the suite looks
//! for Redis and Memcached at have nothing behind them, so what needs a
//! server skips, as it did on CRuby. The system's time zones must have their
//! old names too, `US/Eastern` among them: on Debian and Ubuntu, the package
//! `tzdata-legacy`.

#![cfg(target_os = "linux")]

use std::collections::BTreeMap;
use std::fs;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};

/// What the suite requires, and what that requires. `build.rb` has the same
/// list.
const GEMS: &[&str] = &[
    "minitest-6.1.0",
    "minitest-mock-5.27.0",
    "concurrent-ruby-1.3.8",
    "connection_pool-2.5.5",
    "i18n-1.14.8",
    "tzinfo-2.0.6",
    "drb-2.3.2",
    "base64-0.3.0",
    "logger-1.7.0",
    "builder-3.3.0",
    "rexml-3.4.4",
    "rack-3.2.6",
    "rake-13.4.2",
    "dalli-4.3.3",
    "redis-6.0.0",
    "redis-client-0.30.1",
    "listen-3.10.0",
    "rb-inotify-0.11.1",
];

fn fixtures() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures")
}

/// A scratch directory, removed with it. In the system's, whose path is
/// short: the suite opens Unix sockets under it, and the path of one has 108
/// bytes at most.
struct Scratch(PathBuf);

impl Scratch {
    fn new(group: &str) -> Scratch {
        let root = std::env::temp_dir().canonicalize().unwrap();
        let root = root.join(format!("rosicler-as-{group}-{}", std::process::id()));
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

/// `fixtures/install/gems/<gem>.gem` in the `GEM_HOME` `home`, with the
/// directory to put on the load path. concurrent-ruby's files are
/// concurrent-ruby-rosicler's, which `rosicler install` puts in its place.
fn unpack(gem: &str, home: &Path) -> PathBuf {
    let dir = home.join("gems").join(gem);
    fs::create_dir_all(&dir).unwrap();
    let (name, version) = gem.rsplit_once('-').unwrap();
    let mut lib = "lib".to_owned();
    if name == "concurrent-ruby" {
        lib = format!("lib/{name}");
        let patched = Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("../../gems/concurrent-ruby-rosicler")
            .join(&lib);
        copy_tree(&patched, &dir.join(&lib));
    } else {
        let data = Command::new("tar")
            .arg("-xOf")
            .arg(fixtures().join(format!("install/gems/{gem}.gem")))
            .arg("data.tar.gz")
            .output()
            .expect("tar runs");
        assert!(data.status.success(), "{data:?}");
        let mut untar = Command::new("tar")
            .args(["--no-same-owner", "-xzf", "-"])
            .current_dir(&dir)
            .stdin(Stdio::piped())
            .spawn()
            .expect("tar runs");
        untar.stdin.take().unwrap().write_all(&data.stdout).unwrap();
        assert!(untar.wait().unwrap().success(), "{gem}.gem did not unpack");
    }
    let specs = home.join("specifications");
    fs::create_dir_all(&specs).unwrap();
    fs::write(
        specs.join(format!("{gem}.gemspec")),
        format!(
            "Gem::Specification.new do |s|\n  s.name = \"{name}\"\n  s.version = \"{version}\"\n  \
             s.summary = \"{name}\"\n  s.authors = [\"unpacked\"]\n  s.require_paths = [\"{lib}\"]\nend\n"
        ),
    )
    .unwrap();
    dir.join(lib)
}

/// How the tests of each name ended, from the `<mark> <Class>#<test>` lines
/// `suite.rb` writes, with the messages of those that did not pass. A name can
/// come more than once, where files that share their tests are in one group:
/// its marks are in one string, sorted.
fn results(text: &str) -> BTreeMap<String, (String, String)> {
    let mut results: BTreeMap<String, (Vec<char>, String)> = BTreeMap::new();
    let mut last = String::new();
    for line in text.lines() {
        if let Some(message) = line.strip_prefix('\t') {
            if let Some((_, said)) = results.get_mut(&last) {
                said.push_str(&format!("\n    {message}"));
            }
        } else if let Some((mark, name)) = line.split_once(' ') {
            last = name.to_owned();
            let entry = results.entry(last.clone()).or_default();
            entry.0.extend(mark.chars());
        }
    }
    results
        .into_iter()
        .map(|(name, (mut marks, said))| {
            marks.sort_unstable();
            (name, (marks.into_iter().collect(), said))
        })
        .collect()
}

/// The tests `differs/<group>.txt` names: how each ends on CRuby and on
/// Rosicler, `-` where it does not run. Each paragraph of them starts with its
/// reason, in `#` lines.
fn differing(text: &str) -> BTreeMap<String, (String, String)> {
    let mut differing = BTreeMap::new();
    for paragraph in text.split("\n\n").filter(|p| !p.trim().is_empty()) {
        let (reason, tests): (Vec<&str>, Vec<&str>) =
            paragraph.lines().partition(|line| line.starts_with('#'));
        assert!(
            !reason.is_empty() || tests.is_empty(),
            "no reason for:\n{paragraph}"
        );
        for test in tests {
            let mut parts = test.splitn(3, ' ');
            let mut next = || parts.next().expect("two marks and a name").to_owned();
            let (cruby, ours, name) = (next(), next(), next());
            assert_ne!(cruby, ours, "{name} does not differ");
            let twice = differing.insert(name, (cruby, ours));
            assert!(twice.is_none(), "listed twice: {test}");
        }
    }
    differing
}

/// `group` ends as recorded, with `count` tests on CRuby.
fn ends_as_on_cruby(group: &str, count: usize) {
    let scratch = Scratch::new(group);
    let app = fixtures().join("activesupport");
    copy_tree(&app.join("app"), &scratch.0.join("app"));
    let written = scratch.0.join("results.txt");
    let home = scratch.0.join("gems");

    // Only the variables below: the suite and the gems read others.
    let mut command = Command::new(env!("CARGO_BIN_EXE_rosicler"));
    command
        .env_clear()
        .env("PATH", std::env::var_os("PATH").unwrap_or_default())
        .env("HOME", &scratch.0)
        .env("TMPDIR", &scratch.0)
        .env("ROSICLER_HOME", scratch.0.join("home"))
        .env("GEM_HOME", &home)
        .env("GEM_PATH", &home)
        .env("LC_ALL", "C.UTF-8")
        .env("TZ", "UTC")
        .env("PARALLEL_WORKERS", "1")
        .env("REDIS_URL", "redis://127.0.0.1:1/0")
        .env("MEMCACHE_SERVERS", "127.0.0.1:1")
        .env("ACTIVESUPPORT_SUITE_RESULTS", &written)
        .current_dir(scratch.0.join("app/activesupport"))
        .args(["run", "-w"])
        .arg(format!("-I{}", app.join("shims").display()));
    for gem in GEMS {
        command.arg(format!("-I{}", unpack(gem, &home).display()));
    }
    let out = command
        .args(["-Ilib", "-I../railties/lib", "-Itest"])
        .arg(app.join("suite.rb"))
        .arg(group)
        .output()
        .expect("rosicler runs");

    let ran = results(&fs::read_to_string(&written).unwrap_or_default());
    let read = |dir: &str| fs::read_to_string(app.join(format!("{dir}/{group}.txt"))).unwrap();
    let recorded = read("cruby");
    let lines = recorded.lines().count();
    let recorded = results(&recorded);
    let differs = differing(&read("differs"));

    let mark = |of: &BTreeMap<String, (String, String)>, name: &str| {
        of.get(name)
            .map_or("-".to_owned(), |(mark, _)| mark.clone())
    };
    let mut wrong = Vec::new();
    let mut names: Vec<&String> = recorded
        .keys()
        .chain(ran.keys())
        .chain(differs.keys())
        .collect();
    names.sort_unstable();
    names.dedup();
    for name in names {
        let (cruby, ours) = (mark(&recorded, name), mark(&ran, name));
        match differs.get(name) {
            None if ours == cruby => {}
            None => wrong.push(format!(
                "{name}: CRuby {cruby}, Rosicler {ours}{}",
                ran.get(name).map_or("", |(_, said)| said)
            )),
            Some(listed) if *listed == (cruby.clone(), ours.clone()) => {}
            Some(_) if ours == cruby => wrong.push(format!(
                "{name}: ends as on CRuby now ({ours}): take it out of differs/{group}.txt"
            )),
            Some((listed_cruby, listed)) => wrong.push(format!(
                "{name}: differs/{group}.txt has CRuby {listed_cruby}, Rosicler {listed}; \
                 it is CRuby {cruby}, Rosicler {ours}{}",
                ran.get(name).map_or("", |(_, said)| said)
            )),
        }
    }
    let tail = |bytes: &[u8]| {
        String::from_utf8_lossy(&bytes[bytes.len().saturating_sub(6000)..]).into_owned()
    };
    assert!(
        wrong.is_empty(),
        "{} of {} tests ended otherwise than recorded:\n{}\n\nstdout: {}\nstderr: {}",
        wrong.len(),
        recorded.len(),
        wrong.join("\n"),
        tail(&out.stdout),
        tail(&out.stderr)
    );
    assert_eq!(lines, count, "cruby/{group}.txt is not the whole group's");
    assert!(
        recorded
            .values()
            .all(|(marks, _)| marks.chars().all(|mark| mark == '.' || mark == 'S')),
        "cruby/{group}.txt records a test that did not pass"
    );
}

#[test]
fn active_supports_core_extension_tests_end_as_on_cruby() {
    ends_as_on_cruby("core_ext", 1434);
}

#[test]
fn active_supports_tests_from_a_to_e_end_as_on_cruby() {
    ends_as_on_cruby("a-e", 1953);
}

#[test]
fn active_supports_tests_from_f_to_m_end_as_on_cruby() {
    ends_as_on_cruby("f-m", 1206);
}

#[test]
fn active_supports_tests_from_n_to_z_end_as_on_cruby() {
    ends_as_on_cruby("n-z", 1225);
}
