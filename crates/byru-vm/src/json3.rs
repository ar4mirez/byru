//! The JSON parser behind `JSON::Ext::ParserConfig#parse` and
//! `JSON::ResumableParser` in an app that locks json 3.
//!
//! Byru carries two majors of the json gem. json 2.18.0's parser is
//! `json.rs`; this is `ext/json/ext/parser/parser.c` at json 3.3.2, which is
//! another machine rather than the same one with other options: the state of
//! a parse is a stack of [`Frame`]s and a stack of finished values, so a
//! parse can stop at the end of its input, or at any value, and go on later
//! from those two stacks alone. `lib/json/byru/parser3.rb` is the Ruby half.
//!
//! It stops for three reasons. A `JSON::ResumableParser` runs out of input
//! ([`Stop::Suspended`]). An `on_load` proc or a `decimal_class` has to see a
//! value, which only Ruby can call ([`Stop::Value`], [`Stop::Decimal`] and
//! [`Stop::Close`]). Or the window ends: a parse that will be resumed is not
//! given its whole input, which would be copied again at each stop, but a
//! window of it that starts at the cursor and doubles, and the end of a
//! window that is not the end of the input suspends the machine in the same
//! way.
//!
//! The input is untrusted, so the machine never panics on it, uses no
//! `unsafe`, and does not recurse. Positions are offsets into the whole
//! input, and [`Machine::window`] holds the bytes from [`Machine::base`] on.

use std::collections::{HashMap, HashSet};
use std::hash::Hash;

use crate::json::{Literal, Sink, decimal, utf8};

/// `JSON_ParserConfig`, less what only the sink or the Ruby half reads.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Config {
    /// The deepest an array or object may nest; 0 checks nothing.
    pub max_nesting: usize,
    pub allow_nan: bool,
    pub allow_trailing_comma: bool,
    pub allow_comments: bool,
    pub allow_control_characters: bool,
    pub allow_invalid_escape: bool,
    pub allow_duplicate_key: bool,
    /// Stop at every value and at every close, for an `on_load` proc.
    pub stop_at_values: bool,
    /// Stop at a number with a fraction or an exponent, for a
    /// `decimal_class`.
    pub stop_at_floats: bool,
    /// The end of the input is only the end of what has arrived so far.
    pub resumable: bool,
}

impl Default for Config {
    fn default() -> Config {
        Config {
            max_nesting: 100,
            allow_nan: false,
            allow_trailing_comma: false,
            allow_comments: false,
            allow_control_characters: false,
            allow_invalid_escape: false,
            allow_duplicate_key: false,
            stop_at_values: false,
            stop_at_floats: false,
            resumable: false,
        }
    }
}

/// `json_frame_type`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Root = 0,
    Array = 1,
    Object = 2,
}

/// `json_frame_phase`: what a frame expects next. The first three are what a
/// frame of the [`Kind`] of the same number moves to once a value of its own
/// is complete.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Phase {
    Done = 0,
    ArrayComma = 1,
    ObjectComma = 2,
    Value = 3,
    ObjectKey = 4,
    ObjectColon = 5,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Frame {
    pub kind: Kind,
    pub phase: Phase,
    /// How many values were on the stack when this container opened.
    pub head: usize,
    /// Where the `{` is, for an object.
    pub offset: usize,
}

impl Frame {
    pub const ROOT: Frame = Frame {
        kind: Kind::Root,
        phase: Phase::Value,
        head: 0,
        offset: 0,
    };

    /// The four numbers the Ruby half keeps a frame as.
    pub fn pack(self) -> [i64; 4] {
        [
            self.kind as i64,
            self.phase as i64,
            self.head as i64,
            self.offset as i64,
        ]
    }

    /// `pack`, undone; `None` for numbers `pack` never makes.
    pub fn unpack(numbers: [i64; 4]) -> Option<Frame> {
        Some(Frame {
            kind: match numbers[0] {
                0 => Kind::Root,
                1 => Kind::Array,
                2 => Kind::Object,
                _ => return None,
            },
            phase: match numbers[1] {
                0 => Phase::Done,
                1 => Phase::ArrayComma,
                2 => Phase::ObjectComma,
                3 => Phase::Value,
                4 => Phase::ObjectKey,
                5 => Phase::ObjectColon,
                _ => return None,
            },
            head: usize::try_from(numbers[2]).ok()?,
            offset: usize::try_from(numbers[3]).ok()?,
        })
    }

    /// `json_value_completed`.
    fn completed(&mut self) {
        self.phase = match self.kind {
            Kind::Root => Phase::Done,
            Kind::Array => Phase::ArrayComma,
            Kind::Object => Phase::ObjectComma,
        };
    }
}

/// Where the machine's values go, and where the frames and values of an
/// earlier run of the same parse are. Equal keys of one parse must be equal
/// values, which is how a repeated one is found.
pub trait Store: Sink<Value: Eq + Hash> {
    /// Whether the last key could not be made (a Symbol of invalid bytes).
    fn refused(&self) -> bool;
    /// The frame at `index` of the earlier run's stack.
    fn earlier_frame(&mut self, index: usize) -> Option<Frame>;
    /// The values from `from` up to `to` of the earlier run's stack.
    fn earlier_values(&mut self, from: usize, to: usize) -> Vec<Self::Value>;
}

