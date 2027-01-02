//! Random bytes from the operating system, behind `Random.urandom`.
//!
//! They feed keys and tokens, so every byte is one the operating system gave
//! at that call: nothing is kept between calls and no generator stands in
//! between, and so a forked child, a thread or a Ractor cannot be given what
//! another was. What cannot be had is [`Failed`], never a shorter or an
//! unwritten answer.
//!
//! The sources and their order are CRuby's `random.c`'s on Linux: the
//! `getrandom` system call without flags, which waits for the kernel's pool to
//! be seeded, and `/dev/urandom` where there is no such call or a sandbox
//! refuses it. Where `random.c` is content with less, this is not: it answers
//! success over a buffer it did not write when `/dev/urandom` is not a
//! character device, and reads for ever from one at its end. Both fail here.

use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};

/// The most asked for at once: a few milliseconds' work, after which a long
/// request looks whether something waits for its thread. Miri, which takes
/// minutes over that many bytes, is given fewer.
pub const PIECE: usize = if cfg!(miri) { 1 << 10 } else { 1 << 20 };

/// No source gave the bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Failed;

/// Where the bytes come from. Each answers how many it wrote from the start of
/// `into`, or an errno.
pub trait Source {
    /// The system call.
    fn call(&mut self, into: &mut [u8]) -> Result<usize, libc::c_int>;
    /// The device, for when there is no system call.
    fn device(&mut self, into: &mut [u8]) -> Result<usize, libc::c_int>;
}

/// Where the bytes go.
pub trait Room {
    /// What is left to fill, `filled` bytes from the start.
    fn rest(&mut self, filled: usize) -> &mut [u8];
    /// Whether to leave the rest for later, asked between two requests.
    fn stop(&mut self) -> bool;
}

/// Fill `room`, of which `filled` bytes are, from `source`: how many bytes are
/// filled now, which is all of them unless [`Room::stop`] said to stop.
///
/// A short answer is asked for the rest, and EINTR asked again, once the
/// signal that caused it has had its chance to stop this.
pub fn fill(
    source: &mut impl Source,
    room: &mut impl Room,
    mut filled: usize,
) -> Result<usize, Failed> {
    let mut device = false;
    loop {
        let rest = room.rest(filled);
        let left = rest.len();
        if left == 0 {
            return Ok(filled);
        }
        let into = &mut rest[..left.min(PIECE)];
        let most = into.len();
        let got = if device {
            source.device(into)
        } else {
            source.call(into)
        };
        match got {
            // Nothing, from a source that has no end, is not an answer.
            Ok(got) if got == 0 || got > most => return Err(Failed),
            Ok(got) => filled += got,
            Err(libc::EINTR) => {}
            // No such call, or a seccomp filter that refuses it.
            Err(libc::ENOSYS | libc::EPERM) if !device => {
                device = true;
                continue;
            }
            Err(_) => return Err(Failed),
        }
        if got != Ok(left) && room.stop() {
            return Ok(filled);
        }
    }
}

/// The operating system's own sources.
#[derive(Default)]
pub struct System {
    /// `/dev/urandom`, once it was needed: for this call alone.
    device: Option<OwnedFd>,
}

impl Source for System {
    /// The system call itself and not the C library's function of that name,
    /// which may answer from a generator it keeps in the process.
    #[cfg(any(target_os = "linux", target_os = "android"))]
    fn call(&mut self, into: &mut [u8]) -> Result<usize, libc::c_int> {
        let no_flags: libc::c_uint = 0;
        // SAFETY: `into` is writable for its length, and the call writes at
        // most that many bytes.
        let got =
            unsafe { libc::syscall(libc::SYS_getrandom, into.as_mut_ptr(), into.len(), no_flags) };
        usize::try_from(got).map_err(|_| errno())
    }

    #[cfg(not(any(target_os = "linux", target_os = "android")))]
    fn call(&mut self, _into: &mut [u8]) -> Result<usize, libc::c_int> {
        Err(libc::ENOSYS)
    }

    fn device(&mut self, into: &mut [u8]) -> Result<usize, libc::c_int> {
        let device = match &mut self.device {
            Some(device) => device,
            none => none.insert(open(c"/dev/urandom")?),
        };
        // SAFETY: `into` is writable for its length, and `read` writes at most
        // that many bytes.
        let got = unsafe { libc::read(device.as_raw_fd(), into.as_mut_ptr().cast(), into.len()) };
        usize::try_from(got).map_err(|_| errno())
    }
}

