//! `Regexp` and `MatchData` objects, and the table of compiled patterns.
//!
//! A compiled [`Regex`] is a Rust structure with no Ruby shape, so it does not
//! live in the heap. It lives here, in a per-heap table, and the `Regexp`
//! object holds an index into it — the same arrangement [`Definitions`] uses
//! for method bodies.
//!
//! The literal cache is the one part of this table the collector has to know
//! about. Ruby caches a regexp literal, so `2.times { rs << /foo/ }` pushes the
//! *same* object twice, and `regexp_spec.rb` checks it with `equal?`. A cached
//! object is reachable from nothing else, so [`Regexps::each_root`] hands it to
//! the marker.
//!
//! [`Definitions`]: crate::method::Definitions

use crate::bytecode::Iseq;
use crate::{Payload, Value};
use byru_regex::{Flags, Regex};
use std::collections::HashMap;
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Slot layout of a `Regexp` object.
mod regexp_slot {
    /// Index into [`super::Regexps::compiled`].
    pub const INDEX: usize = 0;
    /// The source, as a `String` object, so `#source` is a slot read.
    pub const SOURCE: usize = 1;
    /// `Regexp#options`, as a fixnum.
    pub const OPTIONS: usize = 2;
    pub const COUNT: u32 = 3;
}

/// Slot layout of a `MatchData` object.
mod match_slot {
    /// The `Regexp` that matched, or the frozen `String` a `sub` or `gsub`
    /// looked for: `MatchData#regexp` makes a `Regexp` of that when asked.
    pub const REGEXP: usize = 0;
    pub const SUBJECT: usize = 1;
    /// An `Array` of `2 * (groups + 1)` fixnums, `nil` where a group took no
    /// part. Character offsets, because that is what `MatchData#begin` answers.
    pub const OFFSETS: usize = 2;
    pub const COUNT: u32 = 3;
}

pub use match_slot::COUNT as MATCH_SLOTS;
pub use match_slot::{OFFSETS as MATCH_OFFSETS, REGEXP as MATCH_REGEXP, SUBJECT as MATCH_SUBJECT};
pub use regexp_slot::COUNT as REGEXP_SLOTS;
pub use regexp_slot::{INDEX as REGEXP_INDEX, OPTIONS as REGEXP_OPTIONS, SOURCE as REGEXP_SOURCE};

/// `Regexp::FIXEDENCODING`: the pattern matches only in its own encoding.
pub const FIXEDENCODING: i64 = 16;
/// `Regexp::NOENCODING`: the `/n` flag.
pub const NOENCODING: i64 = 32;

/// Where a regexp literal's options carry the encoding its `/u`, `/e` or `/s`
/// fixed it to, as the encoding's index plus one, so a literal and an
/// interpolation hand the constructor one integer. Never stored: the
/// constructor takes these bits off before `Regexp#options` can see them.
pub const LITERAL_ENCODING_SHIFT: u32 = 8;

/// A match that was asked to stop: a signal, or a kill or raise from another
/// thread, which the Ruby side meets before the match is made again.
#[derive(Clone, Copy)]
pub struct Stopped {
    /// How long it had been matching. Made again, it does not listen until it
    /// has been at it for twice as long, so that signals that keep coming
    /// delay it and do not keep it from ending.
    pub spent: Duration,
    /// When it was due to give up, which its `timeout:` said when it began.
    pub deadline: Option<Instant>,
}

