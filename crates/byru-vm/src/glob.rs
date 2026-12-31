//! `File.fnmatch` and the patterns of `Dir.glob`: cutting one into segments,
//! matching a name against one, and what its braces stand for.
//!
//! CRuby's `bracket`, `fnmatch_helper`, `fnmatch`, `has_magic`,
//! `find_dirsep`, `remove_backslashes`, `glob_make_pattern`, `fnmatch_brace`
//! and `ruby_brace_expand` (`dir.c`), over the bytes, a character at a time
//! where those go a character at a time. The walk over the directories is
//! `core/file.rb`'s. Neither a pattern nor a path has a NUL in it, so a read
//! past the end answers 0, where C has the terminating one.

use crate::strings;

/// `File::FNM_NOESCAPE` and the rest.
pub const NOESCAPE: i64 = 0x01;
pub const PATHNAME: i64 = 0x02;
pub const DOTMATCH: i64 = 0x04;
pub const CASEFOLD: i64 = 0x08;
pub const EXTGLOB: i64 = 0x10;

/// A broken character where its code is needed, which CRuby's
/// `rb_enc_codepoint` refuses with an `ArgumentError`; the encoding it was read
/// in.
#[derive(Debug, PartialEq, Eq)]
pub struct Broken(pub u8);

/// Bytes read as the characters of an ASCII-compatible encoding; a path is in
/// no other.
#[derive(Clone, Copy)]
struct Text<'a> {
    bytes: &'a [u8],
    encoding: u8,
}

impl<'a> Text<'a> {
    fn at(self, index: usize) -> u8 {
        self.bytes.get(index).copied().unwrap_or(0)
    }

    /// Where the character at `index` ends, a broken one being a byte:
    /// `rb_enc_mbclen`.
    fn next(self, index: usize) -> usize {
        match self.at(index) {
            0..=0x7f => index + 1,
            _ => index + strings::char_len(self.encoding, self.bytes, index).unwrap_or(1),
        }
    }

    fn slice(self, from: usize, to: usize) -> &'a [u8] {
        self.bytes.get(from..to).unwrap_or_default()
    }

    fn broken(self, index: usize) -> bool {
        strings::valid(self.encoding, self.slice(index, self.next(index))) == Some(false)
    }

    /// `rb_enc_codepoint`, and with `nocase` `rb_enc_toupper` of it, which
    /// knows ASCII's letters only. It is the bytes as one big-endian number,
    /// which orders and compares as the code does in every encoding here,
    /// UTF-8 and CESU-8 included.
    fn code(self, index: usize, nocase: bool) -> Result<u64, Broken> {
        if self.broken(index) {
            return Err(Broken(self.encoding));
        }
        Ok(match self.slice(index, self.next(index)) {
            &[byte] if nocase => u64::from(byte.to_ascii_uppercase()),
            bytes => bytes
                .iter()
                .fold(0, |code, &byte| code << 8 | u64::from(byte)),
        })
    }
}

/// `bracket`: a `[...]` whose inside starts at `p`, against the character of
/// `string` at `s`. Where the pattern goes on after the `]`, or `None` when it
/// does not match or has no `]`.
fn bracket(
    pattern: Text<'_>,
    mut p: usize,
    string: Text<'_>,
    s: usize,
    flags: i64,
) -> Result<Option<usize>, Broken> {
    let nocase = flags & CASEFOLD != 0;
    let escape = flags & NOESCAPE == 0;
    let end = pattern.bytes.len();
    let same = |from: usize, to: usize| string.bytes[s..].starts_with(pattern.slice(from, to));
    let mut ok = false;
    let mut not = false;
    if matches!(pattern.at(p), b'!' | b'^') {
        not = true;
        p += 1;
    }
    while pattern.at(p) != b']' {
        let first = p + usize::from(escape && pattern.at(p) == b'\\');
        if first >= end {
            return Ok(None);
        }
        let first_end = pattern.next(first);
        p = first_end;
        if p >= end {
            return Ok(None);
        }
        if pattern.at(p) == b'-' && pattern.at(p + 1) != b']' {
            let last = p + 1 + usize::from(escape && pattern.at(p + 1) == b'\\');
            if last >= end {
                return Ok(None);
            }
            p = pattern.next(last);
            if ok {
                continue;
            }
            if !same(first, first_end) && !same(last, p) {
                let code = string.code(s, nocase)?;
                if code < pattern.code(first, nocase)? || code > pattern.code(last, nocase)? {
                    continue;
                }
            }
        } else {
            if ok {
                continue;
            }
            // CRuby compares the letter in either case with what comes after
            // the one just read, so `[ab]` has a `B` in it and no `A`.
            if !same(first, first_end)
                && (!nocase || string.code(s, true)? != pattern.code(p, true)?)
            {
                continue;
            }
        }
        ok = true;
    }
    Ok((ok != not).then_some(p + 1))
}

