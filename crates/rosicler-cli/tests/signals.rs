//! Signals and `ENV` (#44) on the `rosicler` binary, for what no ruby/spec
//! example covers: a handler runs on the main thread at a safe point and the
//! wait it interrupted goes on; it runs even when the main thread is almost
//! always in the core library; a signal met during the program's last call
//! still ends it; one met while the main thread waits for a child is handled
//! during the wait, which still answers ECHILD at once for a process that is
//! not a child and, inside a handler, waits for the child alone; a handler
//! that raises leaves the other signals waiting, and none runs inside
//! another; a forked child wakes for its own signals, even one sent the
//! moment it is forked, and one forked from another thread handles them as
//! its main thread; SIGINT cuts a blocked read short; a `join`, a lock or a
//! queue a signal interrupts sees the thread it waits on end, unlock or push
//! while the handler runs, and a handled signal ends a `Mutex#sleep`; a
//! handler runs however full the stack is; `ENV`
//! is the environment a child inherits; and a process's title is what `ps`
//! shows, with that environment intact (#130). Each fixture's output was
//! measured against ruby 4.0.9, but for `past_the_stack_limit.rb`, which goes
//! deeper than CRuby's stack does.

use std::io::Read;
use std::os::unix::process::ExitStatusExt;
use std::path::PathBuf;
use std::process::{Command, ExitStatus, Stdio};
use std::thread;
use std::time::{Duration, Instant};

const ROSICLER: &str = env!("CARGO_BIN_EXE_rosicler");

/// Run a fixture, killing it if it has not ended in a minute: a signal that
/// is never handled would otherwise hang the test.
fn run(fixture: &str) -> (ExitStatus, String, String) {
    let script = PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("tests/fixtures/signals")
        .join(fixture);
    let mut child = Command::new(ROSICLER)
        .arg("run")
        .arg(&script)
        .env("ROSICLER_TITLE_PROBE", "probe")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .expect("rosicler runs");
    let drain = |mut pipe: Box<dyn Read + Send>| {
        thread::spawn(move || {
            let mut bytes = Vec::new();
            let _ = pipe.read_to_end(&mut bytes);
            String::from_utf8_lossy(&bytes).into_owned()
        })
    };
    let stdout = drain(Box::new(child.stdout.take().expect("piped stdout")));
    let stderr = drain(Box::new(child.stderr.take().expect("piped stderr")));
    let started = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait().expect("the child can be waited for") {
            break status;
        }
        if started.elapsed() > Duration::from_secs(60) {
            let _ = child.kill();
            let _ = child.wait();
            panic!(
                "{fixture} hung; stdout: {}; stderr: {}",
                stdout.join().unwrap_or_default(),
                stderr.join().unwrap_or_default()
            );
        }
        thread::sleep(Duration::from_millis(20));
    };
    (
        status,
        stdout.join().unwrap_or_default(),
        stderr.join().unwrap_or_default(),
    )
}

#[test]
fn a_handler_runs_on_the_main_thread_and_the_sleep_goes_on() {
    let (status, stdout, stderr) = run("sleep_goes_on.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "[true]\nslept on\n");
}

#[test]
fn a_signal_reaches_a_main_thread_in_the_core_library() {
    let (status, stdout, stderr) = run("core_loop.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "handled\n");
}

#[test]
fn a_signal_met_in_the_last_call_still_ends_the_program() {
    // The program ends inside `system`, as CRuby's does: "after" is never
    // printed, and the process ends by SIGTERM, which is what a parent sees.
    let (status, stdout, stderr) = run("last_call.rb");
    // SIGTERM is 15 on every platform Rosicler builds for.
    assert_eq!(status.signal(), Some(15), "stderr: {stderr}");
    assert_eq!(stdout, "");
}

#[test]
fn a_signal_is_handled_while_the_main_thread_waits_for_a_child() {
    let (status, stdout, stderr) = run("wait_interrupted.rb");
    assert_eq!(status.signal(), Some(15), "stderr: {stderr}");
    assert_eq!(stdout, "true\n[:handler, :system]\n");
}

#[test]
fn waiting_for_a_process_that_is_not_a_child_raises_echild_at_once() {
    let (status, stdout, stderr) = run("wait_not_a_child.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "ECHILD\ntrue\n");
}

#[test]
fn system_in_a_handler_with_a_signal_waiting_does_not_spin() {
    let (status, stdout, stderr) = run("system_in_handler.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "true\nusr2\nend\n");
}

#[test]
fn a_thread_a_handler_starts_runs_while_the_main_thread_waits() {
    let (status, stdout, stderr) = run("thread_in_wait_handler.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "15\n");
}

#[test]
fn a_handler_that_raises_leaves_the_other_signals_waiting() {
    let (status, stdout, stderr) = run("raise_keeps_rest.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "[\"interrupt\", \"usr1\"]\n");
}

#[test]
fn a_forked_child_handles_its_own_signals() {
    let (status, stdout, stderr) = run("forked_child.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "child\n0\n");
}

#[test]
fn a_signal_sent_right_after_fork_reaches_the_child() {
    for _ in 0..20 {
        let (status, stdout, stderr) = run("kill_after_fork.rb");
        assert!(status.success(), "stderr: {stderr}");
        assert_eq!(stdout, "child\n0\n");
    }
}

#[test]
fn a_child_forked_from_another_thread_handles_its_signals() {
    let (status, stdout, stderr) = run("fork_from_thread.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "true\ntrapped\n15\n");
}

#[test]
fn a_handler_does_not_run_inside_another() {
    let (status, stdout, stderr) = run("one_at_a_time.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "[\"a1\", \"a2\", \"b\"]\n");
}

#[test]
fn a_handler_runs_past_the_stack_limit() {
    let (status, stdout, stderr) = run("past_the_stack_limit.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, ":back\n1\n");
}

#[test]
fn sigint_cuts_a_blocked_read_short() {
    let (status, stdout, stderr) = run("interrupted_read.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "Interrupt\n");
}

#[test]
fn a_wait_looks_again_after_its_handler() {
    let (status, stdout, stderr) = run("wakeup_during_handler.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(stdout, "join\nlock\n:pushed\ntrue\n");
}

#[test]
fn env_is_the_environment_a_child_inherits() {
    let (status, stdout, stderr) = run("env_live.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(
        stdout,
        "set\n[unset]\nab\n{\"ROSICLER_SIGNALS_A\" => \"a\", \"ROSICLER_SIGNALS_B\" => \"b\"}\n"
    );
}

/// CRuby 4.0.9's output for the same file.
#[test]
fn a_process_title_is_what_ps_shows() {
    let (status, stdout, stderr) = run("title.rb");
    assert!(status.success(), "stderr: {stderr}");
    assert_eq!(
        stdout,
        "true\n\
         true\n\
         true\n\
         \"short\"\n\
         true\n\
         \"probe\\n\"\n\
         \"changed\\n\"\n\
         true\n\
         true\n\
         \"the child\"\n\
         true\n\
         TypeError: no implicit conversion of nil into String\n\
         ArgumentError: string contains null byte\n"
    );
}