/// Every pattern this heap has compiled, plus the literal cache.
#[derive(Default)]
pub struct Regexps {
    compiled: Vec<Arc<Regex>>,
    /// `(source, options, source encoding)` to the one `Regexp` object a
    /// literal answers with.
    cache: HashMap<(String, i64, u8), Value>,
    /// `Regexp.timeout`: how long any match may run, unless its pattern says.
    timeout: Option<Duration>,
    /// The `timeout:` a `Regexp.new` gave, by the compiled pattern's index.
    timeouts: HashMap<usize, Duration>,
    /// Set by a match that stopped, for the primitive that made it to take,
    /// and by `Regexp#__resume__`, for the match it makes again. Either is
    /// taken before anything else can run.
    pub stopped: Option<Stopped>,
    /// `/o` sites, keyed by the body they are in and their index within it.
    ///
    /// Not keyed by source: `/o` answers the *first* interpolation for ever, so
    /// two calls with different values share one object. The `Arc<Iseq>` is
    /// held rather than just its address — that is what makes the address a
    /// unique key, because a body this map refers to cannot be dropped and have
    /// another allocated where it was.
    once: HashMap<(usize, u32), (Arc<Iseq>, Value)>,
    /// Interned frozen Strings, by content (#21): what `"abc".freeze` and a
    /// literal under `# frozen_string_literal: true` answer, one object per
    /// content — CRuby's fstring table. Here because this is the heap's traced
    /// literal cache, and a frozen literal is a literal.
    ///
    /// The flag is whether the entry is a root. A literal's is: CRuby's iseq
    /// holds its fstring, and nothing here holds a literal's value but this
    /// table. One `String#-@` made is not (#384): the table is weak for it, as
    /// CRuby's is, and lets it go once nothing else references it.
    strings: HashMap<(Vec<u8>, u8), (Value, bool)>,
}

impl Regexps {
    #[must_use]
    pub fn new() -> Regexps {
        Regexps {
            compiled: Vec::new(),
            cache: HashMap::new(),
            timeout: None,
            timeouts: HashMap::new(),
            stopped: None,
            once: HashMap::new(),
            strings: HashMap::new(),
        }
    }

    /// Compile `source` and keep it, answering the index the `Regexp` object
    /// stores.
    ///
    /// # Errors
    ///
    /// Whatever [`Regex::new`] refuses: a syntax error, or a construct the
    /// engine will not guess at.
    pub fn add(
        &mut self,
        source: &str,
        options: i64,
        encoding: byru_regex::Encoding,
    ) -> Result<usize, byru_regex::Error> {
        let regex = Regex::with_encoding(source, Flags::from_options(options), encoding)?;
        self.compiled.push(Arc::new(regex));
        Ok(self.compiled.len() - 1)
    }

    /// Take a pattern another heap compiled (#117): a `Regexp` copied
    /// between Ractors keeps its program, and indexes this heap's table.
    pub fn adopt(&mut self, regex: Arc<Regex>) -> usize {
        self.compiled.push(regex);
        self.compiled.len() - 1
    }

    #[must_use]
    pub fn get(&self, index: usize) -> Option<&Arc<Regex>> {
        self.compiled.get(index)
    }

    #[must_use]
    pub fn cached(&self, source: &str, options: i64, encoding: u8) -> Option<Value> {
        self.cache
            .get(&(source.to_owned(), options, encoding))
            .copied()
    }

    pub fn cache(&mut self, source: &str, options: i64, encoding: u8, value: Value) {
        self.cache
            .insert((source.to_owned(), options, encoding), value);
    }

    /// `Regexp.timeout=`, which `core/regexp.rb` has already checked.
    ///
    /// ponytail: one per heap, where CRuby's is one per process. A Ractor
    /// that sets it sets its own; share it under the class lock in
    /// `shared/` if a program ever needs one Ractor to time another's.
    pub fn set_timeout(&mut self, timeout: Option<Duration>) {
        self.timeout = timeout;
    }

    /// The `timeout:` the pattern at `index` was made with.
    pub fn set_pattern_timeout(&mut self, index: usize, timeout: Duration) {
        self.timeouts.insert(index, timeout);
    }

    /// When a match of the pattern at `index` that starts now is due to give
    /// up: its own `timeout:`, or else `Regexp.timeout`. A deadline too far
    /// off to name is none.
    #[must_use]
    pub fn deadline(&self, index: usize) -> Option<Instant> {
        let timeout = self.timeouts.get(&index).copied().or(self.timeout)?;
        Instant::now().checked_add(timeout)
    }

    /// The cached literals, which are reachable from nothing else.
    pub fn each_root(&self, mut f: impl FnMut(Value)) {
        for value in self.cache.values() {
            f(*value);
        }
        for (_, value) in self.once.values() {
            f(*value);
        }
        for &(value, rooted) in self.strings.values() {
            if rooted {
                f(value);
            }
        }
    }

    /// The interned frozen String with these bytes, if one has been made.
    #[must_use]
    pub fn fstring(&self, bytes: &[u8], encoding: u8) -> Option<Value> {
        self.strings
            .get(&(bytes.to_vec(), encoding))
            .map(|&(value, _)| value)
    }