/// `fnmatch_helper`: one segment of the path with `FNM_PATHNAME`, and all of
/// it without. Whether it matched, `p` and `s` left where each side stopped.
fn segment(
    pattern: Text<'_>,
    p: &mut usize,
    string: Text<'_>,
    s: &mut usize,
    flags: i64,
) -> Result<bool, Broken> {
    let pathname = flags & PATHNAME != 0;
    let nocase = flags & CASEFOLD != 0;
    let escape = flags & NOESCAPE == 0;
    let unescape = |p: usize| p + usize::from(escape && pattern.at(p) == b'\\');
    let ends = |text: Text<'_>, index: usize| {
        index >= text.bytes.len() || (pathname && text.bytes[index] == b'/')
    };
    // Only a period matches a leading one.
    if flags & DOTMATCH == 0 && string.at(*s) == b'.' && pattern.at(unescape(*p)) != b'.' {
        return Ok(false);
    }
    // The last `*`: what is after it, and what it leaves to that.
    let mut star = None;
    loop {
        match pattern.at(*p) {
            b'*' => {
                while pattern.at(*p) == b'*' {
                    *p += 1;
                }
                if ends(pattern, unescape(*p)) {
                    *p = unescape(*p);
                    return Ok(true);
                }
                if ends(string, *s) {
                    return Ok(false);
                }
                star = Some((*p, *s));
                continue;
            }
            b'?' => {
                if ends(string, *s) {
                    return Ok(false);
                }
                *p += 1;
                *s = string.next(*s);
                continue;
            }
            b'[' => {
                if ends(string, *s) {
                    return Ok(false);
                }
                if let Some(after) = bracket(pattern, *p + 1, string, *s, flags)? {
                    *p = after;
                    *s = string.next(*s);
                    continue;
                }
            }
            _ => {
                *p = unescape(*p);
                if ends(string, *s) {
                    return Ok(ends(pattern, *p));
                }
                if !ends(pattern, *p) && !pattern.broken(*p) {
                    let after = pattern.next(*p);
                    let same = pattern.slice(*p, after);
                    if string.bytes[*s..].starts_with(same) {
                        *p = after;
                        *s += same.len();
                        continue;
                    }
                    if nocase && pattern.code(*p, true)? == string.code(*s, true)? {
                        *p = after;
                        *s = string.next(*s);
                        continue;
                    }
                }
            }
        }
        // Failed: the last `*` takes one more character.
        let Some((after, left)) = star else {
            return Ok(false);
        };
        let left = string.next(left);
        star = Some((after, left));
        (*p, *s) = (after, left);
    }
}

/// `fnmatch`: whether all of `string` matches all of `pattern`.
fn matches(pattern: Text<'_>, string: Text<'_>, flags: i64) -> Result<bool, Broken> {
    let (mut p, mut s) = (0, 0);
    if flags & PATHNAME == 0 {
        return segment(pattern, &mut p, string, &mut s, flags);
    }
    let recursive = |p: usize| {
        pattern
            .bytes
            .get(p..)
            .is_some_and(|b| b.starts_with(b"**/"))
    };
    let separator = |mut s: usize| {
        while !matches!(string.at(s), 0 | b'/') {
            s = string.next(s);
        }
        s
    };
    // The last `**/`: what is after it, and what it leaves to that.
    let mut last = None;
    loop {
        if recursive(p) {
            while recursive(p) {
                p += 3;
            }
            last = Some((p, s));
        }
        if segment(pattern, &mut p, string, &mut s, flags)? {
            s = separator(s);
            match (p < pattern.bytes.len(), s < string.bytes.len()) {
                (true, true) => {
                    p += 1;
                    s += 1;
                    continue;
                }
                (false, false) => return Ok(true),
                _ => {}
            }
        }
        // Failed: the last `**/` takes one more directory, unless a period
        // starts it.
        let Some((after, left)) = last else {
            return Ok(false);
        };
        if flags & DOTMATCH == 0 && string.at(left) == b'.' {
            return Ok(false);
        }
        let left = separator(left);
        if left >= string.bytes.len() {
            return Ok(false);
        }
        last = Some((after, left + 1));
        (p, s) = (after, left + 1);
    }
}

