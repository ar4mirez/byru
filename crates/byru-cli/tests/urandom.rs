//! `Random.urandom` where the kernel refuses it bytes: under a seccomp filter
//! that answers its `getrandom` with an errno, as a sandbox's does, with and
//! without a `/dev/urandom` to fall back to.

#![cfg(target_os = "linux")]

use std::os::unix::process::CommandExt;
use std::process::{Command, Output};

/// Have the kernel answer `errno` to this process's `getrandom` without flags,
/// which is how `Random.urandom` asks. Rust's own, for a `HashMap`'s seed, has
/// one and is let through.
fn refuse_getrandom(errno: u16) -> std::io::Result<()> {
    let insn = |code: u32, jt: u8, jf: u8, k: u32| libc::sock_filter {
        code: code as u16,
        jt,
        jf,
        k,
    };
    let load = libc::BPF_LD | libc::BPF_W | libc::BPF_ABS;
    let equal = libc::BPF_JMP | libc::BPF_JEQ | libc::BPF_K;
    let answer = libc::BPF_RET | libc::BPF_K;
    // In `struct seccomp_data`: the call's number, and its third argument's
    // low half.
    let (number, flags) = (
        0,
        if cfg!(target_endian = "little") {
            32
        } else {
            36
        },
    );
    let mut filter = [
        insn(load, 0, 0, number),
        insn(equal, 0, 3, libc::SYS_getrandom as u32),
        insn(load, 0, 0, flags),
        insn(equal, 0, 1, 0),
        insn(answer, 0, 0, libc::SECCOMP_RET_ERRNO | u32::from(errno)),
        insn(answer, 0, 0, libc::SECCOMP_RET_ALLOW),
    ];
    let program = libc::sock_fprog {
        len: filter.len() as u16,
        filter: filter.as_mut_ptr(),
    };
    // SAFETY: integer arguments, and `program` and its filter, which outlive
    // the call that copies them.
    let done = unsafe {
        libc::prctl(libc::PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) == 0
            && libc::prctl(
                libc::PR_SET_SECCOMP,
                libc::SECCOMP_MODE_FILTER,
                &raw const program,
            ) == 0
    };
    if done {
        Ok(())
    } else {
        Err(std::io::Error::last_os_error())
    }
}

fn run(errno: i32, script: &str) -> String {
    let mut command = Command::new(env!("CARGO_BIN_EXE_byru"));
    command.args(["run", "-e", script]);
    // SAFETY: `refuse_getrandom` allocates nothing and makes two system calls.
    unsafe { command.pre_exec(move || refuse_getrandom(errno as u16)) };
    let Output {
        status,
        stdout,
        stderr,
    } = command.output().expect("byru runs");
    let stderr = String::from_utf8_lossy(&stderr);
    assert!(status.success(), "{script}: {stderr}");
    String::from_utf8(stdout).expect("UTF-8")
}

/// Every byte of every answer written, in bytes that no answer leaves zero
/// more than once in 2^320, and no descriptor left open.
const FALLS_BACK: &str = r##"
require "securerandom"
open = -> { Dir.children("/proc/self/fd").size }
before = open.call
[1, 16, 257, 3_000].each do |size|
  seen = Array.new(size, 0)
  40.times { Random.urandom(size).each_byte.with_index { |byte, at| seen[at] |= byte } }
  p [size, seen.count(0)]
end
p Random.urandom(0).bytesize, Random.urandom(2_500_000).bytesize
p Array.new(100) { SecureRandom.hex }.uniq.size
p open.call == before
"##;

#[test]
fn a_refused_call_falls_back_to_the_device() {
    for errno in [libc::EPERM, libc::ENOSYS] {
        assert_eq!(
            run(errno, FALLS_BACK),
            "[1, 0]\n[16, 0]\n[257, 0]\n[3000, 0]\n0\n2500000\n100\ntrue\n"
        );
    }
}

/// What a program sees when there are no bytes: an exception, from everything
/// that would have been made of them.
const FAILS: &str = r##"
def ask(name)
  puts "#{name}: #{yield.class}"
rescue => error
  puts "#{name}: #{error.class}: #{error.message}"
end
ask("urandom") { Random.urandom(16) }
ask("long") { Random.urandom(2_500_000) }
ask("none") { Random.urandom(0) }
ask("new_seed") { Random.new_seed }
ask("new") { Random.new }
"##;

const FAILED: &str = "urandom: RuntimeError: failed to get urandom\n\
    long: RuntimeError: failed to get urandom\n\
    none: String\n\
    new_seed: RuntimeError: failed to get urandom\n\
    new: RuntimeError: failed to get urandom\n";

#[test]
fn another_error_raises() {
    assert_eq!(run(libc::EIO, FAILS), FAILED);
}

/// The call refused, and no descriptor left to open the device with.
#[test]
fn no_source_at_all_raises() {
    let script = format!("Process.setrlimit(:NOFILE, 3)\n{FAILS}");
    assert_eq!(run(libc::EPERM, &script), FAILED);
}