    /// The fstring a frozen literal with these bytes answers, if one has been
    /// made. One `String#-@` made becomes a root here: the literal refers to
    /// it from now on, as CRuby's iseq would.
    pub fn literal_fstring(&mut self, bytes: &[u8], encoding: u8) -> Option<Value> {
        let (value, rooted) = self.strings.get_mut(&(bytes.to_vec(), encoding))?;
        *rooted = true;
        Some(*value)
    }

    /// Make `value` the interned frozen String for its bytes and encoding:
    /// `"a"` in UTF-8 and in US-ASCII are two literals, and two objects (#19).
    pub fn intern_fstring(&mut self, bytes: &[u8], encoding: u8, value: Value) {
        self.strings
            .insert((bytes.to_vec(), encoding), (value, true));
    }

    /// The fstring for these bytes and encoding, making `value` it, held
    /// weakly, when there is none: what `String#-@` interns (#384).
    pub fn intern_weak_fstring(&mut self, bytes: &[u8], encoding: u8, value: Value) -> Value {
        self.strings
            .entry((bytes.to_vec(), encoding))
            .or_insert((value, false))
            .0
    }

    /// Let go of every weak fstring `live` says did not survive marking, so
    /// nothing reads a cell `sweep` is about to free.
    pub fn retain_live_fstrings(&mut self, live: impl Fn(Value) -> bool) {
        self.strings
            .retain(|_, &mut (value, rooted)| rooted || live(value));
    }

    /// What this `/o` site answered the first time it ran, if it has.
    #[must_use]
    pub fn once_cached(&self, iseq: &Arc<Iseq>, site: u32) -> Option<Value> {
        self.once
            .get(&(Arc::as_ptr(iseq) as usize, site))
            .map(|&(_, value)| value)
    }

    /// Record what this `/o` site answers from now on.
    pub fn cache_once(&mut self, iseq: &Arc<Iseq>, site: u32, value: Value) {
        self.once.insert(
            (Arc::as_ptr(iseq) as usize, site),
            (Arc::clone(iseq), value),
        );
    }
}

impl std::fmt::Debug for Regexps {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Regexps")
            .field("compiled", &self.compiled.len())
            .field("cached", &self.cache.len())
            .finish()
    }
}

/// The payload and slot count a `Regexp` object is allocated with.
#[must_use]
pub const fn regexp_shape() -> (Payload, u32) {
    (Payload::Slots, REGEXP_SLOTS)
}

/// The payload and slot count a `MatchData` object is allocated with.
#[must_use]
pub const fn match_shape() -> (Payload, u32) {
    (Payload::Slots, MATCH_SLOTS)
}

/// The encoding a regexp source, or one part of an interpolated literal, fixes
/// the pattern to, if it names a character past ASCII, or the message CRuby
/// refuses it with: its `rb_reg_preprocess`, step for step. An interpolated
/// literal's parts are each read alone, before the whole they join to is, and
/// each starts `extended` as the literal's own `x` says, whatever the part
/// before it switched. Measured on ruby 4.0.10.
///
/// A raw character fixes the part's own encoding, and so does an escaped
/// byte past ASCII or a `\p{}`, where neither a `\u` before it nor another
/// encoding was first; a `\u` past ASCII fixes UTF-8. A comment fixes only
/// UTF-8, and what is escaped in one is not read.
///
/// # Errors
///
/// An escape that is cut short, or a byte that is no character.
pub fn part_encoding(
    part: &[u8],
    encoding: u8,
    extended: bool,
) -> Result<Option<u8>, &'static str> {
    if !crate::strings::ascii_compatible(encoding) {
        return Ok(Some(encoding));
    }
    let mut scan = PartScan {
        part,
        encoding,
        at: 0,
        fixed: None,
        property: false,
    };
    scan.run(extended)?;
    Ok(scan.fixed.or(scan.property.then_some(encoding)))
}

struct PartScan<'a> {
    part: &'a [u8],
    encoding: u8,
    at: usize,
    fixed: Option<u8>,
    /// A `\p{}` seen while nothing had fixed the encoding.
    property: bool,
}