/// `File.fnmatch`, each side its encoding and its bytes. Two that do not go
/// together do not match, unless with `FNM_EXTGLOB`. That one has the path
/// read in the pattern's encoding, whatever its own.
pub fn fnmatch(pattern: (u8, &[u8]), path: (u8, &[u8]), flags: i64) -> Result<bool, Broken> {
    fn text(bytes: &[u8], encoding: u8) -> Text<'_> {
        Text { bytes, encoding }
    }
    if flags & EXTGLOB == 0 {
        return match strings::compatible(pattern, path) {
            None => Ok(false),
            Some(encoding) => matches(text(pattern.1, encoding), text(path.1, encoding), flags),
        };
    }
    let encoding = pattern.0;
    let ascii = encoding == path.0 || (strings::ascii_compatible(path.0) && path.1.is_ascii());
    let mut matched = Ok(false);
    expand(pattern.1, encoding, flags, |one| {
        // CRuby answers `FNM_NOMATCH`, 1, for two that do not go together,
        // where 1 is that they match. Measured on ruby 4.0.10.
        matched = if ascii || (strings::ascii_compatible(path.0) && one.is_ascii()) {
            matches(text(one, encoding), text(path.1, encoding), flags)
        } else {
            Ok(true)
        };
        matched != Ok(false)
    });
    matched
}

/// `ruby_brace_expand`: every pattern the `{a,b}`s of `pattern` make, nested
/// ones included, in order, until `each` answers true. A backslash keeps the
/// character after it, and a `{` without its `}` makes nothing.
pub fn expand(pattern: &[u8], encoding: u8, flags: i64, mut each: impl FnMut(&[u8]) -> bool) {
    let escape = flags & NOESCAPE == 0;
    // What is left to expand, the next one last: not a recursion, which a
    // pattern of many braces would take deep.
    let mut left = vec![pattern.to_vec()];
    while let Some(bytes) = left.pop() {
        let text = Text {
            bytes: &bytes,
            encoding,
        };
        let Some((open, close)) = braces(text, escape) else {
            if each(&bytes) {
                return;
            }
            continue;
        };
        let Some(close) = close else { continue };
        let first = left.len();
        let mut p = open;
        while p < close {
            p += 1;
            let start = p;
            let mut nest = 0;
            while p < close && !(text.at(p) == b',' && nest == 0) {
                match text.at(p) {
                    b'{' => nest += 1,
                    b'}' => nest -= 1,
                    b'\\' if escape => {
                        p += 1;
                        if p == close {
                            break;
                        }
                    }
                    _ => {}
                }
                p = text.next(p);
            }
            left.push([&bytes[..open], &bytes[start..p], &bytes[close + 1..]].concat());
        }
        left[first..].reverse();
    }
}

/// The first `{`, and the `}` that closes it when one does.
fn braces(text: Text<'_>, escape: bool) -> Option<(usize, Option<usize>)> {
    let mut open = None;
    let mut nest = 0;
    let mut p = 0;
    while p < text.bytes.len() {
        match text.at(p) {
            b'{' => {
                open = open.or(Some(p));
                nest += 1;
            }
            b'}' if open.is_some() => {
                nest -= 1;
                if nest == 0 {
                    return open.map(|open| (open, Some(p)));
                }
            }
            b'\\' if escape => p += 1,
            _ => {}
        }
        p = text.next(p);
    }
    open.map(|open| (open, None))
}

/// What a segment of a glob asks of the walk.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    /// A name, or several with the `/`s between them, to be joined as it is.
    Plain,
    /// `*`, `?` or `[` in it: the directory's names are matched with it.
    Magical,
    /// A `{` in it.
    Brace,
    /// `**/`, however many.
    Recursive,
    /// The end of a pattern that ends in a `/`: a directory.
    MatchDir,
    /// The end of any other.
    MatchAll,
}

/// A segment, and where in the pattern it is.
pub type Segment = (Kind, std::ops::Range<usize>);