/// The character device at `path`, to read from. Opened as CRuby opens it:
/// `O_NONBLOCK` and `O_NOCTTY` mean nothing to a random device, and keep one
/// that is something else from hanging the process or becoming its terminal.
fn open(path: &std::ffi::CStr) -> Result<OwnedFd, libc::c_int> {
    let flags = libc::O_RDONLY | libc::O_CLOEXEC | libc::O_NONBLOCK | libc::O_NOCTTY;
    // SAFETY: `path` is NUL-terminated, and only read.
    let fd = unsafe { libc::open(path.as_ptr(), flags) };
    if fd < 0 {
        return Err(errno());
    }
    // SAFETY: the descriptor just opened, which nothing else owns.
    let fd = unsafe { OwnedFd::from_raw_fd(fd) };
    // SAFETY: a `stat` is integers, for which zero is a value.
    let mut stat: libc::stat = unsafe { std::mem::zeroed() };
    // SAFETY: `stat` is writable, and the descriptor is open.
    if unsafe { libc::fstat(fd.as_raw_fd(), &raw mut stat) } != 0 {
        return Err(errno());
    }
    if stat.st_mode & libc::S_IFMT != libc::S_IFCHR {
        return Err(libc::ENODEV);
    }
    Ok(fd)
}

fn errno() -> libc::c_int {
    std::io::Error::last_os_error()
        .raw_os_error()
        .unwrap_or(libc::EIO)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::VecDeque;

    type Answer = Result<usize, libc::c_int>;

    /// A source that gives the answers it was told to, whole ones after them,
    /// and writes a byte that says which of the two it is.
    #[derive(Default)]
    struct Fake {
        call: VecDeque<Answer>,
        device: VecDeque<Answer>,
        calls: usize,
        reads: usize,
    }

    const CALL: u8 = 0xca;
    const DEVICE: u8 = 0xde;

    fn answer(told: &mut VecDeque<Answer>, into: &mut [u8], byte: u8) -> Answer {
        let got = told.pop_front().unwrap_or(Ok(into.len()))?;
        let wrote = got.min(into.len());
        into[..wrote].fill(byte);
        Ok(got)
    }

    impl Source for Fake {
        fn call(&mut self, into: &mut [u8]) -> Answer {
            self.calls += 1;
            answer(&mut self.call, into, CALL)
        }
        fn device(&mut self, into: &mut [u8]) -> Answer {
            self.reads += 1;
            answer(&mut self.device, into, DEVICE)
        }
    }

    /// Zeros to fill, and after how many looks to stop.
    struct Bytes {
        bytes: Vec<u8>,
        stop_at: Option<usize>,
        looks: usize,
    }

    impl Room for Bytes {
        fn rest(&mut self, filled: usize) -> &mut [u8] {
            &mut self.bytes[filled..]
        }
        fn stop(&mut self) -> bool {
            self.looks += 1;
            self.stop_at == Some(self.looks)
        }
    }

    fn zeros(size: usize) -> Bytes {
        Bytes {
            bytes: vec![0; size],
            stop_at: None,
            looks: 0,
        }
    }

    fn fake(call: &[Answer], device: &[Answer]) -> Fake {
        Fake {
            call: call.iter().copied().collect(),
            device: device.iter().copied().collect(),
            ..Fake::default()
        }
    }

    #[test]
    fn nothing_is_asked_for_no_bytes() {
        let (mut source, mut room) = (fake(&[], &[]), zeros(0));
        assert_eq!(fill(&mut source, &mut room, 0), Ok(0));
        assert_eq!((source.calls, source.reads), (0, 0));
    }

    #[test]
    fn short_answers_are_asked_for_the_rest() {
        let (mut source, mut room) = (fake(&[Ok(1), Ok(3), Ok(2)], &[]), zeros(16));
        assert_eq!(fill(&mut source, &mut room, 0), Ok(16));
        assert_eq!(room.bytes, [CALL; 16]);
        assert_eq!((source.calls, source.reads), (4, 0));
    }

    #[test]
    fn an_interrupted_call_is_made_again() {
        let told = [Err(libc::EINTR), Ok(5), Err(libc::EINTR), Err(libc::EINTR)];
        let (mut source, mut room) = (fake(&told, &[]), zeros(16));
        assert_eq!(fill(&mut source, &mut room, 0), Ok(16));
        assert_eq!(room.bytes, [CALL; 16]);
        assert_eq!((source.calls, source.reads), (5, 0));
        assert_eq!(room.looks, 4, "each interruption may stop it");
    }

    #[test]
    fn no_call_or_a_refused_one_reads_the_device() {
        for refusal in [libc::ENOSYS, libc::EPERM] {
            let told = [Ok(7), Err(libc::EINTR), Ok(1)];
            let (mut source, mut room) = (fake(&[Err(refusal)], &told), zeros(16));
            assert_eq!(fill(&mut source, &mut room, 0), Ok(16));
            assert_eq!(room.bytes, [DEVICE; 16]);
            assert_eq!((source.calls, source.reads), (1, 4));
        }
    }

    #[test]
    fn a_call_refused_part_way_keeps_what_it_gave() {
        let (mut source, mut room) = (fake(&[Ok(4), Err(libc::EPERM)], &[]), zeros(6));
        assert_eq!(fill(&mut source, &mut room, 0), Ok(6));
        assert_eq!(room.bytes, [CALL, CALL, CALL, CALL, DEVICE, DEVICE]);
    }

    #[test]
    fn any_other_error_fails() {
        for errno in [libc::EIO, libc::EFAULT, libc::EINVAL, libc::EAGAIN] {
            let (mut source, mut room) = (fake(&[Ok(4), Err(errno)], &[]), zeros(16));
            assert_eq!(fill(&mut source, &mut room, 0), Err(Failed));
            assert_eq!(source.reads, 0, "the device is not asked");
        }
        // The device's own refusal is not an invitation to ask it again.
        for errno in [libc::ENOENT, libc::ENODEV, libc::EPERM, libc::ENOSYS] {
            let told = [Ok(4), Err(errno)];
            let (mut source, mut room) = (fake(&[Err(libc::ENOSYS)], &told), zeros(16));
            assert_eq!(fill(&mut source, &mut room, 0), Err(Failed));
            assert_eq!(source.reads, 2);
        }
    }

    #[test]
    fn an_answer_of_nothing_or_of_too_much_fails() {
        for got in [0, 17] {
            let (mut source, mut room) = (fake(&[Ok(got)], &[]), zeros(16));
            assert_eq!(fill(&mut source, &mut room, 0), Err(Failed));
            let refused = [Err(libc::ENOSYS)];
            let (mut source, mut room) = (fake(&refused, &[Ok(got)]), zeros(16));
            assert_eq!(fill(&mut source, &mut room, 0), Err(Failed));
        }
    }

    #[test]
    fn a_stopped_fill_goes_on_from_where_it_was() {
        let (mut source, mut room) = (fake(&[Ok(3), Err(libc::EINTR)], &[]), zeros(8));
        room.stop_at = Some(2);
        assert_eq!(fill(&mut source, &mut room, 0), Ok(3));
        assert_eq!(room.bytes, [CALL, CALL, CALL, 0, 0, 0, 0, 0]);
        assert_eq!(fill(&mut source, &mut room, 3), Ok(8));
        assert_eq!(room.bytes, [CALL; 8]);
    }

    #[test]
    fn a_long_request_is_made_in_pieces() {
        let size = 2 * PIECE + 5;
        let (mut source, mut room) = (fake(&[], &[]), zeros(size));
        assert_eq!(fill(&mut source, &mut room, 0), Ok(size));
        assert_eq!((source.calls, room.looks), (3, 2));
        assert!(room.bytes.iter().all(|&byte| byte == CALL));
    }

    #[test]
    #[cfg(not(miri))]
    fn what_is_not_a_character_device_is_not_read() {
        let path = std::env::temp_dir().join(format!("byru-not-random-{}", std::process::id()));
        std::fs::write(&path, [1u8; 64]).expect("a file");
        let name = std::ffi::CString::new(path.to_str().expect("a UTF-8 path")).expect("no NUL");
        let refused = open(&name).err();
        std::fs::remove_file(&path).expect("removed");
        assert_eq!(refused, Some(libc::ENODEV));
        assert_eq!(open(&name).err(), Some(libc::ENOENT));
    }

    /// Both of the system's sources write all of what they say they do: a
    /// byte is left zero in every one of 16 tries once in 2^128.
    #[test]
    #[cfg(not(miri))]
    fn the_systems_sources_write_every_byte() {
        let written = |ask: &dyn Fn(&mut [u8]) -> Answer| {
            let mut seen = [0u8; 40];
            for _ in 0..16 {
                let mut bytes = [0u8; 40];
                let got = ask(&mut bytes).expect("bytes");
                (0..got).for_each(|at| seen[at] |= bytes[at]);
            }
            seen.iter().all(|&byte| byte != 0)
        };
        if cfg!(target_os = "linux") {
            assert!(written(&|into| System::default().call(into)));
        }
        assert!(written(&|into| System::default().device(into)));
    }
}