impl PartScan<'_> {
    fn peek(&self) -> Option<u8> {
        self.part.get(self.at).copied()
    }

    fn next(&mut self) -> Option<u8> {
        let byte = self.peek()?;
        self.at += 1;
        Some(byte)
    }

    /// The length of the character here, which must be a whole one.
    fn char_len(&self) -> Result<usize, &'static str> {
        if self.part[self.at] < 0x80 {
            return Ok(1);
        }
        let len = crate::strings::char_len(self.encoding, self.part, self.at).unwrap_or(1);
        let char = &self.part[self.at..self.at + len];
        if crate::strings::valid(self.encoding, char) == Some(false) {
            return Err("invalid multibyte character");
        }
        Ok(len)
    }

    fn fix(&mut self, encoding: u8, otherwise: &'static str) -> Result<(), &'static str> {
        if *self.fixed.get_or_insert(encoding) == encoding {
            Ok(())
        } else {
            Err(otherwise)
        }
    }

    fn run(&mut self, mut extended: bool) -> Result<(), &'static str> {
        // For each open `(?x:` or `(?-x:`, whether `x` was on outside and how
        // many plain groups are open within.
        let mut groups: Vec<(bool, usize)> = Vec::new();
        let mut class = 0_usize;
        while self.at < self.part.len() {
            let len = self.char_len()?;
            if len > 1 || self.part[self.at] >= 0x80 {
                self.at += len;
                self.fix(self.encoding, "non ASCII character in UTF-8 regexp")?;
                continue;
            }
            match self.part[self.at] {
                b'\\' => {
                    self.at += 1;
                    self.escape()?;
                    continue;
                }
                b'#' if extended && class == 0 => {
                    while let Some(byte) = self.next().filter(|&byte| byte != b'\n') {
                        self.comment_byte(byte);
                    }
                    continue;
                }
                b'[' => class += 1,
                b']' => class = class.saturating_sub(1),
                b'(' if class == 0 => {
                    if self.part[self.at + 1..].starts_with(b"?#") {
                        self.comment()?;
                        continue;
                    }
                    match self.switches(extended) {
                        // For what is left of the group around it.
                        Some((on, b')')) => {
                            extended = on;
                            if let Some((_, open)) = groups.last_mut() {
                                *open += 1;
                            }
                        }
                        Some((on, _)) => {
                            groups.push((extended, 0));
                            extended = on;
                        }
                        None => {
                            if let Some((_, open)) = groups.last_mut() {
                                *open += 1;
                            }
                        }
                    }
                }
                b')' if class == 0 => match groups.last_mut() {
                    Some((outside, 0)) => {
                        extended = *outside;
                        groups.pop();
                    }
                    Some((_, open)) => *open -= 1,
                    None => {}
                },
                _ => {}
            }
            self.at += 1;
        }
        Ok(())
    }

    /// What the `(?mix-mix` here turns `x` to, and the `:` or `)` that ends
    /// it, when it changes `x` at all.
    fn switches(&self, extended: bool) -> Option<(bool, u8)> {
        let after = self.part[self.at + 1..].strip_prefix(b"?")?;
        let (mut on, mut off) = (extended, false);
        for &byte in after {
            match byte {
                b'x' => on = !off,
                b'-' => off = true,
                b'i' | b'm' | b'a' | b'd' | b'u' => {}
                b':' | b')' if on != extended => return Some((on, byte)),
                _ => return None,
            }
        }
        None
    }

    fn comment_byte(&mut self, byte: u8) {
        if byte >= 0x80 && self.encoding == crate::strings::UTF_8 {
            self.fixed.get_or_insert(crate::strings::UTF_8);
        }
    }

    /// `(?#...)`. One that does not end is left for the compiler to refuse.
    fn comment(&mut self) -> Result<(), &'static str> {
        let open = self.at;
        self.at += 3;
        while let Some(byte) = self.peek() {
            match byte {
                b')' => {
                    self.at += 1;
                    return Ok(());
                }
                b'\\' => {
                    self.at += 1;
                    if self.at < self.part.len() {
                        self.at += self.char_len()?;
                    }
                }
                _ => {
                    self.comment_byte(byte);
                    self.at += if byte >= 0x80 { self.char_len()? } else { 1 };
                }
            }
        }
        self.at = open + 1;
        Ok(())
    }

    /// An escape, past its backslash.
    fn escape(&mut self) -> Result<(), &'static str> {
        const SHORT: &str = "too short escape sequence";
        let start = self.at - 1;
        let Some(byte) = self.peek() else {
            return Err(SHORT);
        };
        let len = self.char_len()?;
        self.at += len;
        if len > 1 || byte >= 0x80 {
            return self.fix(self.encoding, "non ASCII character in UTF-8 regexp");
        }
        match byte {
            // A back-reference, or an octal escape within ASCII.
            b'1'..=b'7' if self.octal(self.at - 1).0 <= 0x7f => Ok(()),
            b'0'..=b'7' | b'x' | b'c' | b'C' | b'M' => {
                self.at = start;
                self.escaped_char()
            }
            b'u' => {
                if self.peek().is_none() {
                    return Err(SHORT);
                }
                self.unicode()
            }
            b'p' | b'P' => {
                self.property |= self.fixed.is_none();
                Ok(())
            }
            _ => Ok(()),
        }
    }

    /// The character an escaped byte starts: past ASCII, the escapes after it
    /// supply the rest of its bytes. A US-ASCII part has no such character and
    /// is fixed to nothing, `\xff` and all.
    fn escaped_char(&mut self) -> Result<(), &'static str> {
        let mut char = vec![self.escaped_byte()?];
        if self.encoding == crate::strings::US_ASCII || char[0] < 0x80 {
            return Ok(());
        }
        let engine = if self.encoding == crate::strings::UTF_8 {
            Some(byru_regex::Encoding::Utf8)
        } else {
            crate::strings::multibyte(self.encoding)
        };
        while engine.is_some_and(|engine| engine.is_cut_short(&char)) {
            char.push(self.escaped_byte()?);
        }
        if crate::strings::valid(self.encoding, &char) == Some(false) {
            return Err("invalid multibyte escape");
        }
        self.fix(self.encoding, "escaped non ASCII character in UTF-8 regexp")
    }

    /// The value of up to three octal digits from `at`, and how many.
    fn octal(&self, at: usize) -> (u32, usize) {
        self.digits(at, 3, 8)
    }

    fn digits(&self, at: usize, most: usize, radix: u32) -> (u32, usize) {
        self.part[at..]
            .iter()
            .take(most)
            .map_while(|&byte| char::from(byte).to_digit(radix))
            .fold((0, 0), |(value, len), digit| {
                (value * radix + digit, len + 1)
            })
    }

    /// One byte spelled as an escape: CRuby's `read_escaped_byte`.
    fn escaped_byte(&mut self) -> Result<u8, &'static str> {
        const CONTROL: &str = "too short control escape";
        const META: &str = "too short meta escape";
        if self.next() != Some(b'\\') {
            return Err("too short escaped multibyte character");
        }
        let (mut meta, mut control) = (false, false);
        let code = loop {
            let Some(byte) = self.next() else {
                return Err("too short escape sequence");
            };
            let short = match byte {
                b'\\' => break u32::from(b'\\'),
                b'n' => break 0x0a,
                b't' => break 0x09,
                b'r' => break 0x0d,
                b'f' => break 0x0c,
                b'v' => break 0x0b,
                b'a' => break 0x07,
                b'e' => break 0x1b,
                b'0'..=b'7' => {
                    let (value, len) = self.octal(self.at - 1);
                    self.at += len - 1;
                    break value;
                }
                b'x' => {
                    let (value, len) = self.digits(self.at, 2, 16);
                    if len == 0 {
                        return Err("invalid hex escape");
                    }
                    self.at += len;
                    break value;
                }
                b'M' if meta => return Err("duplicate meta escape"),
                b'M' => {
                    meta = true;
                    if self.next() != Some(b'-') {
                        return Err(META);
                    }
                    META
                }
                b'C' if self.next() != Some(b'-') => return Err(CONTROL),
                b'C' | b'c' if control => return Err("duplicate ctrl escape"),
                b'C' | b'c' => {
                    control = true;
                    CONTROL
                }
                _ => return Err("unexpected escape sequence"),
            };
            match self.next().filter(u8::is_ascii) {
                Some(b'\\') => {}
                Some(byte) => break u32::from(byte),
                None => return Err(short),
            }
        };
        let mut byte = u8::try_from(code).map_err(|_| "invalid escape code")?;
        if control {
            byte &= 0x1f;
        }
        if meta {
            byte |= 0x80;
        }
        Ok(byte)
    }

    /// `\uHHHH` or `\u{H…}`, past the `u`.
    fn unicode(&mut self) -> Result<(), &'static str> {
        if self.peek() != Some(b'{') {
            let (code, len) = self.digits(self.at, 4, 16);
            if len < 4 {
                return Err("invalid Unicode escape");
            }
            self.at += len;
            return self.codepoint(code);
        }
        self.at += 1;
        let mut any = false;
        loop {
            while self
                .peek()
                .is_some_and(|byte| byte == 0x0b || byte.is_ascii_whitespace())
            {
                self.at += 1;
            }
            let (code, len) = self.digits(self.at, 7, 16);
            if len == 0 {
                break;
            }
            if len > 6 {
                return Err("invalid Unicode range");
            }
            self.at += len;
            self.codepoint(code)?;
            any = true;
        }
        if any && self.next() == Some(b'}') {
            Ok(())
        } else {
            Err("invalid Unicode list")
        }
    }

    fn codepoint(&mut self, code: u32) -> Result<(), &'static str> {
        if char::from_u32(code).is_none() {
            return Err("invalid Unicode range");
        }
        if code < 0x80 {
            return Ok(());
        }
        self.fix(crate::strings::UTF_8, "UTF-8 character in non UTF-8 regexp")
    }
}

