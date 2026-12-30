//! The backtraces an `at_exit` block and a `trap(:EXIT)` handler see, on
//! the `byru` binary (#899): only the program's frames, as CRuby's, with
//! none of the code that ends the program — the `<exit>` frames Minitest
//! printed at the end of every failure under `byru test`.
//!
//! And what an error Ruby cannot rescue does there (#130): the engine's own,
//! for something it does not support.
//!
//! ruby/spec cannot say this: its examples run inside mspec, not at exit.

use std::path::PathBuf;
use std::process::{Command, Output, Stdio};
use std::thread;
use std::time::{Duration, Instant};

const BYRU: &str = env!("CARGO_BIN_EXE_byru");

/// Run a fixture from its directory, killing it if it has not ended in a
/// minute: a program that never ends would otherwise hang the test.
fn run(args: &[&str]) -> Output {
    let mut child = Command::new(BYRU)
        .arg("run")
        .args(args)
        .current_dir(PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/run"))
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("byru runs");
    let started = Instant::now();
    while child
        .try_wait()
        .expect("the child can be waited for")
        .is_none()
    {
        if started.elapsed() > Duration::from_secs(60) {
            let _ = child.kill();
            let _ = child.wait();
            panic!("{args:?} did not end");
        }
        thread::sleep(Duration::from_millis(5));
    }
    child.wait_with_output().expect("the output is read")
}

#[test]
fn an_at_exit_block_sees_only_the_programs_frames() {
    let output = run(&["at_exit_backtrace.rb"]);
    let stdout = String::from_utf8_lossy(&output.stdout);
    let stderr = String::from_utf8_lossy(&output.stderr);
    // CRuby 4.0's output for the same file, run from its directory: the
    // `trap(:EXIT)` handler first, then the blocks, last registered first.
    assert_eq!(
        stdout,
        "[]\n\
         []\n\
         []\n\
         [\"at_exit_backtrace.rb:13:in 'block in <main>'\"]\n\
         [\"at_exit_backtrace.rb:13:in 'block in <main>'\"]\n",
        "stderr: {stderr}"
    );
    // The block that raised, reported as CRuby reports it, and the rest
    // still ran: the status is the uncaught error's.
    assert_eq!(
        stderr,
        "at_exit_backtrace.rb:5:in 'Object#fails': boom (RuntimeError)\n\
         \tfrom at_exit_backtrace.rb:7:in 'block in <main>'\n"
    );
    assert_eq!(output.status.code(), Some(1));
}

/// Such an error is reported, ends the block it is in and no other, and
/// leaves a status that is not 0, whatever the blocks after it ask for.
#[test]
fn an_error_ruby_cannot_rescue_is_not_lost_at_exit() {
    // The case, what it prints, how many errors are reported, the status.
    let cases = [
        ("alone", "", 1, 1),
        ("nested", "outer\n", 1, 1),
        ("more", "last registered\nin\nfirst registered\n", 1, 1),
        ("twice", "between\n", 2, 1),
        ("fiber", "next\n", 1, 1),
        ("thread", "next\n", 1, 1),
        ("trap", "next\n", 1, 1),
        ("END", "", 1, 1),
        ("status kept", "", 1, 3),
        ("status zero", "", 1, 1),
        ("status before", "", 1, 1),
        ("fork", "1\n", 1, 0),
        ("program", "suite passed\n", 1, 1),
    ];
    for (case, stdout, errors, status) in cases {
        let output = run(&["at_exit_refuses.rb", case]);
        let stderr = String::from_utf8_lossy(&output.stderr);
        assert_eq!(
            (
                String::from_utf8_lossy(&output.stdout).as_ref(),
                stderr.matches("cannot be answered before").count(),
                stderr.lines().count(),
                output.status.code(),
            ),
            (stdout, errors, errors, Some(status)),
            "{case}: {stderr}"
        );
    }
}

/// A program that froze `Kernel`, or whose `$stderr` takes no report, ends as
/// any other. Measured on CRuby 4.0.9, and the last two on 3.4.13.
#[test]
fn a_program_ends_whatever_it_did_to_kernel_and_stderr() {
    // The case, what it prints, what it reports, the status.
    let cases = [
        ("alone", "a\n", "", 0),
        ("block", "a\nblock\n", "", 0),
        ("status", "block\n", "", 3),
        (
            "raise",
            "late\n",
            "at_exit_frozen.rb:18:in '<main>': x (RuntimeError)\n",
            1,
        ),
        ("END", "a\nend\n", "", 0),
        ("stderr", "left\n", "", 1),
    ];
    for (case, stdout, stderr, status) in cases {
        let output = run(&["at_exit_frozen.rb", case]);
        assert_eq!(
            (
                String::from_utf8_lossy(&output.stdout).as_ref(),
                String::from_utf8_lossy(&output.stderr).as_ref(),
                output.status.code(),
            ),
            (stdout, stderr, Some(status)),
            "{case}"
        );
    }
}

/// What a block raises, an `exit` included, is `$!` in the blocks after it
/// and the cause of what they raise, and does not change what ended the
/// program (#131). Measured on CRuby 4.0.10. Puma run as process 1 turns an
/// unhandled SIGTERM into status 143 in such a block.
#[test]
fn a_block_sees_what_the_block_before_it_raised() {
    let output = run(&["at_exit_errinfo.rb"]);
    let stderr = String::from_utf8_lossy(&output.stderr);
    assert_eq!(
        String::from_utf8_lossy(&output.stdout),
        "[:first, SignalException, \"SIGTERM\"]\n\
         [:after_exit, #<SystemExit: exit>, 143]\n\
         [:registered_inside, #<IOError: from a block>]\n\
         [:registered_late, #<IOError: from a block>, #<SystemExit: exit>]\n\
         [:last, #<IOError: from a block>]\n",
        "stderr: {stderr}"
    );
    assert!(
        stderr.starts_with("at_exit_errinfo.rb:8:in 'block in <main>': from a block (IOError)\n"),
        "{stderr}"
    );
    // Ended by the signal, as CRuby's is.
    #[cfg(unix)]
    {
        use std::os::unix::process::ExitStatusExt;
        assert_eq!(output.status.signal(), Some(15), "{stderr}");
    }
}