/// Why the machine stopped. Its cursor, frames and values are then what the
/// C parser's are at the same point.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Stop<V> {
    /// The document is complete, its value alone on the stack.
    Done,
    /// The end of the window, or of what has arrived, came first.
    Suspended,
    /// A value or a key `on_load` is to see before it goes on the stack.
    Value(V),
    /// The text of a number a `decimal_class` is to make.
    Decimal { start: usize, end: usize },
    /// The container on top of the frames has closed, for Ruby to build.
    Close,
    /// A `JSON::ParserError`: its message, with `%s` for the fragment at
    /// `at`, where the cursor now is too.
    Syntax { format: &'static str, at: usize },
    /// A `JSON::NestingError`.
    Nesting { depth: usize },
    /// `key` repeats in the object whose `{` is at `offset`.
    Duplicate { key: V, offset: usize },
    /// The sink refused a key; it knows why.
    Refused,
}

type Step<T, V> = Result<T, Stop<V>>;

pub struct Machine<V> {
    pub config: Config,
    pub cursor: usize,
    /// The input from `base` on, up to its end when `whole`.
    pub window: Vec<u8>,
    pub base: usize,
    pub whole: bool,
    /// The frames this run has pushed or changed, over the first `below` of
    /// the earlier run's.
    pub frames: Vec<Frame>,
    pub below: usize,
    /// The values this run has made or taken back, over the first `held` of
    /// the earlier run's.
    pub values: Vec<V>,
    pub held: usize,
    /// `resume_token` and `resume_scan`: a token that ran into the end of
    /// the input starts at the first and has been read up to the second.
    pub resume: Option<(usize, usize)>,
}

impl<V: Copy + Eq + Hash> Machine<V> {
    /// A machine at the start of a document that is all there.
    pub fn new(input: Vec<u8>, config: Config) -> Machine<V> {
        Machine {
            config,
            cursor: 0,
            window: input,
            base: 0,
            whole: true,
            frames: vec![Frame::ROOT],
            below: 0,
            values: Vec::new(),
            held: 0,
            resume: None,
        }
    }

    fn end(&self) -> usize {
        self.base + self.window.len()
    }

    /// The window from `at` on.
    fn from(&self, at: usize) -> &[u8] {
        at.checked_sub(self.base)
            .and_then(|at| self.window.get(at..))
            .unwrap_or(&[])
    }

    fn at(&self, offset: usize) -> u8 {
        self.from(offset).first().copied().unwrap_or(0)
    }

    fn peek(&self) -> u8 {
        self.at(self.cursor)
    }

    fn eos(&self) -> bool {
        self.cursor >= self.end()
    }

    /// Whether more input may follow the window: what `resumable` is to the
    /// C parser.
    fn open(&self) -> bool {
        self.config.resumable || !self.whole
    }

    /// `raise_syntax_error_at`.
    fn syntax<T>(&mut self, format: &'static str, at: usize) -> Step<T, V> {
        self.cursor = at;
        Err(Stop::Syntax { format, at })
    }

    /// `raise_eos_error_at`: an error only where nothing more can follow.
    fn unfinished<T>(&mut self, format: &'static str, at: usize, rewind: usize) -> Step<T, V> {
        if self.open() {
            self.cursor = rewind;
            return Err(Stop::Suspended);
        }
        self.syntax(format, at)
    }

    /// `json_resume_scan`: how far the token at `token` was read before.
    fn resumed(&mut self, token: usize) -> Option<usize> {
        let (_, scan) = self.resume.filter(|&(at, _)| at == token)?;
        self.resume = None;
        Some(scan)
    }

    fn top(&mut self) -> &mut Frame {
        if self.frames.is_empty() {
            self.frames.push(Frame::ROOT);
        }
        let last = self.frames.len() - 1;
        &mut self.frames[last]
    }

    /// The containers open now: every frame but the root's.
    fn nesting(&self) -> usize {
        (self.below + self.frames.len()).saturating_sub(1)
    }

    /// `json_frame_entry_count`.
    fn entries(&self, frame: Frame) -> usize {
        (self.held + self.values.len()).saturating_sub(frame.head)
    }

    /// `json_parse_any`, and `json_ensure_eof` after it for a document that
    /// is all there.
    pub fn run<S: Store<Value = V>>(&mut self, store: &mut S) -> Stop<V> {
        self.reach(store);
        loop {
            let step = match self.top().phase {
                Phase::Done => self.finish(),
                Phase::Value => self.value(store),
                Phase::ObjectKey => self.key(store),
                Phase::ObjectColon => self.colon(),
                Phase::ArrayComma => self.array_comma(store),
                Phase::ObjectComma => self.object_comma(store),
            };
            if let Err(stop) = step {
                return stop;
            }
        }
    }

    /// Take the earlier run's top frame when this run has none left.
    fn reach<S: Store<Value = V>>(&mut self, store: &mut S) {
        if self.frames.is_empty() && self.below > 0 {
            self.below -= 1;
            let frame = store.earlier_frame(self.below).unwrap_or(Frame::ROOT);
            self.frames.push(frame);
        }
    }

    fn finish(&mut self) -> Step<(), V> {
        if !self.config.resumable {
            self.whitespace(None)?;
            if !self.eos() {
                return self.syntax("unexpected token at end of stream %s", self.cursor);
            }
            if !self.whole {
                return Err(Stop::Suspended);
            }
        }
        Err(Stop::Done)
    }

    /// `json_push_value` and `json_value_completed`.
    fn complete(&mut self, value: V) -> Step<(), V> {
        if self.config.stop_at_values {
            return Err(Stop::Value(value));
        }
        self.values.push(value);
        self.top().completed();
        Ok(())
    }