/// `glob_make_pattern`: the segments of `pattern`, the last one a `MatchDir`
/// or a `MatchAll`. Plain segments before any `**/` are one, the `/`s
/// between them, however many, kept as written.
pub fn cut(pattern: &[u8], encoding: u8, flags: i64) -> Vec<Segment> {
    let text = Text {
        bytes: pattern,
        encoding,
    };
    let escape = flags & NOESCAPE == 0;
    let end = pattern.len();
    let recursive = |p: usize| pattern[p.min(end)..].starts_with(b"**/");
    let mut segments = Vec::new();
    let mut p = 0;
    let mut dir = false;
    let mut recursed = false;
    while p < end {
        if recursive(p) {
            let start = p;
            while recursive(p) {
                p += 3;
                while text.at(p) == b'/' {
                    p += 1;
                }
            }
            segments.push((Kind::Recursive, start..p));
            dir = true;
            recursed = true;
            continue;
        }
        let mut stop = separator(text, p, escape);
        let kind = magic(text, p, stop, escape);
        if kind == Kind::Plain && !recursed && stop < end {
            loop {
                let next = separator(text, stop + 1, escape);
                if next >= end || magic(text, stop + 1, next, escape) != Kind::Plain {
                    break;
                }
                stop = next;
            }
        }
        segments.push((kind, p..stop));
        dir = stop < end;
        p = stop + usize::from(dir);
    }
    let last = if dir { Kind::MatchDir } else { Kind::MatchAll };
    segments.push((last, end..end));
    segments
}

/// `find_dirsep`: the `/` that ends the segment at `p`, or the end. One after
/// a `[` or a `{` that is still open does not, nor an escaped one.
fn separator(text: Text<'_>, mut p: usize, escape: bool) -> usize {
    let mut open = false;
    while p < text.bytes.len() {
        match text.at(p) {
            b'[' | b'{' => open = true,
            b']' | b'}' => open = false,
            b'/' if !open => return p,
            // A byte of what is escaped, not all of its character.
            b'\\' if escape => p += 1,
            _ => {
                p = text.next(p);
                continue;
            }
        }
        p += 1;
    }
    text.bytes.len()
}

/// `has_magic`, `Plain`, `Magical` or `Brace`.
fn magic(text: Text<'_>, mut p: usize, end: usize, escape: bool) -> Kind {
    let mut kind = Kind::Plain;
    while p < end {
        match text.at(p) {
            b'{' => return Kind::Brace,
            b'*' | b'?' | b'[' => kind = Kind::Magical,
            b'\\' if escape => p += 1,
            _ => {}
        }
        p = text.next(p);
    }
    kind
}

