//! The process's title, which is what `ps` shows for it: `$0 =` and
//! `Process.setproctitle` (#44, #130).
//!
//! `ps` reads the strings `execve` laid out for the arguments, so a title is
//! written over them, as CRuby's `setproctitle` writes it. The environment's
//! strings come right after, and a title longer than the arguments runs on
//! into them once the ones there have been copied away.

use super::env;
use std::ffi::c_char;
use std::ops::Range;
#[cfg(target_vendor = "apple")]
use std::sync::OnceLock;

/// The longest title CRuby writes: its buffer is 1,024 bytes with the NUL.
const LONGEST: usize = 1023;

/// Where `execve` put the strings: the arguments' from `start` to `args`,
/// and the environment's from there to `end`.
#[derive(Clone, Copy)]
struct Area {
    start: usize,
    args: usize,
    end: usize,
}

/// Show `title`, up to a NUL in it, as this process's.
pub fn set(title: &[u8]) {
    // No `ENV` read or write may run while its strings move.
    let _env = env::lock();
    let Some(area) = area() else { return };
    let title = title.split(|&b| b == 0).next().unwrap_or_default();
    let title = &title[..title.len().min(LONGEST)];
    let mut end = area.args;
    // SAFETY: the lock is held, so nothing in the VM changes `environ` under
    // the walk, and each entry of it is a NUL-terminated string.
    if title.len() >= area.args - area.start
        && unsafe { move_strings(environ(), area.args..area.end) }
    {
        end = area.end;
    }
    // SAFETY: `start..end` is this process's own `execve` strings, mapped and
    // writable for as long as the process lives. Nothing in the VM reads the
    // arguments again, since they were copied at start-up, and no entry of
    // `environ` points into the environment's part once it has been moved.
    unsafe { write(area.start as *mut u8, end - area.start, title) }
}

/// Write as much of `title` as leaves room for a NUL, and NULs after it.
///
/// # Safety
///
/// `base` is valid for writes of `room` bytes, and `room` is not 0.
unsafe fn write(base: *mut u8, room: usize, title: &[u8]) {
    let keep = title.len().min(room - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(title.as_ptr(), base, keep);
        std::ptr::write_bytes(base.add(keep), 0, room - keep);
    }
}

/// Point every entry of `list` that lies in `range` at a copy, which lives as
/// long as the process. False when there is no memory for one.
///
/// ponytail: a C library's own thread that reads `environ` without the
/// environment's lock may still hold an old pointer and read the title
/// through it. CRuby moves the strings before any thread starts; doing it at
/// start-up here would charge every program for a title few of them set.
///
/// # Safety
///
/// `list` is null or an array of NUL-terminated strings that a null ends, and
/// nothing else writes it meanwhile.
unsafe fn move_strings(mut list: *mut *mut c_char, range: Range<usize>) -> bool {
    unsafe {
        while !list.is_null() && !(*list).is_null() {
            if range.contains(&(*list as usize)) {
                let size = libc::strlen(*list) + 1;
                // From `malloc`, as the C library's own entries are.
                let copy = libc::malloc(size).cast::<c_char>();
                if copy.is_null() {
                    return false;
                }
                std::ptr::copy_nonoverlapping(*list, copy, size);
                *list = copy;
            }
            list = list.add(1);
        }
    }
    true
}

#[cfg(not(target_vendor = "apple"))]
fn environ() -> *mut *mut c_char {
    unsafe extern "C" {
        static mut environ: *mut *mut c_char;
    }
    // SAFETY: the C library's own variable, read under the environment's lock.
    unsafe { environ }
}

#[cfg(target_vendor = "apple")]
fn environ() -> *mut *mut c_char {
    // SAFETY: answers the address of the C library's `environ`, never null.
    unsafe { *libc::_NSGetEnviron() }
}