    fn value<S: Store<Value = V>>(&mut self, store: &mut S) -> Step<(), V> {
        self.whitespace(None)?;
        let start = self.cursor;
        let value = match self.peek() {
            b'"' => self.string(store, false)?,
            b'0'..=b'9' => self.number(store, false)?,
            b'-' => self.number(store, true)?,
            b'[' | b'{' => return self.open_container(store),
            // A trailing comma.
            b']' if self.config.allow_trailing_comma && self.top().kind == Kind::Array => {
                return self.array_comma(store);
            }
            b'n' => self.keyword(store, b"null", Literal::Null)?,
            b't' => self.keyword(store, b"true", Literal::True)?,
            b'f' => self.keyword(store, b"false", Literal::False)?,
            b'N' if self.config.allow_nan => self.keyword(store, b"NaN", Literal::NaN)?,
            b'I' if self.config.allow_nan => self.keyword(store, b"Infinity", Literal::Infinity)?,
            b'N' | b'I' => return self.syntax("unexpected token %s", start),
            0 if self.eos() => return self.unfinished("unexpected end of input", start, start),
            0 => return self.syntax("unexpected NULL byte: %s", start),
            _ => return self.syntax("unexpected character: %s", start),
        };
        self.complete(value)
    }

    /// `json_match_keyword`.
    fn keyword<S: Store<Value = V>>(
        &mut self,
        store: &mut S,
        word: &[u8],
        which: Literal,
    ) -> Step<V, V> {
        let rest = self.from(self.cursor);
        if rest.starts_with(word) {
            self.cursor += word.len();
            return Ok(store.literal(which));
        }
        let at = self.cursor;
        if word.starts_with(rest) {
            return self.unfinished("unexpected token %s", at, at);
        }
        self.syntax("unexpected token %s", at)
    }

    /// A `[` or a `{`: an empty container is complete at once, unchecked for
    /// nesting as in the C parser, and any other gets a frame.
    fn open_container<S: Store<Value = V>>(&mut self, store: &mut S) -> Step<(), V> {
        let start = self.cursor;
        let array = self.peek() == b'[';
        self.cursor += 1;
        // `json_resume_whitespace`: on past what was already skipped, or to
        // the comment that was not finished.
        if let Some(scan) = self.resumed(start) {
            self.cursor = scan;
        } else if let Some((token, _)) = self.resume.filter(|&(token, _)| token > start) {
            self.cursor = token;
        }
        self.whitespace(Some(start))?;
        let next = self.peek();
        if next == if array { b']' } else { b'}' } {
            self.cursor += 1;
            let value = if array {
                store.array(&[])
            } else {
                store.object(&[], start)
            };
            return self.complete(value);
        }
        if self.open() && self.eos() {
            self.resume = Some((start, self.cursor));
            self.cursor = start;
            return Err(Stop::Suspended);
        }
        let nesting = self.nesting();
        if self.config.max_nesting != 0 && self.config.max_nesting <= nesting {
            return Err(Stop::Nesting { depth: nesting + 1 });
        }
        self.frames.push(Frame {
            kind: if array { Kind::Array } else { Kind::Object },
            phase: if array {
                Phase::Value
            } else {
                Phase::ObjectKey
            },
            head: self.held + self.values.len(),
            offset: start,
        });
        Ok(())
    }

    fn key<S: Store<Value = V>>(&mut self, store: &mut S) -> Step<(), V> {
        self.whitespace(None)?;
        match self.peek() {
            b'"' => {
                let key = self.string(store, true)?;
                if store.refused() {
                    // The C parser makes the key before it passes the quote.
                    self.cursor -= 1;
                    return Err(Stop::Refused);
                }
                if self.config.stop_at_values {
                    return Err(Stop::Value(key));
                }
                self.values.push(key);
                self.top().phase = Phase::ObjectColon;
                Ok(())
            }
            // A trailing comma. The frame still expects a key, which is what
            // it goes back to when the object cannot be made.
            b'}' if self.config.allow_trailing_comma => self.object_comma(store),
            _ if self.open() && self.eos() => Err(Stop::Suspended),
            _ => {
                let frame = *self.top();
                let format = if self.entries(frame) == 0 {
                    "expected object key, got %s"
                } else {
                    "expected object key, got: %s"
                };
                self.syntax(format, self.cursor)
            }
        }
    }

    fn colon(&mut self) -> Step<(), V> {
        self.whitespace(None)?;
        if self.peek() == b':' {
            self.cursor += 1;
            self.top().phase = Phase::Value;
            return Ok(());
        }
        if self.open() && self.eos() {
            return Err(Stop::Suspended);
        }
        let frame = *self.top();
        let format = if self.entries(frame) == 1 {
            "expected ':' after object key"
        } else {
            "expected ':' after object key, got: %s"
        };
        self.syntax(format, self.cursor)
    }

    fn array_comma<S: Store<Value = V>>(&mut self, store: &mut S) -> Step<(), V> {
        self.whitespace(None)?;
        match self.peek() {
            b',' => {
                self.cursor += 1;
                self.top().phase = Phase::Value;
                Ok(())
            }
            b']' => {
                self.cursor += 1;
                if self.config.stop_at_values {
                    return Err(Stop::Close);
                }
                let first = self.first_entry(store);
                let array = store.array(&self.values[first..]);
                self.close(store, first, array)
            }
            _ if self.open() && self.eos() => Err(Stop::Suspended),
            _ => self.syntax("expected ',' or ']' after array value", self.cursor),
        }
    }

    fn object_comma<S: Store<Value = V>>(&mut self, store: &mut S) -> Step<(), V> {
        self.whitespace(None)?;
        match self.peek() {
            b',' => {
                self.cursor += 1;
                self.top().phase = Phase::ObjectKey;
                Ok(())
            }
            b'}' => {
                self.cursor += 1;
                if self.config.stop_at_values {
                    return Err(Stop::Close);
                }
                let first = self.first_entry(store);
                let offset = self.top().offset;
                let object = match self.repeats(first) {
                    None => store.object(&self.values[first..], offset),
                    Some((key, _)) if !self.config.allow_duplicate_key => {
                        return Err(Stop::Duplicate { key, offset });
                    }
                    Some((_, pairs)) => store.object(&pairs, offset),
                };
                self.close(store, first, object)
            }
            _ if self.open() && self.eos() => Err(Stop::Suspended),
            _ => self.syntax(
                "expected ',' or '}' after object value, got: %s",
                self.cursor,
            ),
        }
    }