/// `remove_backslashes`: a backslash keeps the character after it, and goes.
#[must_use]
pub fn unescape(segment: &[u8], encoding: u8) -> Vec<u8> {
    let text = Text {
        bytes: segment,
        encoding,
    };
    let mut out = Vec::with_capacity(segment.len());
    let mut p = 0;
    while p < segment.len() {
        p += usize::from(segment[p] == b'\\');
        let next = text.next(p);
        out.extend_from_slice(text.slice(p, next));
        p = next;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::strings::{US_ASCII, UTF_8};

    fn matched(pattern: &str, path: &str, flags: i64) -> bool {
        fnmatch((UTF_8, pattern.as_bytes()), (UTF_8, path.as_bytes()), flags)
            .expect("nothing broken")
    }

    fn expanded(pattern: &str) -> Vec<String> {
        let mut out = Vec::new();
        expand(pattern.as_bytes(), UTF_8, 0, |one| {
            out.push(String::from_utf8(one.to_vec()).expect("UTF-8"));
            false
        });
        out
    }

    #[test]
    fn stars_and_brackets_match_characters() {
        assert!(matched("*.rb", "a.rb", 0));
        assert!(!matched("*.rb", ".a.rb", 0));
        assert!(matched("*.rb", ".a.rb", DOTMATCH));
        assert!(matched("?", "é", 0));
        assert!(matched("[à-ü]", "é", 0));
        assert!(!matched("[^é]", "é", 0));
        assert!(!matched("[a", "a", 0));
        assert!(matched("\\*", "*", 0));
        assert!(matched("a*b*c", "axxbxbxc", 0));
    }

    /// Measured on ruby 4.0.10.
    #[test]
    fn a_bracket_folds_case_as_cruby_does() {
        assert!(matched("[a-c]", "B", CASEFOLD));
        assert!(matched("[ab]", "B", CASEFOLD));
        assert!(!matched("[ab]", "A", CASEFOLD));
        assert!(!matched("É", "é", CASEFOLD));
    }

    #[test]
    fn directories_are_kept_apart_and_recursed_into() {
        assert!(matched("*", "a/b", 0));
        assert!(!matched("*", "a/b", PATHNAME));
        assert!(matched("**/c", "a/b/c", PATHNAME));
        assert!(matched("a/**/c", "a/c", PATHNAME));
        assert!(!matched("**/c", "a/.b/c", PATHNAME));
        assert!(!matched("a/**/", "a/c", PATHNAME));
    }

    #[test]
    fn a_broken_character_has_no_code() {
        let flags = 0;
        assert_eq!(
            fnmatch((UTF_8, b"[a-z]"), (UTF_8, b"\xff"), flags),
            Err(Broken(UTF_8))
        );
        assert_eq!(
            fnmatch((UTF_8, b"[\xff]"), (UTF_8, b"\xff"), flags),
            Ok(true)
        );
        assert_eq!(
            fnmatch((UTF_8, b"\xff"), (UTF_8, b"\xff"), flags),
            Ok(false)
        );
    }

    #[test]
    fn encodings_that_do_not_go_together_do_not_match() {
        let (e, path) = ("é".as_bytes(), (UTF_8, "é".as_bytes()));
        assert_eq!(fnmatch((strings::BINARY, e), path, 0), Ok(false));
        assert_eq!(fnmatch((US_ASCII, b"?"), path, 0), Ok(true));
        assert_eq!(fnmatch((US_ASCII, b"?"), path, EXTGLOB), Ok(false));
        assert_eq!(fnmatch((US_ASCII, b"??"), path, EXTGLOB), Ok(true));
        assert_eq!(fnmatch((strings::BINARY, e), path, EXTGLOB), Ok(true));
    }

    #[test]
    fn braces_nest_and_are_escaped() {
        assert_eq!(expanded("a{b,c{d,e}}f"), ["abf", "acdf", "acef"]);
        assert_eq!(expanded("{a,b}{c,d}"), ["ac", "ad", "bc", "bd"]);
        assert_eq!(expanded("\\{a,b}"), ["\\{a,b}"]);
        assert_eq!(expanded("{a\\,b}"), ["a\\,b"]);
        assert_eq!(expanded("{}x"), ["x"]);
        assert!(expanded("a{b").is_empty());
        // More than a recursion would have stack for; Miri takes the square of it.
        let many = if cfg!(miri) { 50 } else { 5000 };
        assert_eq!(expanded(&"{a}".repeat(many)), ["a".repeat(many)]);
    }

    #[test]
    fn a_pattern_is_cut_at_its_separators() {
        let cut = |pattern: &'static str| -> Vec<(Kind, &'static str)> {
            cut(pattern.as_bytes(), UTF_8, 0)
                .into_iter()
                .map(|(kind, range)| (kind, &pattern[range]))
                .collect()
        };
        assert_eq!(cut(""), [(Kind::MatchAll, "")]);
        assert_eq!(
            cut("a//b/c*/d/"),
            [
                (Kind::Plain, "a//b"),
                (Kind::Magical, "c*"),
                (Kind::Plain, "d"),
                (Kind::MatchDir, "")
            ]
        );
        assert_eq!(
            cut("**//**/a/b"),
            [
                (Kind::Recursive, "**//**/"),
                (Kind::Plain, "a"),
                (Kind::Plain, "b"),
                (Kind::MatchAll, "")
            ]
        );
        assert_eq!(
            cut("a{b/c}/[d/e"),
            [
                (Kind::Brace, "a{b/c}"),
                (Kind::Magical, "[d/e"),
                (Kind::MatchAll, "")
            ]
        );
    }

    #[test]
    fn a_backslash_goes_and_what_it_keeps_stays() {
        assert_eq!(unescape(b"a\\*\\\\b\\", UTF_8), b"a*\\b");
    }

    /// Every encoding a path can be in is one whose characters are known.
    #[test]
    fn every_ascii_compatible_encoding_has_character_boundaries() {
        for encoding in 0..crate::encoding_table::ENCODINGS.len() {
            let encoding = u8::try_from(encoding).expect("an index");
            if strings::ascii_compatible(encoding) {
                assert!(strings::char_len(encoding, b"\xa4\xa2", 0).is_some());
            }
        }
    }
}