/// What `/proc/self/stat` says of the strings. The kernel shows a title past
/// the arguments only when the environment starts right where they end.
#[cfg(target_os = "linux")]
fn area() -> Option<Area> {
    let stat = std::fs::read("/proc/self/stat").ok()?;
    // The command name is in parentheses and may hold anything: the fields
    // count from the last `)`, which ends it. `arg_start`, `arg_end`,
    // `env_start` and `env_end` are fields 48 to 51 (proc(5)); the one after
    // the `)` is field 3.
    let close = stat.iter().rposition(|&b| b == b')')?;
    let fields: Vec<usize> = std::str::from_utf8(&stat[close + 1..])
        .ok()?
        .split_ascii_whitespace()
        .skip(48 - 3)
        .take(4)
        .map_while(|field| field.parse().ok())
        .collect();
    let &[start, args, env_start, env_end] = fields.as_slice() else {
        return None;
    };
    let end = if env_start == args && env_end > args {
        env_end
    } else {
        args
    };
    (start != 0 && start < args).then_some(Area { start, args, end })
}

/// The strings `argv` and then `environ` point at, as far as each starts
/// where the one before it ended. Found once, before the first title is
/// written over them.
#[cfg(target_vendor = "apple")]
fn area() -> Option<Area> {
    static AREA: OnceLock<Option<Area>> = OnceLock::new();
    *AREA.get_or_init(|| {
        /// Where the run of strings that starts at `end` stops.
        ///
        /// # Safety
        ///
        /// `list` is null or an array of C strings that a null ends.
        unsafe fn run(mut list: *mut *mut c_char, mut end: usize) -> usize {
            unsafe {
                while !list.is_null() && !(*list).is_null() && *list as usize == end {
                    end += libc::strlen(*list) + 1;
                    list = list.add(1);
                }
            }
            end
        }
        // SAFETY: both are the C library's own arrays, `argv` as `execve`
        // left it and `environ` read under the environment's lock.
        unsafe {
            let argv = *libc::_NSGetArgv();
            if argv.is_null() || (*argv).is_null() {
                return None;
            }
            let start = *argv as usize;
            let args = run(argv, start);
            let end = run(environ(), args);
            Some(Area { start, args, end })
        }
    })
}

/// ponytail: no title on another system, where CRuby has one through
/// `setproctitle(3)` on the BSDs. Rosicler is built for Linux and macOS.
#[cfg(not(any(target_os = "linux", target_vendor = "apple")))]
fn area() -> Option<Area> {
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::ffi::CStr;

    #[test]
    fn a_title_leaves_room_for_its_nul_and_clears_the_rest() {
        for (title, want) in [
            (&b"ab"[..], &b"ab\0\0\0"[..]),
            (b"", b"\0\0\0\0\0"),
            (b"longer", b"long\0"),
        ] {
            let mut area = *b"-----";
            // SAFETY: all of `area`, which nothing else uses.
            unsafe { write(area.as_mut_ptr(), area.len(), title) };
            assert_eq!(area, want);
        }
    }

    #[test]
    fn only_the_strings_in_the_range_move_and_they_keep_their_text() {
        let mut area = *b"A=1\0B=\0";
        let mut other = *b"C=3\0";
        let base: *mut c_char = area.as_mut_ptr().cast();
        let kept: *mut c_char = other.as_mut_ptr().cast();
        // SAFETY: `B=` starts four bytes into the eight of `area`.
        let mut list = [base, kept, unsafe { base.add(4) }, std::ptr::null_mut()];
        let range = base as usize..base as usize + area.len();
        // SAFETY: three strings and the null that ends them, all this test's.
        unsafe {
            assert!(move_strings(list.as_mut_ptr(), range.clone()));
            write(base.cast(), range.len(), b"title");
            assert_eq!(list[1], kept);
            assert!(!range.contains(&(list[0] as usize)) && !range.contains(&(list[2] as usize)));
            let text = [0, 1, 2].map(|i| CStr::from_ptr(list[i]).to_bytes());
            assert_eq!(text, [&b"A=1"[..], b"C=3", b"B="]);
            libc::free(list[0].cast());
            libc::free(list[2].cast());
            assert!(move_strings(std::ptr::null_mut(), range));
        }
    }
}