    /// Where the entries of the container on top start in `values`, once the
    /// ones an earlier run made are back in it.
    fn first_entry<S: Store<Value = V>>(&mut self, store: &mut S) -> usize {
        let head = self.top().head;
        if head < self.held {
            let earlier = store.earlier_values(head, self.held);
            self.values.splice(0..0, earlier);
            self.held = head;
        }
        (head - self.held).min(self.values.len())
    }

    /// The container on top is `value`, made of `values[first..]`.
    fn close<S: Store<Value = V>>(&mut self, store: &mut S, first: usize, value: V) -> Step<(), V> {
        self.values.truncate(first);
        self.frames.pop();
        self.reach(store);
        self.complete(value)
    }

    /// The first key of `values[first..]` that repeats, and the pairs with
    /// each repeat folded into its key's first place, as `Hash#[]=` would
    /// leave them; `None` when none does.
    fn repeats(&self, first: usize) -> Option<(V, Vec<V>)> {
        let flat = &self.values[first..];
        let count = flat.len() / 2;
        let repeats = if count <= 8 {
            (1..count).any(|i| (0..i).any(|j| flat[2 * j] == flat[2 * i]))
        } else {
            let mut seen = HashSet::with_capacity(count);
            !flat.iter().step_by(2).all(|key| seen.insert(key))
        };
        if !repeats {
            return None;
        }
        let mut places: HashMap<V, usize> = HashMap::with_capacity(count);
        let mut pairs: Vec<V> = Vec::with_capacity(flat.len());
        let mut repeated = None;
        for pair in flat.chunks_exact(2) {
            match places.get(&pair[0]) {
                Some(&place) => {
                    repeated.get_or_insert(pair[0]);
                    pairs[place] = pair[1];
                }
                None => {
                    places.insert(pair[0], pairs.len() + 1);
                    pairs.extend_from_slice(pair);
                }
            }
        }
        repeated.map(|key| (key, pairs))
    }

    /// Advance over digits, answering how many there were and their value,
    /// which wraps.
    fn digits(&mut self) -> (usize, u64) {
        let mut value = 0u64;
        let mut count = 0;
        for &b in self.from(self.cursor) {
            if !b.is_ascii_digit() {
                break;
            }
            value = value.wrapping_mul(10).wrapping_add(u64::from(b - b'0'));
            count += 1;
        }
        self.cursor += count;
        (count, value)
    }

    fn number<S: Store<Value = V>>(&mut self, store: &mut S, negative: bool) -> Step<V, V> {
        let start = self.cursor;
        // Only what a longer number would be rescanned for.
        let _ = self.resumed(start);
        self.cursor += usize::from(negative);
        let read = self.number_text();
        if read.is_none() && negative && self.config.allow_nan && self.peek() == b'I' {
            self.cursor = start;
            return self.keyword(store, b"-Infinity", Literal::MinusInfinity);
        }
        // A number at the end of what has arrived may have more digits yet.
        if self.open() && self.eos() {
            self.resume = Some((start, self.cursor));
            self.cursor = start;
            return Err(Stop::Suspended);
        }
        let Some((integer, digits, magnitude)) = read else {
            return self.syntax("invalid number: %s", start);
        };
        let end = self.cursor;
        if !integer && self.config.stop_at_floats {
            return Err(Stop::Decimal { start, end });
        }
        let text = &self.from(start)[..end - start];
        if integer {
            let small = (digits < 18).then_some(magnitude as i64);
            let small = small.map(|n| if negative { -n } else { n });
            return Ok(store.integer(small, text));
        }
        // The C parser's shortcuts (an exponent that saturates, a value too
        // small for a double, a mantissa of 18 digits or fewer) all answer
        // the correctly rounded double, which is what this answers.
        let value = decimal(text);
        Ok(store.float(value, text))
    }

    /// The grammar of a number after its sign: whether it is an integer,
    /// how many digits that has and their value; `None` when it is no
    /// number, with the cursor where that showed.
    fn number_text(&mut self) -> Option<(bool, usize, u64)> {
        let first = self.peek();
        let (digits, magnitude) = self.digits();
        if digits == 0 || (first == b'0' && digits > 1) {
            return None;
        }
        let mut integer = true;
        if self.peek() == b'.' {
            integer = false;
            self.cursor += 1;
            if self.digits().0 == 0 {
                return None;
            }
        }
        if self.peek().eq_ignore_ascii_case(&b'e') {
            integer = false;
            self.cursor += 1;
            if matches!(self.peek(), b'-' | b'+') {
                self.cursor += 1;
            }
            if self.digits().0 == 0 {
                return None;
            }
        }
        Some((integer, digits, magnitude))
    }

    /// The offset of the first quote, backslash or control character from
    /// `at` on.
    fn special(&self, at: usize) -> Option<usize> {
        let found = self
            .from(at)
            .iter()
            .position(|&b| b == b'"' || b == b'\\' || b < 0x20)?;
        Some(at + found)
    }