#[cfg(test)]
mod tests {
    use super::part_encoding;
    use crate::strings::{BINARY, EUC_JP, US_ASCII, UTF_8};

    /// Every answer measured on ruby 4.0.10, as `/#{part}/`.
    #[test]
    fn a_part_fixes_its_encoding_or_is_refused() {
        for (part, encoding, expected) in [
            (&b"a"[..], UTF_8, Ok(None)),
            (b"a", BINARY, Ok(None)),
            (b"\\xff", BINARY, Ok(Some(BINARY))),
            (b"\xff", BINARY, Ok(Some(BINARY))),
            (b"\\xff", US_ASCII, Ok(None)),
            ("é".as_bytes(), UTF_8, Ok(Some(UTF_8))),
            ("é".as_bytes(), US_ASCII, Err("invalid multibyte character")),
            (b"\\u00e9", BINARY, Ok(Some(UTF_8))),
            (b"\\u{41 42}", BINARY, Ok(None)),
            (b"\\p{Alpha}", EUC_JP, Ok(Some(EUC_JP))),
            (b"\\xa4\\xa2", EUC_JP, Ok(Some(EUC_JP))),
            (b"\\xc3\\251", UTF_8, Ok(Some(UTF_8))),
            (
                b"\\xc3",
                UTF_8,
                Err("too short escaped multibyte character"),
            ),
            (b"\\xff", UTF_8, Err("invalid multibyte escape")),
            (b"\\400", UTF_8, Err("invalid escape code")),
            (b"(a)\\1\\9", UTF_8, Ok(None)),
            (b"\\", UTF_8, Err("too short escape sequence")),
            (b"\\M-a", BINARY, Ok(Some(BINARY))),
            (
                b"\\xff\\u00e9",
                BINARY,
                Err("UTF-8 character in non UTF-8 regexp"),
            ),
            // An escape in a comment is not one, whoever opened the comment.
            (b"(?#\\x)a", UTF_8, Ok(None)),
            (b"(?x-mi:a # \\x\n)", UTF_8, Ok(None)),
            (b"(?x-mi:(a) # \\x\n)#\\x", UTF_8, Err("invalid hex escape")),
            (b"(?x-mi:[#]\\x)", UTF_8, Err("invalid hex escape")),
            ("(?x-mi:a # é\n)".as_bytes(), UTF_8, Ok(Some(UTF_8))),
            ("(?x-mi:a # é\n)".as_bytes(), BINARY, Ok(None)),
        ] {
            let shown = String::from_utf8_lossy(part);
            assert_eq!(
                part_encoding(part, encoding, false),
                expected,
                "{shown} in {encoding}"
            );
        }
    }
}
