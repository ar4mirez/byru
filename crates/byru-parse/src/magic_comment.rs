//! A file's encoding comment (`# encoding: x`), as Ruby 4.0 reads it.

#![allow(unsafe_code)]

use std::ffi::{CStr, c_char};

use ruby_prism_sys::{
    pm_arena_free, pm_arena_new, pm_options_encoding_set, pm_options_free, pm_options_new,
    pm_parse, pm_parser_free, pm_parser_new, pm_parser_t,
};

unsafe extern "C" {
    /// Not among the functions `ruby-prism-sys` binds.
    fn pm_parser_encoding_name(parser: *const pm_parser_t) -> *const c_char;
}

/// Prism's message for a comment that names no encoding it knows.
pub(crate) const UNKNOWN: &str = "unknown or invalid encoding in the magic comment";

/// Whether Ruby 4.0 looks for the comment: after a `#!` line that does not say
/// `ruby`, as in `#!/usr/bin/env rackup`, it does not, and the file is UTF-8.
/// Prism 2 does, and has to be told.
pub(crate) fn is_read(source: &[u8]) -> bool {
    let first = source.split(|&b| b == b'\n').next().unwrap_or_default();
    !first.starts_with(b"#!") || first.windows(4).any(|word| word == b"ruby")
}

/// The encoding the source's comment names, by Prism's name for it, or None
/// for a source with no such comment.
///
/// Prism answers, so what the literals are given is the encoding the source
/// was read in. It is asked twice, with a different encoding to start from:
/// only a comment makes the two answers the same.
pub(crate) fn encoding(source: &[u8]) -> Option<String> {
    // Ruby reads the comment on the first line, or on the second after a
    // `#!` line.
    let end = source
        .iter()
        .enumerate()
        .filter(|&(_, &byte)| byte == b'\n')
        .nth(1)
        .map_or(source.len(), |(at, _)| at + 1);
    let head = &source[..end];
    let names_one = |word: &[u8]| word.eq_ignore_ascii_case(b"coding");
    if !is_read(source) || !head.windows(6).any(names_one) {
        return None;
    }
    let name = read_starting_in(head, c"UTF-8");
    (name == read_starting_in(head, c"US-ASCII")).then_some(name)
}

/// The encoding Prism ends in, reading `source` in `start` until a comment
/// says otherwise.
fn read_starting_in(source: &[u8], start: &CStr) -> String {
    // SAFETY: each object is freed once, after the last use of it, the parser
    // before the arena and the options it was made with. `source` and `start`
    // outlive the parser. The name is a NUL-terminated string in Prism's
    // static table of encodings.
    unsafe {
        let arena = pm_arena_new();
        let options = pm_options_new();
        pm_options_encoding_set(options, start.as_ptr(), start.count_bytes());
        let parser = pm_parser_new(arena, source.as_ptr(), source.len(), options);
        pm_parse(parser);
        let name = CStr::from_ptr(pm_parser_encoding_name(parser))
            .to_string_lossy()
            .into_owned();
        pm_parser_free(parser);
        pm_options_free(options);
        pm_arena_free(arena);
        name
    }
}

/// The source with an encoding comment Prism refuses written as Ruby 4.0
/// reads it, given where Prism says the encoding's name is, or None when 4.0
/// refuses it too.
///
/// 4.0 takes any name that starts with `utf-8` for UTF-8, and stops another at
/// the first character that is in no encoding's name, as in `euc-jp.`, unless
/// it is in quotes. Prism 2 does neither. What 4.0 does not read is blanked,
/// so nothing in the source moves.
pub(crate) fn as_ruby_4_0(source: &[u8], start: usize, end: usize) -> Option<Vec<u8>> {
    let value = source.get(start..end)?;
    let quoted = start > 0 && source[start - 1] == b'"';
    let read = if value
        .get(..5)
        .is_some_and(|prefix| prefix.eq_ignore_ascii_case(b"utf-8"))
    {
        5
    } else if quoted {
        return None;
    } else {
        value
            .iter()
            .position(|&b| !(b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_')))
            .unwrap_or(value.len())
    };
    if read == 0 || read == value.len() {
        return None;
    }
    let closed = quoted && source.get(end) == Some(&b'"');
    let mut source = source.to_vec();
    if quoted {
        source[start - 1] = b' ';
    }
    for byte in &mut source[start + read..end + usize::from(closed)] {
        // A quote that is not closed takes in the end of the line.
        if *byte != b'\n' {
            *byte = b' ';
        }
    }
    Some(source)
}