    fn string<S: Store<Value = V>>(&mut self, store: &mut S, key: bool) -> Step<V, V> {
        let quote = self.cursor;
        let start = quote + 1;
        let resumed = self.resumed(quote);
        let mut escaped = resumed.is_some();
        let mut at = resumed.unwrap_or(start);
        let end = loop {
            let Some(found) = self.special(at) else {
                let end = self.end();
                if self.open() {
                    // A backslash at the very end is read again with what it
                    // escapes.
                    let scan = if at > end { end - 1 } else { end };
                    self.resume = Some((quote, scan));
                    self.cursor = quote;
                    return Err(Stop::Suspended);
                }
                return self.syntax("unexpected end of input, expected closing \"", end);
            };
            match self.at(found) {
                b'"' => break found,
                b'\\' => {
                    escaped = true;
                    at = found + 2;
                }
                _ if self.config.allow_control_characters => at = found + 1,
                _ => {
                    return self.syntax("invalid ASCII control character in string: %s", found);
                }
            }
        };
        let raw = &self.from(start)[..end - start];
        let value = if escaped {
            match unescape(raw, &self.config) {
                Ok(bytes) => store.string(&bytes, key),
                Err((format, at)) => return self.syntax(format, start + at),
            }
        } else {
            store.string(raw, key)
        };
        self.cursor = end + 1;
        Ok(value)
    }

    /// `json_eat_whitespace_resume_at`: `bracket` is a bracket already read
    /// that has no frame yet, which an unfinished comment goes back to.
    fn whitespace(&mut self, bracket: Option<usize>) -> Step<(), V> {
        loop {
            let rest = self.from(self.cursor);
            let blank = rest
                .iter()
                .position(|b| !matches!(b, b' ' | b'\n' | b'\t' | b'\r'))
                .unwrap_or(rest.len());
            let next = rest.get(blank).copied();
            self.cursor += blank;
            if next != Some(b'/') {
                return Ok(());
            }
            self.comment(bracket)?;
        }
    }

    /// `json_eat_comments`.
    fn comment(&mut self, bracket: Option<usize>) -> Step<(), V> {
        let start = self.cursor;
        if !self.config.allow_comments {
            return self.syntax("unexpected token %s", start);
        }
        let rewind = bracket.unwrap_or(start);
        self.cursor += 1;
        match self.peek() {
            b'/' => {
                let from = self.resumed(start).unwrap_or(self.cursor);
                match self.from(from).iter().position(|&b| b == b'\n') {
                    Some(newline) => self.cursor = from + newline + 1,
                    None => {
                        let end = self.end();
                        if self.open() {
                            self.resume = Some((start, end));
                            self.cursor = rewind;
                            return Err(Stop::Suspended);
                        }
                        self.cursor = end;
                    }
                }
                Ok(())
            }
            b'*' => {
                let from = self.resumed(start).unwrap_or(self.cursor + 1);
                if let Some(close) = self.from(from).windows(2).position(|two| two == b"*/") {
                    self.cursor = from + close + 2;
                    return Ok(());
                }
                let end = self.end();
                let star = end - start > 2 && self.at(end - 1) == b'*';
                if self.open() {
                    self.resume = Some((start, end - usize::from(star)));
                }
                self.unfinished("unterminated comment, expected closing '*/'", start, rewind)
            }
            _ if self.eos() => self.unfinished("unexpected token %s", start, rewind),
            _ => self.syntax("unexpected token %s", start),
        }
    }
}

/// `convert_UTF8_to_script_safe_JSON`: `bytes` as `json::escape` writes them,
/// with the `<` of a script tag or an HTML comment as `\\u003c`, which is all
/// that json 3's `script_safe` is.
pub fn escape(bytes: &[u8], ascii_only: bool, out: &mut Vec<u8>) {
    let mut done = 0;
    let mut from = 0;
    while let Some(found) = bytes[from..].iter().position(|&b| b == b'<') {
        let at = from + found;
        from = at + 1;
        if unsafe_tag(&bytes[at..]) {
            crate::json::escape(&bytes[done..at], false, ascii_only, out);
            out.extend_from_slice(b"\\u003c");
            done = from;
        }
    }
    crate::json::escape(&bytes[done..], false, ascii_only, out);
}

/// `unsafe_html_tag_p`, which folds case by setting a bit in every byte.
fn unsafe_tag(rest: &[u8]) -> bool {
    let folded = |tag: &[u8]| {
        rest.get(..tag.len())
            .is_some_and(|start| start.iter().zip(tag).all(|(b, t)| b | 0x20 == *t))
    };
    rest.starts_with(b"<!--") || folded(b"</script") || folded(b"<script")
}

/// Whether the token a parse was suspended in is still unfinished, with how
/// far it is now read, asked of the bytes where they lie: `input` is what
/// starts at the cursor, `token` and `scan` are the offsets in it that
/// [`Machine::resume`] left. A string that arrives a little at a time is so
/// read once, and copied only when it is all there.
pub fn still_unfinished(
    input: &[u8],
    token: usize,
    scan: usize,
    allow_control_characters: bool,
) -> Option<usize> {
    let len = input.len();
    let rest = input.get(scan..)?;
    match *input.get(token)? {
        b'"' => {
            let mut at = scan;
            while let Some(found) = input
                .get(at..)
                .and_then(|rest| {
                    rest.iter()
                        .position(|&b| b == b'"' || b == b'\\' || b < 0x20)
                })
                .map(|found| at + found)
            {
                match input[found] {
                    b'\\' => at = found + 2,
                    b'"' => return None,
                    _ if allow_control_characters => at = found + 1,
                    _ => return None,
                }
            }
            Some(if at > len { len - 1 } else { len })
        }
        b'/' if input.get(token + 1) == Some(&b'/') => (!rest.contains(&b'\n')).then_some(len),
        b'/' if input.get(token + 1) == Some(&b'*') => {
            if rest.windows(2).any(|two| two == b"*/") {
                return None;
            }
            let star = len - token > 2 && input[len - 1] == b'*';
            Some(len - usize::from(star))
        }
        b'-' | b'0'..=b'9' => rest.iter().all(u8::is_ascii_digit).then_some(len),
        b'[' | b'{' => rest
            .iter()
            .all(|b| matches!(b, b' ' | b'\n' | b'\t' | b'\r'))
            .then_some(len),
        _ => None,
    }
}

