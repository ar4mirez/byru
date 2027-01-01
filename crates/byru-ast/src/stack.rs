//! The native stack that walking a deeply nested tree takes.
//!
//! Source text nests as deeply as whoever wrote it likes, and every pass over
//! its tree is recursive. A pass that ran off the end of the thread's stack
//! would end the process, where Ruby raises an exception. Two things keep
//! that from happening, and they answer different questions:
//!
//! - **Is there stack for the next level?** Asked of the thread itself, not
//!   guessed from a depth: [`deeper`] looks at how much is left where a walk
//!   recurses and goes on in a new segment when it is short, and [`with`] is
//!   for code that cannot ask as it goes, such as Prism's C or a destructor.
//!   So a walk is safe whatever thread it is on, however much of that
//!   thread's stack its caller used, and in a debug build, whose frames are
//!   several times larger.
//! - **Is this too deep?** [`MAX_DEPTH`] and [`MAX_BODIES`], counted once,
//!   where the tree is built. They bound the memory a program can ask for, not
//!   the stack, and past them the program gets a `SystemStackError`.

/// How deep a tree may nest: past where CRuby 4.0.10 stops on its main
/// thread's 8 MiB, for every shape. The one that gets furthest there is
/// `A::A::A...`, between 170,000 and 200,000.
///
/// A tree this deep takes some 300 MiB of stack to build. The frames of a
/// debug build are ten times the size, so it stops at a tenth of the depth.
pub const MAX_DEPTH: u32 = if cfg!(debug_assertions) {
    20_000
} else {
    200_000
};

/// How many bodies (blocks, lambdas, methods, classes) may be open inside one
/// another. CRuby 4.0.10 gets to 3,712. Lower than [`MAX_DEPTH`] because each
/// compiled body lists the locals of every scope around it, so what they take
/// grows with the square of this.
pub const MAX_BODIES: u32 = 4_096;

/// How many levels a walk goes between two looks at the stack. Asking is
/// cheap but for the first time on a thread, which on Linux's main thread
/// reads `/proc/self/maps`: a program that nests less than this never asks.
const EVERY: u32 = 16;

/// The least stack left for [`EVERY`] levels and whatever they call. A level
/// of the compiler, the largest, takes some 2 KiB optimised and 30 KiB not.
const SPARE: usize = if cfg!(debug_assertions) {
    2 << 20
} else {
    512 << 10
};

/// What a walk that runs short goes on with.
const SEGMENT: usize = 4 * SPARE;

/// The least that is asked for: below it the stack is taken to be there, as
/// for any other call.
const UNASKED: usize = 1 << 20;

/// Go one level down in a recursive walk, `depth` levels in, with enough
/// native stack to do it.
///
/// Every cycle of the recursion has to go through one of these.
#[inline(always)]
pub fn deeper<R>(depth: u32, walk: impl FnOnce() -> R) -> R {
    if depth % EVERY == EVERY - 1 && runs_short() {
        stacker::grow(SEGMENT, walk)
    } else {
        walk()
    }
}

/// [`deeper`] for a walk that keeps no count of its levels, which looks at the
/// stack on each.
pub fn deep<R>(walk: impl FnOnce() -> R) -> R {
    deeper(EVERY - 1, walk)
}

/// Whether too little of the stack is left for [`deeper`] to go on in it, or
/// there is no telling.
#[cold]
#[inline(never)]
fn runs_short() -> bool {
    stacker::remaining_stack().is_none_or(|left| left < SPARE)
}

/// Run `walk` with at least `bytes` of native stack, or what there is to have.
///
/// The pages come from the system as they are touched, so asking for more
/// than is used costs address space alone.
#[inline(always)]
pub fn with<R>(bytes: usize, walk: impl FnOnce() -> R) -> R {
    if bytes <= UNASKED {
        walk()
    } else {
        reserve(bytes, walk)
    }
}

/// The most that is asked for without finding out whether it is there: past
/// what any ordinary source or pattern takes.
const ORDINARY: usize = 32 << 20;

/// [`with`], for a caller that decides itself what is worth asking for.
///
/// How much is asked for is an estimate, and often far too high, so a system
/// that will not give that much gives half of it, or half of that: where
/// `stacker` would panic.
pub fn reserve<R>(bytes: usize, walk: impl FnOnce() -> R) -> R {
    let here = stacker::remaining_stack().is_some_and(|left| left >= bytes);
    let bytes = if here { bytes } else { available(bytes) };
    stacker::maybe_grow(bytes, bytes, walk)
}

/// `bytes`, or as much of it as leaves the walk that much memory again.
fn available(mut bytes: usize) -> usize {
    while bytes > ORDINARY {
        let mut probe = Vec::<u8>::new();
        let had = probe.try_reserve_exact(bytes.saturating_mul(2)).is_ok();
        std::hint::black_box(&probe);
        if had {
            break;
        }
        bytes /= 2;
    }
    bytes
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A walk whose every level takes more than its share of a segment's
    /// spare, on a thread with little stack to begin with.
    #[test]
    fn a_walk_goes_deeper_than_its_thread() {
        fn walk(depth: u32, to: u32) -> u32 {
            let frame = std::hint::black_box([depth; 1024]);
            if depth == to {
                return depth;
            }
            deeper(depth, || walk(depth + 1, to)) + frame[1023] - depth
        }
        let to = if cfg!(miri) { 40 } else { 5_000 };
        let thread = std::thread::Builder::new()
            .stack_size(4 << 20)
            .spawn(move || walk(0, to));
        assert_eq!(thread.unwrap().join().unwrap(), to);
    }

    /// No system has this much, and the walk does not need it.
    #[test]
    #[cfg_attr(miri, ignore = "allocates for real what it can")]
    fn a_stack_that_cannot_be_had_is_a_smaller_one() {
        assert_eq!(with(usize::MAX / 4, || 42), 42);
    }

    #[test]
    fn a_sized_stack_holds_what_was_asked_for() {
        fn walk(left: u32) -> u32 {
            let frame = std::hint::black_box([left; 256]);
            if left == 0 {
                0
            } else {
                walk(left - 1) + frame[255] / left
            }
        }
        let levels = if cfg!(miri) { 40 } else { 20_000 };
        assert_eq!(with(64 << 20, || walk(levels)), levels);
    }
}
