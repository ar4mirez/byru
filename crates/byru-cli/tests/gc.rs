//! The collector as Ruby sees it (#36), on the `rosicler` binary: a weak map
//! lets go of what nothing else holds once `GC.start` runs, and a finalizer
//! runs after its object is collected, handed the id rather than the
//! object, and at exit for one that never was.
//!
//! ruby/spec cannot say any of this — `define_finalizer_spec.rb` explains
//! why: CRuby's collector is conservative, so whether an object dies is not
//! something a spec can promise. Rosicler's is precise, so here it can.

use std::path::PathBuf;
use std::process::Command;

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");

#[test]
fn weak_references_clear_and_finalizers_run_after_collection() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/weak_and_finalizers.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "before: 4 size=4\nafter: 1 size=1\ntrue\nObject\nObject\ntrue\nat_exit\nfinalizer at exit\n"
    );
}

/// A String `String#-@` interned is collected once nothing refers to it
/// (#384): the fstring table holds it weakly, and holds one a frozen literal
/// answered strongly, as CRuby's iseq does.
#[test]
fn deduplicated_strings_nothing_references_are_collected() {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/dedup.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "true\nbefore: 3\nafter: 2\ntrue\n[\"kept\", \"lit\"]\n"
    );
}

/// An IO the collector frees is finalized (#460): its `xml: :attr` quote is
/// closed and its descriptor with it, unless it is not to `autoclose` it,
/// or it was closed already and the number is another file's by then.
#[test]
fn an_io_the_collector_frees_is_finalized() {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/io_finalize.rb");
    let dir = std::env::temp_dir().join(format!("rosicler-io-finalize-{}", std::process::id()));
    std::fs::create_dir_all(&dir).expect("a scratch directory");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .arg(&dir)
        .output()
        .expect("rosicler runs");
    std::fs::remove_dir_all(&dir).ok();
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "\"\\\"&lt;a\\\"\"\n\"\\\"\\x00a\\x00\\\"\\x00\"\n\"\\\"a\"\n\"\\\"x\"\n\"y\\\"\"\n\"\\e$B$\\\"$$\\e(B\"\n\"\\\"\\e$B$\\\"\\e(B\\\"\"\n\"a\\x00\"\n[\"kept\", \"reused\"]\n\"ok\"\n"
    );
}

/// A finalizer waits for the core library's method that is running to return,
/// so it never finds, nor leaves, a Hash half changed (#130).
#[test]
fn finalizers_do_not_run_inside_a_core_method() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/finalizer_in_core.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert_eq!(String::from_utf8_lossy(&output.stderr), "");
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "finalizers ran during the rounds: true, and by the end: true\n\
         stores or deletes lost: 0, keys of dead objects left: 0\n"
    );
    assert!(output.status.success());
}

/// `dup` and `clone` copy an object's finalizers (#36), but for `dup` of a
/// bare String, as CRuby's `String#dup` skips `init_copy`; an IO's copy does
/// not take the finalizer that closes the original's descriptor.
#[test]
fn copies_take_the_finalizers_of_the_original() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/copy_finalizers.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "[:object, :object]\n[:string]\n[]\n\"still open\"\n[:writer]\n"
    );
}

/// `ObjectSpace.dump_all` and `dump` read a singleton class without
/// dispatching on it, so they give it no singleton class of its own (#690).
#[test]
fn dumping_the_heap_makes_no_singleton_classes() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/dump_singletons.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(String::from_utf8_lossy(&output.stdout), "1\n");
}

/// A String longer than the regexp engine searches in one go is dumped, with
/// and without characters to escape, as ruby 4.0.9 dumps it. A search of one
/// that long used to refuse, and `dumping_the_heap_makes_no_singleton_classes`,
/// whose heap holds each dump's output, met one: an escaped dump of 2,509,103
/// bytes (#798).
#[test]
fn dumping_a_long_string_searches_it_without_one_regexp() {
    let script =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/gc/dump_long_string.rb");
    let output = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .output()
        .expect("rosicler runs");
    assert!(
        output.status.success(),
        "stderr: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "true\ntrue\ntrue\n"
    );
}