/// `json_string_unescape` over a string's bytes, between its quotes; an
/// error is its message and the offset it is at.
fn unescape(raw: &[u8], config: &Config) -> Result<Vec<u8>, (&'static str, usize)> {
    const INCOMPLETE: &str = "incomplete unicode character escape sequence at %s";
    let byte = |at: usize| raw.get(at).copied().unwrap_or(0);
    // Four hex digits at `at`, for the escape whose backslash is two before.
    let unicode = |at: usize| {
        raw.get(at..at + 4)
            .and_then(|digits| {
                digits.iter().try_fold(0u32, |code, &digit| {
                    Some((code << 4) | char::from(digit).to_digit(16)?)
                })
            })
            .ok_or((INCOMPLETE, at - 2))
    };
    let mut out = Vec::with_capacity(raw.len());
    // `p` is the start of the bytes not yet copied, where the C parser puts
    // the errors about surrogates.
    let mut p = 0;
    let mut from = 0;
    while let Some(found) = raw
        .get(from..)
        .and_then(|rest| rest.iter().position(|&b| b == b'\\'))
    {
        let backslash = from + found;
        out.extend_from_slice(&raw[p..backslash]);
        let copied = p;
        let escape = byte(backslash + 1);
        from = backslash + 2;
        p = from;
        match escape {
            // Copied with what follows it, as the C parser does.
            b'"' | b'/' => p = backslash + 1,
            b'\\' => out.push(b'\\'),
            b'n' => out.push(b'\n'),
            b'r' => out.push(b'\r'),
            b't' => out.push(b'\t'),
            b'b' => out.push(0x08),
            b'f' => out.push(0x0c),
            b'u' => {
                let mut code = unicode(backslash + 2)?;
                p = backslash + 6;
                from = p;
                if code & 0xFC00 == 0xD800 {
                    if raw.get(p..p + 6).is_none_or(|low| !low.starts_with(b"\\u")) {
                        return Err(("incomplete surrogate pair at %s", copied));
                    }
                    let low = unicode(p + 2)?;
                    if low & 0xFC00 != 0xDC00 {
                        return Err(("invalid surrogate pair at %s", copied));
                    }
                    code = 0x10000 + ((code & 0x3FF) << 10) + (low & 0x3FF);
                    p += 6;
                    from = p;
                } else if code & 0xFC00 == 0xDC00 {
                    return Err(("unpaired trailing surrogate at %s", copied));
                }
                utf8(code, &mut out);
            }
            control if control < 0x20 && !config.allow_control_characters => {
                let format = match control {
                    b'\n' => "Invalid unescaped newline character (\\n) in string: %s",
                    0 => "Invalid unescaped NULL character (\\0) in string: %s",
                    _ => "invalid ASCII control character in string: %s",
                };
                return Err((format, backslash));
            }
            other if config.allow_invalid_escape => out.push(other),
            _ => return Err(("invalid escape character in string: %s", backslash)),
        }
    }
    out.extend_from_slice(raw.get(p..).unwrap_or(&[]));
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// How big the big inputs are, as in `json.rs`.
    const SCALE: usize = if cfg!(miri) { 1_000 } else { 1_000_000 };

    /// Every how many positions a test that goes over all of them looks. Miri
    /// takes minutes over them all, and a parser with no `unsafe` gives it
    /// little to find.
    const STEP: usize = if cfg!(miri) { 23 } else { 1 };

    /// Writes each value as text; a value is an index into `shown`, and equal
    /// strings are one value.
    #[derive(Default)]
    struct Text {
        shown: Vec<String>,
        strings: HashMap<Vec<u8>, usize>,
    }

    impl Text {
        fn push(&mut self, text: String) -> usize {
            self.shown.push(text);
            self.shown.len() - 1
        }

        fn list(&self, items: &[usize]) -> String {
            let items: Vec<_> = items.iter().map(|&i| self.shown[i].as_str()).collect();
            items.join(" ")
        }
    }

    impl Sink for Text {
        type Value = usize;
        fn literal(&mut self, which: Literal) -> usize {
            self.push(format!("{which:?}"))
        }
        fn integer(&mut self, small: Option<i64>, text: &[u8]) -> usize {
            self.push(small.map_or_else(
                || String::from_utf8_lossy(text).into_owned(),
                |n| n.to_string(),
            ))
        }
        fn float(&mut self, value: f64, _text: &[u8]) -> usize {
            self.push(format!("{value:?}"))
        }
        fn string(&mut self, bytes: &[u8], _key: bool) -> usize {
            if let Some(&known) = self.strings.get(bytes) {
                return known;
            }
            let made = self.push(format!("{:?}", String::from_utf8_lossy(bytes)));
            self.strings.insert(bytes.to_vec(), made);
            made
        }
        fn array(&mut self, items: &[usize]) -> usize {
            let text = format!("[{}]", self.list(items));
            self.push(text)
        }
        fn object(&mut self, pairs: &[usize], _offset: usize) -> usize {
            let text = format!("{{{}}}", self.list(pairs));
            self.push(text)
        }
    }

    impl Store for Text {
        fn refused(&self) -> bool {
            false
        }
        fn earlier_frame(&mut self, _index: usize) -> Option<Frame> {
            None
        }
        fn earlier_values(&mut self, _from: usize, _to: usize) -> Vec<usize> {
            Vec::new()
        }
    }

    fn end(stop: Stop<usize>, machine: &Machine<usize>, text: &Text) -> String {
        match stop {
            Stop::Done => text.shown[machine.values[0]].clone(),
            Stop::Syntax { format, at } => format!("{format} @{}", at + 1),
            Stop::Nesting { depth } => format!("nesting of {depth}"),
            Stop::Duplicate { key, offset } => {
                format!("duplicate {} @{}", text.shown[key], offset + 1)
            }
            other => format!("{other:?}"),
        }
    }

    fn parse(input: &[u8], config: Config) -> String {
        let mut text = Text::default();
        let mut machine = Machine::new(input.to_vec(), config);
        let stop = machine.run(&mut text);
        end(stop, &machine, &text)
    }

    /// Everything that may be allowed.
    fn lenient() -> Config {
        Config {
            allow_nan: true,
            allow_trailing_comma: true,
            allow_comments: true,
            allow_control_characters: true,
            allow_invalid_escape: true,
            allow_duplicate_key: true,
            ..Config::default()
        }
    }

    const DOCUMENTS: &[(&str, &str)] = &[
        (" null ", "Null"),
        ("[true, false]", "[True False]"),
        ("[0, -12, 1.5, -0.0, 1e3]", "[0 -12 1.5 -0.0 1000.0]"),
        ("12345678901234567890", "12345678901234567890"),
        (r#"{"a": {"b": []}, "c": {}}"#, r#"{"a" {"b" []} "c" {}}"#),
        (r#""\u00e9\ud83d\ude00\/\n\"""#, r#""é😀/\n\"""#),
        (r#"["", "é", "a\\"]"#, r#"["" "é" "a\\"]"#),
    ];

    const LENIENT: &[(&str, &str)] = &[
        ("/* a */ [1, // b\n 2, /**/ ] // c", "[1 2]"),
        ("{\"a\": 1, }", "{\"a\" 1}"),
        ("{\"a\": 1, \"b\": 2, \"a\": 3}", "{\"a\" 3 \"b\" 2}"),
        ("[NaN, Infinity, -Infinity]", "[NaN Infinity MinusInfinity]"),
        ("\"a\tb\\x\"", "\"a\\tbx\""),
        ("[ /* a * / b */ ]", "[]"),
    ];

    #[test]
    fn documents_parse() {
        for &(input, expected) in DOCUMENTS {
            assert_eq!(parse(input.as_bytes(), Config::default()), expected);
            assert_eq!(parse(input.as_bytes(), lenient()), expected);
        }
        for &(input, expected) in LENIENT {
            assert_eq!(parse(input.as_bytes(), lenient()), expected, "{input}");
        }
    }

    #[test]
    fn errors_are_the_c_parser_s() {
        // Each from ruby 4.0.10's json 3.3.2: the message, less its fragment,
        // and the column.
        let cases: &[(&str, &str)] = &[
            ("", "unexpected end of input @1"),
            ("[1,]", "unexpected character: %s @4"),
            ("[1 2]", "expected ',' or ']' after array value @4"),
            ("{\"a\" 1}", "expected ':' after object key @6"),
            ("{\"a\":1,}", "expected object key, got: %s @8"),
            ("{1:2}", "expected object key, got %s @2"),
            (
                "[\"a\tb\"]",
                "invalid ASCII control character in string: %s @4",
            ),
            (
                r#"["ab\u12"]"#,
                "incomplete unicode character escape sequence at %s @5",
            ),
            (r#"["\ud800"]"#, "incomplete surrogate pair at %s @3"),
            (r#"["\ud800\u0041"]"#, "invalid surrogate pair at %s @3"),
            (r#"["\udc00"]"#, "unpaired trailing surrogate at %s @3"),
            (r#"["\x"]"#, "invalid escape character in string: %s @3"),
            (
                "[\"\\\n\"]",
                "Invalid unescaped newline character (\\n) in string: %s @3",
            ),
            (r#"["\"#, "unexpected end of input, expected closing \" @4"),
            (r#"["ab"#, "unexpected end of input, expected closing \" @5"),
            ("[01]", "invalid number: %s @2"),
            ("[-Infinity]", "invalid number: %s @2"),
            ("[NaN]", "unexpected token %s @2"),
            ("[\0]", "unexpected NULL byte: %s @2"),
            ("[1] x", "unexpected token at end of stream %s @5"),
            ("/* c */ [1]", "unexpected token %s @1"),
            ("[tru]", "unexpected token %s @2"),
            ("[1.]", "invalid number: %s @2"),
            ("[1e]", "invalid number: %s @2"),
            ("[", "unexpected end of input @2"),
            ("{", "expected object key, got %s @2"),
            ("{\"a\"", "expected ':' after object key @5"),
            ("{\"a\":", "unexpected end of input @6"),
            (
                "{\"a\":1 \"b\"}",
                "expected ',' or '}' after object value, got: %s @8",
            ),
            ("[1.5.5]", "expected ',' or ']' after array value @5"),
            ("[{\"a\":1,\"a\":2}]", "duplicate \"a\" @2"),
        ];
        for &(input, expected) in cases {
            assert_eq!(parse(input.as_bytes(), Config::default()), expected);
        }
    }

    /// Parse `input` as it would arrive in two pieces split at `split`, the
    /// second also when the window of a longer input ends there.
    fn in_two(input: &[u8], split: usize, resumable: bool) -> String {
        let mut text = Text::default();
        let config = Config {
            resumable,
            ..lenient()
        };
        let mut machine = Machine::new(input[..split].to_vec(), config);
        machine.whole = resumable;
        let mut stop = machine.run(&mut text);
        if stop == Stop::Suspended {
            if let Some((token, scan)) = machine.resume {
                let unfinished = still_unfinished(&input[..split], token, scan, true);
                assert!(unfinished.is_some(), "{input:?} at {split}");
            }
            machine.window = input.to_vec();
            machine.whole = true;
            stop = machine.run(&mut text);
        }
        end(stop, &machine, &text)
    }

    #[test]
    fn a_split_anywhere_changes_nothing() {
        for &(input, expected) in DOCUMENTS.iter().chain(LENIENT) {
            // A number at the end is not known to be complete before a blank.
            let input = format!("{input}\n");
            for split in (0..=input.len()).step_by(STEP) {
                for resumable in [false, true] {
                    let got = in_two(input.as_bytes(), split, resumable);
                    assert_eq!(got, expected, "{input:?} at {split}, {resumable}");
                }
            }
        }
    }

    #[test]
    fn no_input_panics_or_loops() {
        // Every document cut short, and with each byte replaced by one that
        // means something to the grammar.
        let marks = b"\"\\[]{},:/*-+.eE0u\n\0\xff";
        for &(input, _) in DOCUMENTS.iter().chain(LENIENT) {
            for at in (0..input.len()).step_by(STEP) {
                for config in [Config::default(), lenient()] {
                    parse(&input.as_bytes()[..at], config);
                    for &mark in marks {
                        let mut broken = input.as_bytes().to_vec();
                        broken[at] = mark;
                        broken.push(b'\n');
                        let whole = parse(&broken, config);
                        if config == lenient() && !cfg!(miri) {
                            for split in 0..=broken.len() {
                                assert_eq!(in_two(&broken, split, false), whole, "{broken:?}");
                            }
                        }
                    }
                }
            }
        }
    }

    #[test]
    fn stops_are_where_ruby_goes_on() {
        let mut text = Text::default();
        let config = Config {
            stop_at_values: true,
            stop_at_floats: true,
            ..Config::default()
        };
        let mut machine = Machine::new(br#"{"a": [1.5]}"#.to_vec(), config);
        let mut seen = Vec::new();
        let mut arrays = 0;
        loop {
            let stop = machine.run(&mut text);
            let value = match stop {
                Stop::Value(value) => value,
                Stop::Decimal { start, end } => {
                    seen.push(format!("decimal {start}..{end}"));
                    text.push("decimal".into())
                }
                Stop::Close => {
                    let frame = machine.frames.pop().unwrap();
                    machine.values.truncate(frame.head);
                    arrays += 1;
                    text.push(format!("closed {:?}", frame.kind))
                }
                stop => {
                    assert_eq!(stop, Stop::Done);
                    break;
                }
            };
            seen.push(text.shown[value].clone());
            machine.values.push(value);
            let top = machine.frames.last_mut().unwrap();
            if top.phase == Phase::ObjectKey {
                top.phase = Phase::ObjectColon;
            } else {
                top.completed();
            }
        }
        assert_eq!(arrays, 2);
        let expected = [
            "\"a\"",
            "decimal 7..10",
            "decimal",
            "closed Array",
            "closed Object",
        ];
        assert_eq!(seen, expected);
    }

    /// Makes nothing, for inputs too big to write out.
    struct Nothing;

    impl Sink for Nothing {
        type Value = u8;
        fn literal(&mut self, _which: Literal) -> u8 {
            0
        }
        fn integer(&mut self, _small: Option<i64>, _text: &[u8]) -> u8 {
            0
        }
        fn float(&mut self, _value: f64, _text: &[u8]) -> u8 {
            0
        }
        fn string(&mut self, _bytes: &[u8], _key: bool) -> u8 {
            0
        }
        fn array(&mut self, _items: &[u8]) -> u8 {
            0
        }
        fn object(&mut self, _pairs: &[u8], _offset: usize) -> u8 {
            0
        }
    }

    impl Store for Nothing {
        fn refused(&self) -> bool {
            false
        }
        fn earlier_frame(&mut self, _index: usize) -> Option<Frame> {
            None
        }
        fn earlier_values(&mut self, _from: usize, _to: usize) -> Vec<u8> {
            Vec::new()
        }
    }

    #[test]
    fn big_inputs_end() {
        let unchecked = Config {
            max_nesting: 0,
            allow_comments: true,
            ..Config::default()
        };
        let run =
            |input: String, config| Machine::new(input.into_bytes(), config).run(&mut Nothing);
        let deep = "[".repeat(SCALE) + &"]".repeat(SCALE);
        assert_eq!(run(deep.clone(), unchecked), Stop::Done);
        assert_eq!(run(deep, Config::default()), Stop::Nesting { depth: 101 });
        for input in [
            "1".repeat(SCALE),
            format!("0.{}", "1".repeat(SCALE / 10)),
            format!("\"{}\"", "\\n".repeat(SCALE)),
            " ".repeat(SCALE) + "1",
            "/**/".repeat(SCALE) + "1",
            format!("[{}1]", "1,".repeat(SCALE)),
        ] {
            assert_eq!(run(input, unchecked), Stop::Done);
        }
    }

    #[test]
    fn script_tags_are_escaped_whatever_their_case() {
        // Each from ruby 4.0.10's json 3.3.2, quotes taken off.
        let run = |text: &str, ascii_only| {
            let mut out = Vec::new();
            escape(text.as_bytes(), ascii_only, &mut out);
            String::from_utf8(out).expect("escaping keeps UTF-8")
        };
        assert_eq!(
            run("</script></SCRIPT <script <Script <!-- <b> </b> <", false),
            "\\u003c/script>\\u003c/SCRIPT \\u003cscript \\u003cScript \\u003c!-- <b> </b> <"
        );
        assert_eq!(run("é/\u{2028}<!--", false), "é/\u{2028}\\u003c!--");
        assert_eq!(run("é</script", true), "\\u00e9\\u003c/script");
        assert_eq!(run("<scrip", false), "<scrip");
    }
}
