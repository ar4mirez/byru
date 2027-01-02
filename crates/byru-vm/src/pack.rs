//! `Array#pack`, `String#unpack` and `#unpack1`: CRuby's `pack.c`.
//!
//! A format is directives, each a letter with an optional `_` or `!` (native
//! size), `<` or `>` (byte order) and a count, a number or `*`. It is read one
//! directive at a time, as it is acted on, so the first thing wrong is what is
//! raised, whether that is the format's fault or a value's.
//!
//! Nothing in here calls Ruby. What is packed is gathered outside the heap,
//! while the elements are read where they stand, and goes to the String once
//! the format ends. At an element only Ruby can convert, [`Packing::run`]
//! stops: what it has come to is put in an Array ([`save`]), `core/pack.rb`
//! converts the element, and [`pack_on`] goes on from there, reading the
//! format, the Array and the buffer anew, since a program may have changed
//! all three.
//!
//! [`pack_light`] and [`unpack_light`] are the same where the call stands. They
//! decline, with nothing changed, what raises or has to be converted.

use num_bigint::{BigInt, BigUint, Sign};
use num_traits::ToPrimitive;

use super::{
    ARRAY_SLOTS, Error, HeapKind, array_elements_of, array_len, array_set, class_handle,
    encoding_label, heap_kind, index_value, known_class_of, new_array, string_alloc,
};
use crate::class::Builtin;
use crate::heap::{Handle, HandleScope};
use crate::strings;
use crate::value::Value;

const TOO_FEW: Fault = Fault::Raise("ArgumentError", "too few arguments");
const TOO_LONG: Fault = Fault::Raise("RangeError", "pack length too big");
const NO_MEMORY: Fault = Fault::Raise("NoMemoryError", "failed to allocate memory");
const NO_CHECKSUM: Fault = Fault::Raise("ArgumentError", "% is not supported");
const INTO_ITSELF: Fault = Fault::Raise("ArgumentError", "cannot pack buffer object into itself");
const BAD_BASE64: Fault = Fault::Raise("ArgumentError", "invalid base64");
const MALFORMED: Fault = Fault::Raise("ArgumentError", "malformed UTF-8 character");

/// Why a format goes no further.
#[derive(Debug)]
pub(super) enum Fault {
    Raise(&'static str, &'static str),
    Say(&'static str, String),
    /// A letter that is no directive, which `core/pack.rb` words: the message
    /// shows the format as `inspect` would.
    Unknown(u8),
    /// `p` or `P`.
    Pointer,
}

impl Fault {
    /// The error, or the letter of [`Fault::Unknown`].
    fn error(self) -> Result<Error, u8> {
        Ok(match self {
            Fault::Raise(class, message) => Error::raise(class, message),
            Fault::Say(class, message) => Error::raise(class, message),
            Fault::Unknown(letter) => return Err(letter),
            Fault::Pointer => Error::Unknowable {
                what: "`pack`/`unpack` with `p` or `P`, which move raw pointers",
                needs: "a foreign-memory API, which is `Byru::FFI`'s (#105)",
            },
        })
    }
}

// ---------------------------------------------------------------------------
// The format
// ---------------------------------------------------------------------------

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Count {
    None,
    Star,
    Times(i64),
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
struct Directive {
    letter: u8,
    /// `_` or `!`.
    native: bool,
    /// The byte order written, `>` being big.
    big: Option<bool>,
    count: Count,
}

/// An integer directive's width in bytes, and whether it is big-endian and
/// signed. Little-endian and 64 bits wide is what every target is.
fn integer(directive: Directive) -> Option<(usize, bool, bool)> {
    let (size, native, big) = match directive.letter {
        b'C' | b'c' => (1, 1, false),
        b'S' | b's' => (2, 2, false),
        b'I' | b'i' => (4, 4, false),
        b'L' | b'l' => (4, 8, false),
        b'Q' | b'q' | b'J' | b'j' => (8, 8, false),
        b'n' => (2, 2, true),
        b'N' => (4, 4, true),
        b'v' => (2, 2, false),
        b'V' => (4, 4, false),
        _ => return None,
    };
    let size = if directive.native { native } else { size };
    let signed = matches!(directive.letter, b'c' | b's' | b'i' | b'l' | b'q' | b'j');
    Some((size, directive.big.unwrap_or(big), signed))
}

/// A float directive's width in bytes, and whether it is big-endian.
fn float(letter: u8) -> Option<(usize, bool)> {
    Some(match letter {
        b'd' | b'D' | b'E' => (8, false),
        b'f' | b'F' | b'e' => (4, false),
        b'G' => (8, true),
        b'g' => (4, true),
        _ => return None,
    })
}

/// The directive at `at`, which is left after it, or `None` at the end.
fn next_directive(format: &[u8], at: &mut usize) -> Result<Option<Directive>, Fault> {
    let letter = loop {
        let Some(&letter) = format.get(*at) else {
            return Ok(None);
        };
        *at += 1;
        match letter {
            b' ' | b'\t'..=b'\r' => {}
            b'#' => {
                while format.get(*at).is_some_and(|&b| b != b'\n') {
                    *at += 1;
                }
            }
            _ => break letter,
        }
    };
    let (mut native, mut big) = (false, None);
    while let Some(&modifier @ (b'_' | b'!' | b'<' | b'>')) = format.get(*at) {
        if !b"sSiIlLqQjJ".contains(&letter) {
            return Err(Fault::Say(
                "ArgumentError",
                format!(
                    "'{}' allowed only after types sSiIlLqQjJ",
                    char::from(modifier)
                ),
            ));
        }
        if matches!(modifier, b'_' | b'!') {
            native = true;
        } else if big.is_some() {
            return Err(Fault::Raise("RangeError", "Can't use both '<' and '>'"));
        } else {
            big = Some(modifier == b'>');
        }
        *at += 1;
    }
    let count = match format.get(*at) {
        Some(b'*') => {
            *at += 1;
            Count::Star
        }
        Some(b'0'..=b'9') => {
            let mut count = Some(0i64);
            while let Some(&digit @ b'0'..=b'9') = format.get(*at) {
                count = count
                    .and_then(|n| n.checked_mul(10))
                    .and_then(|n| n.checked_add(i64::from(digit - b'0')));
                *at += 1;
            }
            Count::Times(count.ok_or(TOO_LONG)?)
        }
        _ => Count::None,
    };
    Ok(Some(Directive {
        letter,
        native,
        big,
        count,
    }))
}

/// The bytes of a String's own slots, which the caller knows `string` has.
fn bytes_of<'s>(scope: &'s HandleScope<'_>, string: Value) -> &'s [u8] {
    strings::content_of(scope, string).map_or(&[], |(bytes, _)| bytes)
}

/// Whether `value` is a String whose class is remembered.
fn is_text(scope: &HandleScope<'_>, value: Value) -> bool {
    !value.is_immediate()
        && (scope.class_object_of(value) == Some(scope.class_object(Builtin::String.id()))
            || known_class_of(scope, value)
                .is_some_and(|class| scope.classes().repr(class) == Some(Builtin::String)))
}

/// A format given as the String it has to be, in an encoding it can be read in.
fn readable(scope: &HandleScope<'_>, format: Value) -> bool {
    is_text(scope, format)
        && strings::content_of(scope, format)
            .is_some_and(|(_, encoding)| strings::ascii_compatible(encoding))
}

/// [`readable`], asked of any object: false for no String.
fn read_format(scope: &mut HandleScope<'_>, format: Value) -> Result<bool, Error> {
    if heap_kind(scope, format) != Some(HeapKind::Str) {
        return Ok(false);
    }
    let encoding = strings::content_of(scope, format).map_or(strings::BINARY, |(_, e)| e);
    if strings::ascii_compatible(encoding) {
        return Ok(true);
    }
    Err(Error::raise(
        "Encoding::CompatibilityError",
        format!("ASCII incompatible encoding: {}", encoding_label(encoding)),
    ))
}

// ---------------------------------------------------------------------------
// Packing
// ---------------------------------------------------------------------------

/// What Ruby has to make of an element. The numbers are `core/pack.rb`'s.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Want {
    Integer = 0,
    Float = 1,
    /// `to_str`'s answer.
    String = 2,
    /// `to_s`'s.
    Text = 3,
}

/// Why [`Packing::run`] came back before the end.
enum Halt {
    Fault(Fault),
    Convert(Want, Value),
}

impl From<Fault> for Halt {
    fn from(fault: Fault) -> Halt {
        Halt::Fault(fault)
    }
}

/// An Integer as it is packed.
enum Whole<'a> {
    Small(i64),
    /// Two's complement, least byte first, as [`crate::bignum`] keeps it.
    Big(&'a [u8]),
}

impl<'a> Whole<'a> {
    /// `value`, or a Float cut to one where a word holds it.
    fn of(scope: &'a HandleScope<'_>, value: Value) -> Option<Whole<'a>> {
        if let Some(n) = value.as_fixnum() {
            return Some(Whole::Small(n));
        }
        if let Some(f) = value.as_flonum() {
            return (f.abs() < 9e18).then_some(Whole::Small(f as i64));
        }
        (scope.class_object_of(value)? == scope.class_object(Builtin::Integer.id()))
            .then(|| scope.bytes_of(value).map(Whole::Big))?
    }

    /// The low eight bytes.
    fn low(&self) -> u64 {
        match *self {
            Whole::Small(n) => n as u64,
            Whole::Big(bytes) => {
                let sign = if bytes.last().is_some_and(|b| b & 0x80 != 0) {
                    0xff
                } else {
                    0
                };
                let mut low = [sign; 8];
                let len = bytes.len().min(8);
                low[..len].copy_from_slice(&bytes[..len]);
                u64::from_le_bytes(low)
            }
        }
    }
}

/// A Float, or an Integer that is a small one, as it is packed.
fn real(scope: &HandleScope<'_>, value: Value) -> Option<f64> {
    if let Some(f) = value.as_flonum() {
        return Some(f);
    }
    if let Some(n) = value.as_fixnum() {
        return Some(n as f64);
    }
    (scope.class_object_of(value)? == scope.class_object(Builtin::Float.id())).then_some(())?;
    Some(f64::from_le_bytes(scope.bytes_of(value)?.try_into().ok()?))
}

/// `f` as a single, where past the largest is an infinity whatever it rounds to.
fn single(f: f64) -> f32 {
    if f > f64::from(f32::MAX) {
        f32::INFINITY
    } else if f < f64::from(f32::MIN) {
        f32::NEG_INFINITY
    } else {
        f as f32
    }
}

/// A `pack` under way, between two elements.
struct Packing {
    /// Where the next directive is, in a format of `length` bytes.
    at: usize,
    length: usize,
    /// The next element.
    item: usize,
    /// The result's encoding so far.
    encoding: u8,
    /// The directive under way, and how many elements it has left to take.
    doing: Option<(Directive, i64)>,
    /// How much of the buffer stays, and what goes after it.
    kept: usize,
    out: Vec<u8>,
}

impl Packing {
    fn new(length: usize, kept: usize) -> Packing {
        Packing {
            at: 0,
            length,
            item: 0,
            encoding: strings::US_ASCII,
            doing: None,
            kept,
            out: Vec::new(),
        }
    }

    /// Pack the elements of `array` by `format` from here on, `given` standing
    /// for the one taken last.
    fn run(
        &mut self,
        scope: &HandleScope<'_>,
        array: Value,
        format: Value,
        buffer: Value,
        mut given: Option<Value>,
    ) -> Result<(), Halt> {
        let elements = array_elements_of(scope, array).unwrap_or(&[]);
        let format = bytes_of(scope, format);
        loop {
            let (directive, left) = match self.doing.take() {
                Some(doing) => doing,
                None => {
                    if self.at >= self.length {
                        return Ok(());
                    }
                    if format.len() != self.length {
                        let message = "format string modified";
                        return Err(Fault::Raise("RuntimeError", message).into());
                    }
                    let Some(directive) = next_directive(format, &mut self.at)? else {
                        return Ok(());
                    };
                    match directive.letter {
                        b'U' if self.encoding == strings::US_ASCII => {
                            self.encoding = strings::UTF_8;
                        }
                        b'U' | b'm' | b'M' | b'u' => {}
                        _ => self.encoding = strings::BINARY,
                    }
                    let rest = elements.len().saturating_sub(self.item) as i64;
                    let left = match directive.count {
                        Count::None => 1,
                        Count::Times(times) => times,
                        Count::Star => rest,
                    };
                    (directive, left)
                }
            };
            if let Some((size, big, _)) = integer(directive) {
                let whole = |out: &mut Vec<u8>, n: Whole<'_>| {
                    let n = n.low();
                    if big {
                        out.extend_from_slice(&n.to_be_bytes()[8 - size..]);
                    } else {
                        out.extend_from_slice(&n.to_le_bytes()[..size]);
                    }
                    Ok(())
                };
                let mut left = left;
                if given.is_none() {
                    left = self.fixnums(elements, left, size, big);
                }
                self.integers(scope, elements, directive, left, given.take(), whole)?;
                continue;
            }
            if let Some((size, big)) = float(directive.letter) {
                let mut left = left;
                self.out
                    .reserve((left.max(0) as usize).min(elements.len()) * size);
                while left > 0 {
                    let value = self.take(elements, &mut given)?;
                    let Some(f) = real(scope, value) else {
                        self.doing = Some((directive, left));
                        return Err(Halt::Convert(Want::Float, value));
                    };
                    match (size, big) {
                        (4, false) => self.out.extend_from_slice(&single(f).to_le_bytes()),
                        (4, true) => self.out.extend_from_slice(&single(f).to_be_bytes()),
                        (_, false) => self.out.extend_from_slice(&f.to_le_bytes()),
                        (_, true) => self.out.extend_from_slice(&f.to_be_bytes()),
                    }
                    left -= 1;
                }
                continue;
            }
            match directive.letter {
                b'U' => {
                    self.integers(scope, elements, directive, left, given.take(), code_point)?;
                }
                b'w' => self.integers(scope, elements, directive, left, given.take(), ber)?,
                b'a' | b'A' | b'Z' | b'B' | b'b' | b'H' | b'h' | b'm' | b'M' | b'u' => {
                    // Ruby has made a String of what it was given.
                    let converted = given.is_some();
                    let value = self.take(elements, &mut given)?;
                    let letter = directive.letter;
                    let bytes = if value == Value::NIL && !matches!(letter, b'm' | b'M' | b'u') {
                        &[]
                    } else if converted || is_text(scope, value) {
                        if value == buffer {
                            return Err(INTO_ITSELF.into());
                        }
                        bytes_of(scope, value)
                    } else {
                        self.doing = Some((directive, left));
                        let want = if letter == b'M' {
                            Want::Text
                        } else {
                            Want::String
                        };
                        return Err(Halt::Convert(want, value));
                    };
                    self.string(directive, bytes)?;
                }
                b'x' => self.grow(0, self.moved(directive))?,
                b'X' => self.shrink(self.moved(directive))?,
                b'@' => {
                    let to = self.moved(directive);
                    let now = self.size();
                    if to > now {
                        self.grow(0, to - now)?;
                    } else {
                        self.shrink(now - to)?;
                    }
                }
                b'%' => return Err(NO_CHECKSUM.into()),
                b'p' | b'P' => return Err(Fault::Pointer.into()),
                letter => return Err(Fault::Unknown(letter).into()),
            }
        }
    }

    /// The count of `x`, `X` and `@`, whose `*` is none.
    fn moved(&self, directive: Directive) -> u64 {
        match directive.count {
            Count::None => 1,
            Count::Star => 0,
            Count::Times(times) => times as u64,
        }
    }

    fn take(&mut self, elements: &[Value], given: &mut Option<Value>) -> Result<Value, Fault> {
        if let Some(value) = given.take() {
            return Ok(value);
        }
        let value = *elements.get(self.item).ok_or(TOO_FEW)?;
        self.item += 1;
        Ok(value)
    }

    /// Pack the small Integers that are next, up to `left` of them, and answer
    /// how many are then left.
    fn fixnums(&mut self, elements: &[Value], left: i64, size: usize, big: bool) -> i64 {
        fn run<const N: usize>(
            out: &mut Vec<u8>,
            elements: &[Value],
            bytes: impl Fn(i64) -> [u8; N],
        ) -> usize {
            out.reserve(elements.len() * N);
            let mut done = 0;
            for element in elements {
                let Some(n) = element.as_fixnum() else { break };
                out.extend_from_slice(&bytes(n));
                done += 1;
            }
            done
        }
        let rest = elements.get(self.item..).unwrap_or(&[]);
        let next = &rest[..rest.len().min(left.max(0) as usize)];
        let out = &mut self.out;
        let done = match (size, big) {
            (1, _) => run(out, next, |n| [n as u8]),
            (2, false) => run(out, next, |n| (n as u16).to_le_bytes()),
            (2, true) => run(out, next, |n| (n as u16).to_be_bytes()),
            (4, false) => run(out, next, |n| (n as u32).to_le_bytes()),
            (4, true) => run(out, next, |n| (n as u32).to_be_bytes()),
            (_, false) => run(out, next, i64::to_le_bytes),
            (_, true) => run(out, next, i64::to_be_bytes),
        };
        self.item += done;
        left - done as i64
    }

    fn integers(
        &mut self,
        scope: &HandleScope<'_>,
        elements: &[Value],
        directive: Directive,
        mut left: i64,
        mut given: Option<Value>,
        pack: impl Fn(&mut Vec<u8>, Whole<'_>) -> Result<(), Fault>,
    ) -> Result<(), Halt> {
        while left > 0 {
            let value = self.take(elements, &mut given)?;
            let Some(n) = Whole::of(scope, value) else {
                self.doing = Some((directive, left));
                return Err(Halt::Convert(Want::Integer, value));
            };
            pack(&mut self.out, n)?;
            left -= 1;
        }
        Ok(())
    }

    /// How long the result is.
    fn size(&self) -> u64 {
        (self.kept + self.out.len()) as u64
    }

    /// Put `count` bytes of `fill` on the end.
    fn grow(&mut self, fill: u8, count: u64) -> Result<(), Fault> {
        let size = self.size().saturating_add(count);
        if size >= i64::MAX as u64 {
            return Err(Fault::Raise("ArgumentError", "string size too big"));
        }
        if size > u64::from(u32::MAX) || self.out.try_reserve(count as usize).is_err() {
            return Err(NO_MEMORY);
        }
        self.out.resize(self.out.len() + count as usize, fill);
        Ok(())
    }

    /// Take `count` bytes off the end, out of the buffer's own past those.
    fn shrink(&mut self, count: u64) -> Result<(), Fault> {
        if count > self.size() {
            return Err(Fault::Raise("ArgumentError", "X outside of string"));
        }
        let count = count as usize;
        let packed = self.out.len();
        self.out.truncate(packed.saturating_sub(count));
        self.kept -= count.saturating_sub(packed);
        Ok(())
    }

    /// Pack one String by a directive that takes one.
    fn string(&mut self, directive: Directive, bytes: &[u8]) -> Result<(), Fault> {
        let letter = directive.letter;
        let len = bytes.len() as u64;
        let star = directive.count == Count::Star;
        let count = match directive.count {
            Count::None => 1,
            Count::Star => len,
            Count::Times(times) => times as u64,
        };
        let taken = &bytes[..count.min(len) as usize];
        match letter {
            b'a' | b'A' | b'Z' => {
                self.out.extend_from_slice(taken);
                let fill = if letter == b'A' { b' ' } else { 0 };
                let short = count - taken.len() as u64;
                self.grow(fill, short + u64::from(star && letter == b'Z'))
            }
            b'B' | b'b' => {
                self.out
                    .extend(taken.chunks(8).map(|bits| pack_bits(bits, letter == b'B')));
                // Half a byte for each bit that is not there, as CRuby has it.
                let missing = count.saturating_sub(len);
                self.grow(0, missing.div_ceil(2))
            }
            b'H' | b'h' => {
                self.out
                    .extend(taken.chunks(2).map(|pair| pack_hex(pair, letter == b'H')));
                let missing = count.div_ceil(2) - (taken.len() as u64).div_ceil(2);
                self.grow(0, missing)
            }
            b'm' | b'M' | b'u' => {
                let room = bytes.len() + bytes.len() / 2;
                self.out.try_reserve(room).map_err(|_| NO_MEMORY)?;
                let count = match directive.count {
                    Count::Star => 1,
                    _ => count,
                };
                match letter {
                    b'M' => quote(&mut self.out, bytes, if count <= 1 { 72 } else { count }),
                    b'm' if count == 0 => encode(&mut self.out, bytes, BASE64, b'='),
                    _ => {
                        let line = match count {
                            0..=2 => 45,
                            64.. if letter == b'u' => 63,
                            _ => count / 3 * 3,
                        };
                        for line in bytes.chunks(line.min(u64::from(u32::MAX)) as usize) {
                            if letter == b'u' {
                                self.out.push(line.len() as u8 + b' ');
                                encode(&mut self.out, line, UU, b'`');
                            } else {
                                encode(&mut self.out, line, BASE64, b'=');
                            }
                            self.out.push(b'\n');
                        }
                    }
                }
                Ok(())
            }
            _ => Ok(()),
        }
    }

    /// Put what is packed in `buffer`, which the caller has asked may change.
    fn flush(&mut self, scope: &mut HandleScope<'_>, buffer: Value) -> Result<(), Fault> {
        if self.size() > u64::from(u32::MAX) {
            return Err(NO_MEMORY);
        }
        let mut nested = scope.nested();
        let string = nested.root(buffer);
        let old = strings::bytesize(&mut nested, string);
        if old != self.kept || !self.out.is_empty() {
            let over = old.saturating_sub(self.kept);
            strings::splice(&mut nested, string, self.kept, over, &self.out);
        }
        self.kept = strings::bytesize(&mut nested, string);
        self.out.clear();
        Ok(())
    }

    /// The String packed, `buffer` where there is one.
    fn finish(mut self, scope: &mut HandleScope<'_>, buffer: Value) -> Result<Value, Fault> {
        if buffer == Value::NIL {
            return text(scope, &self.out, self.encoding);
        }
        self.flush(scope, buffer)?;
        // CRuby labels a buffer only where the result is not BINARY.
        if self.encoding != strings::BINARY {
            let mut nested = scope.nested();
            let string = nested.root(buffer);
            strings::set_encoding(&mut nested, string, self.encoding);
        }
        Ok(buffer)
    }
}

/// A new String of `bytes`.
fn text(scope: &mut HandleScope<'_>, bytes: &[u8], encoding: u8) -> Result<Value, Fault> {
    if u32::try_from(bytes.len()).is_err() {
        return Err(NO_MEMORY);
    }
    let class = class_handle(scope, Builtin::String);
    Ok(string_alloc(scope, class, bytes, encoding))
}

/// `U`: the original UTF-8, which runs to six bytes and 0x7fffffff.
fn code_point(out: &mut Vec<u8>, n: Whole<'_>) -> Result<(), Fault> {
    let n = match n {
        Whole::Small(n) => n,
        Whole::Big(bytes) => BigInt::from_signed_bytes_le(bytes)
            .to_i64()
            .ok_or(Fault::Raise(
                "RangeError",
                "bignum too big to convert into 'long'",
            ))?,
    };
    let count = match n {
        0..=0x7f => {
            out.push(n as u8);
            return Ok(());
        }
        0x80..=0x7ff => 2,
        0x800..=0xffff => 3,
        0x1_0000..=0x1f_ffff => 4,
        0x20_0000..=0x3ff_ffff => 5,
        0x400_0000..=0x7fff_ffff => 6,
        _ => return Err(Fault::Raise("RangeError", "pack(U): value out of range")),
    };
    let lead = (0xff00u32 >> count) as u8;
    out.push(lead | (n >> (6 * (count - 1))) as u8);
    for at in (0..count - 1).rev() {
        out.push(0x80 | (n >> (6 * at)) as u8 & 0x3f);
    }
    Ok(())
}

/// `w`: seven bits a byte, the first ones first, each but the last marked.
fn ber(out: &mut Vec<u8>, n: Whole<'_>) -> Result<(), Fault> {
    const NEGATIVE: Fault = Fault::Raise("ArgumentError", "can't compress negative numbers");
    match n {
        Whole::Small(n) => {
            let n = u64::try_from(n).map_err(|_| NEGATIVE)?;
            let groups = (64 - n.leading_zeros()).div_ceil(7).max(1);
            for at in (0..groups).rev() {
                let more = if at > 0 { 0x80 } else { 0 };
                out.push((n >> (7 * at)) as u8 & 0x7f | more);
            }
        }
        Whole::Big(bytes) => {
            if bytes.last().is_some_and(|b| b & 0x80 != 0) {
                return Err(NEGATIVE);
            }
            let digits = BigUint::from_bytes_le(bytes).to_radix_be(128);
            let last = digits.len() - 1;
            out.extend(digits[..last].iter().map(|digit| digit | 0x80));
            out.push(digits[last]);
        }
    }
    Ok(())
}

/// Up to eight characters as the bits of a byte, by the lowest bit of each.
fn pack_bits(bits: &[u8], high_first: bool) -> u8 {
    bits.iter().enumerate().fold(0, |byte, (at, bit)| {
        let place = if high_first { 7 - at } else { at };
        byte | (bit & 1) << place
    })
}

/// Up to two characters as the nibbles of a byte. Any letter counts from ten.
fn pack_hex(pair: &[u8], high_first: bool) -> u8 {
    pair.iter().enumerate().fold(0, |byte, (at, &c)| {
        let nibble = if c.is_ascii_alphabetic() {
            ((c & 15) + 9) & 15
        } else {
            c & 15
        };
        byte | nibble << if (at == 0) == high_first { 4 } else { 0 }
    })
}

const BASE64: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const UU: &[u8; 64] = b"`!\"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_";

/// Three bytes as four characters of `table`, the last ones `padding`.
fn encode(out: &mut Vec<u8>, bytes: &[u8], table: &[u8; 64], padding: u8) {
    let six = |n: u32, shift: u32| table[(n >> shift & 63) as usize];
    let mut groups = bytes.chunks_exact(3);
    for group in &mut groups {
        let n = u32::from_be_bytes([0, group[0], group[1], group[2]]);
        out.extend_from_slice(&[six(n, 18), six(n, 12), six(n, 6), six(n, 0)]);
    }
    match *groups.remainder() {
        [a] => {
            let n = u32::from(a) << 16;
            out.extend_from_slice(&[six(n, 18), six(n, 12), padding, padding]);
        }
        [a, b] => {
            let n = u32::from(a) << 16 | u32::from(b) << 8;
            out.extend_from_slice(&[six(n, 18), six(n, 12), six(n, 6), padding]);
        }
        _ => {}
    }
}

/// `M`, CRuby's `qpencode`: bytes past `~`, controls other than a newline and a
/// tab, and `=` are escaped; a space or tab before a newline gets a soft break;
/// so does a line past `limit`, and a last line without a newline.
fn quote(out: &mut Vec<u8>, bytes: &[u8], limit: u64) {
    let (mut column, mut previous) = (0, None);
    for &byte in bytes {
        match byte {
            b'\n' => {
                if let Some(b' ' | b'\t') = previous {
                    out.extend_from_slice(b"=\n");
                }
                out.push(b'\n');
                column = 0;
                previous = Some(byte);
            }
            b'=' | 127.. | 0..=8 | 11..=31 => {
                let hex = |nibble: u8| b"0123456789ABCDEF"[usize::from(nibble)];
                out.extend_from_slice(&[b'=', hex(byte >> 4), hex(byte & 15)]);
                column += 3;
                previous = None;
            }
            _ => {
                out.push(byte);
                column += 1;
                previous = Some(byte);
            }
        }
        if column > limit {
            out.extend_from_slice(b"=\n");
            column = 0;
            previous = Some(b'\n');
        }
    }
    if column > 0 {
        out.extend_from_slice(b"=\n");
    }
}

/// The places of a [`Packing`] in the Array Ruby holds it in while it converts
/// an element: the String, what is wanted and the element are what
/// `core/pack.rb` reads, and the rest is for [`pack_on`].
const SAVED: usize = 11;

fn save(
    scope: &mut HandleScope<'_>,
    packing: &Packing,
    string: Value,
    format: Value,
    (want, value): (Want, Value),
    into: Option<Value>,
) -> Value {
    let (directive, left) = packing.doing.unwrap_or((
        Directive {
            letter: 0,
            native: false,
            big: None,
            count: Count::None,
        },
        0,
    ));
    let flags = usize::from(directive.letter)
        | usize::from(directive.native) << 8
        | usize::from(directive.big.is_some()) << 9
        | usize::from(directive.big == Some(true)) << 10
        | usize::from(directive.count == Count::Star) << 11;
    // Past a fixnum there are too few elements either way.
    let left = Value::fixnum(left).unwrap_or(Value::fixnum_in_range(Value::FIXNUM_MAX));
    let saved: [Value; SAVED] = [
        string,
        index_value(want as usize),
        value,
        format,
        index_value(packing.at),
        index_value(packing.length),
        index_value(packing.item),
        index_value(usize::from(packing.encoding)),
        index_value(flags),
        left,
        match directive.count {
            Count::Times(times) => Value::fixnum(times).unwrap_or(left),
            _ => Value::NIL,
        },
    ];
    let Some(array) = into else {
        return new_array(scope, &saved);
    };
    let handle = scope.root(array);
    for (at, value) in saved.into_iter().enumerate() {
        array_set(scope, handle, at, value);
    }
    array
}

/// What a `pack` has come to.
pub(super) enum Packed {
    Done(Value),
    /// An element is Ruby's to convert: what [`save`] answers.
    Convert(Value),
    /// The format or the buffer is Ruby's to convert, refuse or thaw.
    Ask,
    /// A letter that is no directive.
    Unknown(u8),
}

/// `Array#__pack__(format, buffer)`, where the call stands.
#[inline(never)]
pub(super) fn pack_light(
    scope: &mut HandleScope<'_>,
    array: Value,
    format: Value,
    buffer: Value,
) -> Option<Value> {
    if !readable(scope, format) {
        return None;
    }
    let kept = if buffer == Value::NIL {
        0
    } else if is_text(scope, buffer) && !scope.is_frozen_or_chilled_of(buffer) {
        bytes_of(scope, buffer).len()
    } else {
        return None;
    };
    let mut packing = Packing::new(bytes_of(scope, format).len(), kept);
    packing.run(scope, array, format, buffer, None).ok()?;
    if packing.size() > u64::from(u32::MAX) {
        return None;
    }
    packing.finish(&mut scope.nested(), buffer).ok()
}

/// `Array#__pack__(format, buffer)`.
pub(super) fn pack(
    scope: &mut HandleScope<'_>,
    array: Value,
    format: Value,
    buffer: Value,
) -> Result<Packed, Error> {
    let changes = buffer == Value::NIL
        || (heap_kind(scope, buffer) == Some(HeapKind::Str)
            && !scope.is_frozen_or_chilled_of(buffer));
    if !read_format(scope, format)? || !changes {
        return Ok(Packed::Ask);
    }
    let kept = bytes_of(scope, buffer).len();
    let packing = Packing::new(bytes_of(scope, format).len(), kept);
    run_on(scope, packing, array, format, buffer, None, None)
}

/// `Array#__pack_on__(saved, value)`: go on from `saved` with `value`, what the
/// element came to.
pub(super) fn pack_on(
    scope: &mut HandleScope<'_>,
    array: Value,
    saved: Value,
    value: Value,
) -> Result<Packed, Error> {
    const REFUSED: Error = Error::NoDispatch {
        op: "Array#__pack_on__",
        operands: "an Array `__pack__` did not make",
    };
    let Some(
        &[
            string,
            _,
            _,
            format,
            at,
            length,
            item,
            encoding,
            flags,
            left,
            times,
        ],
    ) = array_elements_of(scope, saved)
    else {
        return Err(REFUSED);
    };
    let number = |value: Value| value.as_fixnum().and_then(|n| usize::try_from(n).ok());
    let (Some(at), Some(length), Some(item), Some(encoding), Some(flags), Some(left)) = (
        number(at),
        number(length),
        number(item),
        number(encoding),
        number(flags),
        left.as_fixnum(),
    ) else {
        return Err(REFUSED);
    };
    let directive = Directive {
        letter: flags as u8,
        native: flags & 1 << 8 != 0,
        big: (flags & 1 << 9 != 0).then_some(flags & 1 << 10 != 0),
        count: match times.as_fixnum() {
            Some(times) => Count::Times(times),
            None if flags & 1 << 11 != 0 => Count::Star,
            None => Count::None,
        },
    };
    let packing = Packing {
        at,
        length,
        item,
        encoding: encoding as u8,
        doing: Some((directive, left)),
        kept: bytes_of(scope, string).len(),
        out: Vec::new(),
    };
    run_on(
        scope,
        packing,
        array,
        format,
        string,
        Some(value),
        Some(saved),
    )
}

/// The format of a call of `__pack__`, or of `__pack_on__`.
pub(super) fn format_of(scope: &HandleScope<'_>, args: &[Value], on: bool) -> Value {
    let Some(&first) = args.first() else {
        return Value::NIL;
    };
    if !on {
        return first;
    }
    let saved = array_elements_of(scope, first).unwrap_or(&[]);
    saved.get(3).copied().unwrap_or(Value::NIL)
}

/// Pack until the end, an error or an element that is Ruby's. What is packed
/// is then in the buffer, or for `nil` in a new String.
fn run_on(
    scope: &mut HandleScope<'_>,
    mut packing: Packing,
    array: Value,
    format: Value,
    buffer: Value,
    given: Option<Value>,
    saved: Option<Value>,
) -> Result<Packed, Error> {
    // Off the stack by now, and no Ruby variable need hold a converted format.
    for value in [array, format, buffer].into_iter().chain(saved) {
        scope.root(value);
    }
    let packed = match packing.run(scope, array, format, buffer, given) {
        Ok(()) => packing.finish(scope, buffer).map(Packed::Done),
        Err(Halt::Fault(fault)) if buffer == Value::NIL => Err(fault),
        Err(Halt::Fault(fault)) => packing.flush(scope, buffer).and(Err(fault)),
        Err(Halt::Convert(want, value)) => {
            let string = if buffer == Value::NIL {
                text(scope, &packing.out, strings::BINARY)
            } else {
                packing.flush(scope, buffer).map(|()| buffer)
            };
            string.map(|string| {
                scope.root(string);
                let saved = save(scope, &packing, string, format, (want, value), saved);
                Packed::Convert(saved)
            })
        }
    };
    packed.or_else(|fault| match fault.error() {
        Ok(error) => Err(error),
        Err(letter) => Ok(Packed::Unknown(letter)),
    })
}

// ---------------------------------------------------------------------------
// Unpacking
// ---------------------------------------------------------------------------

/// Which values an unpacking is for.
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Mode {
    /// `unpack`: every one, and nil for each a count asked for past the end.
    All,
    /// `unpack1`: the first.
    First,
    /// `unpack` with a block: every one there is, up to an error, and then
    /// whether there was one.
    Each,
}

impl Mode {
    /// `core/pack.rb`'s number for it.
    fn of(value: Value) -> Mode {
        match value.as_fixnum() {
            Some(1) => Mode::First,
            Some(2) => Mode::Each,
            _ => Mode::All,
        }
    }
}

/// An `unpack` under way.
struct Unpacking<'s, 'h> {
    scope: &'s mut HandleScope<'h>,
    string: Handle<'h>,
    /// The String's length, and where in it the next value is.
    end: usize,
    at: usize,
    mode: Mode,
    /// The values, each rooted, and how many nils follow them.
    values: Vec<Value>,
    nils: usize,
}

/// Room for `more` in `out`.
fn room<T>(out: &mut Vec<T>, more: usize) -> Result<(), Fault> {
    out.try_reserve(more).map_err(|_| NO_MEMORY)
}

impl<'h> Unpacking<'_, 'h> {
    fn bytes(&self) -> &[u8] {
        bytes_of(self.scope, self.scope.get(self.string))
    }

    fn push(&mut self, value: Value) {
        if self.nils > 0 {
            let filled = self.values.len() + self.nils;
            self.values.resize(filled, Value::NIL);
            self.nils = 0;
        }
        if !value.is_immediate() {
            self.scope.root(value);
        }
        self.values.push(value);
    }

    fn push_text(&mut self, bytes: &[u8], encoding: u8) -> Result<(), Fault> {
        let value = text(self.scope, bytes, encoding)?;
        self.push(value);
        Ok(())
    }

    /// Whether the value that was wanted is there.
    fn is_done(&self) -> bool {
        self.mode == Mode::First && !self.values.is_empty()
    }

    fn run(&mut self, format: Value) -> Result<(), Fault> {
        let mut from = 0;
        while !self.is_done() {
            let next = next_directive(bytes_of(self.scope, format), &mut from)?;
            let Some(directive) = next else { break };
            let last = from == bytes_of(self.scope, format).len();
            self.directive(directive, last)?;
        }
        Ok(())
    }

    fn directive(&mut self, directive: Directive, last: bool) -> Result<(), Fault> {
        let left = self.end - self.at;
        let star = directive.count == Count::Star;
        let count = match directive.count {
            // `@` alone stays where the String starts, but at the end of a
            // format, where CRuby has no next byte to look at.
            Count::None => usize::from(directive.letter != b'@' || last),
            Count::Star => left,
            Count::Times(times) => times as usize,
        };
        if let Some((size, big, signed)) = integer(directive) {
            let (there, missing) = self.fit(count, size, star);
            self.integers(there, size, big, signed)?;
            return self.pad(missing);
        }
        if let Some((size, big)) = float(directive.letter) {
            let (there, missing) = self.fit(count, size, star);
            self.floats(there, size, big)?;
            return self.pad(missing);
        }
        match directive.letter {
            letter @ (b'a' | b'A' | b'Z') => self.field(letter, count.min(left), star),
            b'B' | b'b' => self.bits(count, star, directive.letter == b'B'),
            b'H' | b'h' => self.hex(count, star, directive.letter == b'H'),
            b'U' => self.code_points(count),
            b'w' => self.compressed(count),
            b'm' => self.base64(directive.count == Count::Times(0)),
            b'M' => self.quoted(),
            b'u' => self.uu(),
            b'x' if count > left => Err(Fault::Raise("ArgumentError", "x outside of string")),
            b'x' => {
                self.at += count;
                Ok(())
            }
            b'X' if count > self.at => Err(Fault::Raise("ArgumentError", "X outside of string")),
            b'X' => {
                self.at -= count;
                Ok(())
            }
            b'@' if count > self.end => Err(Fault::Raise("ArgumentError", "@ outside of string")),
            b'@' => {
                self.at = count;
                Ok(())
            }
            b'%' => Err(NO_CHECKSUM),
            b'p' | b'P' => Err(Fault::Pointer),
            letter => Err(Fault::Unknown(letter)),
        }
    }

    /// How many of `count` values of `size` bytes are there, and how many are
    /// not that were asked for by number.
    fn fit(&self, count: usize, size: usize, star: bool) -> (usize, usize) {
        let there = (self.end - self.at) / size;
        let missing = if star { 0 } else { count.saturating_sub(there) };
        (count.min(there), missing)
    }

    /// Nil for each of `missing` values.
    fn pad(&mut self, missing: usize) -> Result<(), Fault> {
        if missing == 0 || self.mode != Mode::All {
            return Ok(());
        }
        let size = (self.values.len() + self.nils).saturating_add(missing);
        // `ARY_MAX_SIZE`, and what an Array holds here.
        if size > i64::MAX as usize / 8 {
            let message = format!("index {} too big", size - 1);
            return Err(Fault::Say("IndexError", message));
        }
        let more = size - self.values.len();
        if u32::try_from(size).is_err() {
            return Err(NO_MEMORY);
        }
        // Asked of the allocator and given back: what the Array will take.
        room(&mut Vec::<Value>::new(), more)?;
        self.nils += missing;
        Ok(())
    }

    fn integers(
        &mut self,
        mut count: usize,
        size: usize,
        big: bool,
        signed: bool,
    ) -> Result<(), Fault> {
        /// The small Integers that are next, and how many there were.
        fn run<const N: usize>(
            values: &mut Vec<Value>,
            bytes: &[u8],
            read: impl Fn([u8; N]) -> Option<Value>,
        ) -> usize {
            let mut done = 0;
            for chunk in bytes.chunks_exact(N) {
                let Some(value) = chunk.try_into().ok().and_then(&read) else {
                    break;
                };
                values.push(value);
                done += 1;
            }
            done
        }
        let small = Value::fixnum_in_range;
        if self.mode == Mode::First {
            count = count.min(1);
        }
        if count > 0 && self.nils > 0 {
            let filled = self.values.len() + self.nils;
            self.values.resize(filled, Value::NIL);
            self.nils = 0;
        }
        room(&mut self.values, count)?;
        while count > 0 {
            let mut values = std::mem::take(&mut self.values);
            let out = &mut values;
            let next = &self.bytes()[self.at..self.at + count * size];
            let done = match (size, big, signed) {
                (1, _, false) => run(out, next, |[b]: [u8; 1]| Some(small(b.into()))),
                (1, _, true) => run(out, next, |[b]: [u8; 1]| Some(small((b as i8).into()))),
                (2, false, false) => run(out, next, |b| Some(small(u16::from_le_bytes(b).into()))),
                (2, false, true) => run(out, next, |b| Some(small(i16::from_le_bytes(b).into()))),
                (2, true, false) => run(out, next, |b| Some(small(u16::from_be_bytes(b).into()))),
                (2, true, true) => run(out, next, |b| Some(small(i16::from_be_bytes(b).into()))),
                (4, false, false) => run(out, next, |b| Some(small(u32::from_le_bytes(b).into()))),
                (4, false, true) => run(out, next, |b| Some(small(i32::from_le_bytes(b).into()))),
                (4, true, false) => run(out, next, |b| Some(small(u32::from_be_bytes(b).into()))),
                (4, true, true) => run(out, next, |b| Some(small(i32::from_be_bytes(b).into()))),
                (_, false, true) => run(out, next, |b| Value::fixnum(i64::from_le_bytes(b))),
                (_, true, true) => run(out, next, |b| Value::fixnum(i64::from_be_bytes(b))),
                (_, _, false) => run(out, next, |b| {
                    let n = if big {
                        u64::from_be_bytes(b)
                    } else {
                        u64::from_le_bytes(b)
                    };
                    i64::try_from(n).ok().and_then(Value::fixnum)
                }),
            };
            self.values = values;
            self.at += done * size;
            count -= done;
            if count == 0 {
                break;
            }
            // Eight bytes that are no small Integer.
            let Some(&word) = self.bytes()[self.at..].first_chunk::<8>() else {
                break;
            };
            let word = if big {
                u64::from_be_bytes(word)
            } else {
                u64::from_le_bytes(word)
            };
            let n = if signed {
                BigInt::from(word as i64)
            } else {
                BigInt::from(word)
            };
            let value = crate::bignum::value(self.scope, &n);
            self.push(value);
            self.at += size;
            count -= 1;
        }
        Ok(())
    }

    fn floats(&mut self, count: usize, size: usize, big: bool) -> Result<(), Fault> {
        room(&mut self.values, count)?;
        for _ in 0..count {
            let bytes = &self.bytes()[self.at..];
            let f = if size == 4 {
                let bytes = bytes.first_chunk().copied().unwrap_or_default();
                f64::from(if big {
                    f32::from_be_bytes(bytes)
                } else {
                    f32::from_le_bytes(bytes)
                })
            } else {
                let bytes = bytes.first_chunk().copied().unwrap_or_default();
                if big {
                    f64::from_be_bytes(bytes)
                } else {
                    f64::from_le_bytes(bytes)
                }
            };
            self.at += size;
            let value = crate::float::value(self.scope, f);
            self.push(value);
            if self.is_done() {
                break;
            }
        }
        Ok(())
    }

    /// `a`, `A` and `Z`, of `width` bytes.
    fn field(&mut self, letter: u8, width: usize, star: bool) -> Result<(), Fault> {
        let field = &self.bytes()[self.at..self.at + width];
        let (len, over) = match letter {
            b'A' => {
                let last = field.iter().rposition(|b| !matches!(b, b' ' | 0));
                (last.map_or(0, |last| last + 1), width)
            }
            b'Z' => match field.iter().position(|&b| b == 0) {
                Some(nul) if star => (nul, nul + 1),
                Some(nul) => (nul, width),
                None => (width, width),
            },
            _ => (width, width),
        };
        let class = class_handle(self.scope, Builtin::String);
        let slots = crate::heap::Payload::Slots;
        let part = self.scope.alloc(Some(class), slots, strings::SLOTS);
        let (from, encoding) = (self.at, strings::BINARY);
        strings::init_slice(self.scope, part, self.string, from, len, encoding);
        self.at += over;
        let value = self.scope.get(part);
        self.push(value);
        Ok(())
    }

    fn bits(&mut self, count: usize, star: bool, high_first: bool) -> Result<(), Fault> {
        let most = (self.end - self.at).saturating_mul(8);
        let count = if star { most } else { count.min(most) };
        let mut out = Vec::new();
        room(&mut out, count.next_multiple_of(8))?;
        let bytes = count.div_ceil(8);
        for &byte in &self.bytes()[self.at..self.at + bytes] {
            let byte = if high_first {
                byte
            } else {
                byte.reverse_bits()
            };
            out.extend_from_slice(&std::array::from_fn::<u8, 8, _>(|at| {
                b'0' + (byte >> (7 - at) & 1)
            }));
        }
        out.truncate(count);
        self.at += bytes;
        self.push_text(&out, strings::US_ASCII)
    }

    fn hex(&mut self, count: usize, star: bool, high_first: bool) -> Result<(), Fault> {
        const DIGITS: &[u8; 16] = b"0123456789abcdef";
        let most = (self.end - self.at).saturating_mul(2);
        let count = if star { most } else { count.min(most) };
        let mut out = Vec::new();
        room(&mut out, count.next_multiple_of(2))?;
        let bytes = count.div_ceil(2);
        for &byte in &self.bytes()[self.at..self.at + bytes] {
            let byte = if high_first {
                byte
            } else {
                byte.rotate_left(4)
            };
            let digit = |nibble: u8| DIGITS[usize::from(nibble)];
            out.extend_from_slice(&[digit(byte >> 4), digit(byte & 15)]);
        }
        out.truncate(count);
        self.at += bytes;
        self.push_text(&out, strings::US_ASCII)
    }

    fn code_points(&mut self, mut count: usize) -> Result<(), Fault> {
        while count > 0 && self.at < self.end && !self.is_done() {
            let (code, len) = read_code_point(&self.bytes()[self.at..])?;
            self.at += len;
            self.push(Value::fixnum_in_range(code.into()));
            count -= 1;
        }
        Ok(())
    }

    /// `w`. Bytes whose last is marked as not the last are no number.
    fn compressed(&mut self, mut count: usize) -> Result<(), Fault> {
        while count > 0 && !self.is_done() {
            let rest = &self.bytes()[self.at..];
            let Some(last) = rest.iter().position(|b| b & 0x80 == 0) else {
                self.at = self.end;
                break;
            };
            let groups = &rest[..=last];
            let value = if groups.len() <= 8 {
                let n = groups
                    .iter()
                    .fold(0, |n, group| n << 7 | i64::from(group & 0x7f));
                Value::fixnum_in_range(n)
            } else {
                let digits: Vec<u8> = groups.iter().map(|group| group & 0x7f).collect();
                let n = BigInt::from_radix_be(Sign::Plus, &digits, 128).unwrap_or_default();
                crate::bignum::value(self.scope, &n)
            };
            self.at += last + 1;
            self.push(value);
            count -= 1;
        }
        Ok(())
    }

    fn base64(&mut self, strict: bool) -> Result<(), Fault> {
        let mut out = Vec::new();
        room(&mut out, (self.end - self.at) / 4 * 3 + 3)?;
        let bytes = &self.bytes()[self.at..];
        let read = if strict {
            decode_strictly(bytes, &mut out)?
        } else {
            decode(bytes, &mut out)
        };
        self.at += read;
        self.push_text(&out, strings::BINARY)
    }

    /// `M`. From the first escape that is none, the bytes are as they are.
    fn quoted(&mut self) -> Result<(), Fault> {
        let mut out = Vec::new();
        room(&mut out, self.end - self.at)?;
        let bytes = &self.bytes()[self.at..];
        let hex = |at: usize| char::from(*bytes.get(at)?).to_digit(16);
        let mut at = 0;
        while let Some(&byte) = bytes.get(at) {
            if byte != b'=' {
                out.push(byte);
                at += 1;
                continue;
            }
            match bytes.get(at + 1..).unwrap_or(&[]) {
                [b'\n', ..] => at += 2,
                [b'\r', b'\n', ..] => at += 3,
                _ => match (hex(at + 1), hex(at + 2)) {
                    (Some(high), Some(low)) => {
                        out.push((high << 4 | low) as u8);
                        at += 3;
                    }
                    _ => break,
                },
            }
        }
        // What is left of the directive's bytes is skipped with them: CRuby
        // goes on after the bytes of an escape it has looked at.
        let looked = match bytes.get(at..) {
            Some([b'=', rest @ ..]) => 1 + usize::from(hex(at + 1).is_some() && !rest.is_empty()),
            _ => 0,
        };
        out.extend_from_slice(&bytes[at..]);
        self.at += at + looked;
        self.push_text(&out, strings::BINARY)
    }

    fn uu(&mut self) -> Result<(), Fault> {
        let most = (self.end - self.at) * 3 / 4;
        let mut out = Vec::new();
        room(&mut out, most + 3)?;
        let bytes = &self.bytes()[self.at..];
        let mut at = 0;
        let in_line = |at: usize| {
            bytes
                .get(at)
                .copied()
                .filter(|b| (b' ' + 1..b'a').contains(b))
        };
        while let Some(length) = in_line(at) {
            at += 1;
            let mut len = usize::from((length - b' ') & 0o77).min(most - out.len());
            while len > 0 {
                let mut n = 0u32;
                for _ in 0..4 {
                    let six = bytes.get(at).filter(|b| (b' '..b'a').contains(b));
                    n = n << 6 | six.map_or(0, |b| u32::from((b - b' ') & 0o77));
                    at += usize::from(six.is_some());
                }
                let took = len.min(3);
                out.extend_from_slice(&n.to_be_bytes()[1..1 + took]);
                len -= took;
            }
            // Perhaps a checksum.
            if bytes.get(at).is_some_and(|b| !matches!(b, b'\r' | b'\n')) {
                at += 1;
            }
            at += usize::from(bytes.get(at) == Some(&b'\r'));
            at += usize::from(bytes.get(at) == Some(&b'\n'));
        }
        self.at += at;
        self.push_text(&out, strings::BINARY)
    }
}

/// The character `bytes` begin with by the original UTF-8, of up to six bytes,
/// and how many it has.
fn read_code_point(bytes: &[u8]) -> Result<(u32, usize), Fault> {
    let lead = bytes[0];
    let len = match lead.leading_ones() {
        0 => return Ok((lead.into(), 1)),
        len @ 2..=6 => len as usize,
        _ => return Err(MALFORMED),
    };
    if len > bytes.len() {
        let given = bytes.len();
        return Err(Fault::Say(
            "ArgumentError",
            format!("malformed UTF-8 character (expected {len} bytes, given {given} bytes)"),
        ));
    }
    let mut code = u32::from(lead) & (0x7f >> len);
    for &byte in &bytes[1..len] {
        if byte & 0xc0 != 0x80 {
            return Err(MALFORMED);
        }
        code = code << 6 | u32::from(byte & 0x3f);
    }
    let least = [0x80, 0x800, 0x1_0000, 0x20_0000, 0x400_0000][len - 2];
    if code < least {
        return Err(Fault::Raise("ArgumentError", "redundant UTF-8 sequence"));
    }
    Ok((code, len))
}

/// What each byte is in base64, 64 and up for none.
const FROM_BASE64: [u8; 256] = {
    let mut table = [64; 256];
    let mut at = 0;
    while at < 64 {
        table[BASE64[at] as usize] = at as u8;
        at += 1;
    }
    table
};

fn six_bits(byte: u8) -> Option<u32> {
    let six = FROM_BASE64[usize::from(byte)];
    (six < 64).then_some(six.into())
}

/// Decode the groups of four that stand together, and answer how many bytes
/// those were.
fn decode_groups(bytes: &[u8], out: &mut Vec<u8>) -> usize {
    let mut read = 0;
    for group in bytes.chunks_exact(4) {
        let [a, b, c, d] = [0, 1, 2, 3].map(|at| FROM_BASE64[usize::from(group[at])]);
        if (a | b | c | d) & 64 != 0 {
            break;
        }
        let n = u32::from(a) << 18 | u32::from(b) << 12 | u32::from(c) << 6 | u32::from(d);
        let [_, x, y, z] = n.to_be_bytes();
        out.extend_from_slice(&[x, y, z]);
        read += 4;
    }
    read
}

/// `m`: bytes that are not base64 are passed over, up to a `=` in the last two
/// places of a group, where the reading stops.
fn decode(bytes: &[u8], out: &mut Vec<u8>) -> usize {
    let mut at = 0;
    loop {
        at += decode_groups(&bytes[at..], out);
        let (mut n, mut have) = (0, 0);
        while have < 4 {
            let Some(&byte) = bytes.get(at) else { break };
            if let Some(six) = six_bits(byte) {
                n = n << 6 | six;
                have += 1;
            } else if byte == b'=' && have >= 2 {
                break;
            }
            at += 1;
        }
        let [_, x, y, z] = (n << (6 * (4 - have))).to_be_bytes();
        match have {
            4 => out.extend_from_slice(&[x, y, z]),
            3 => out.extend_from_slice(&[x, y]),
            2 => out.push(x),
            _ => {}
        }
        if have < 4 {
            return at;
        }
    }
}

/// `m0`: RFC 4648 and nothing else.
fn decode_strictly(bytes: &[u8], out: &mut Vec<u8>) -> Result<usize, Fault> {
    let read = decode_groups(bytes, out);
    let six = |byte| six_bits(byte).ok_or(BAD_BASE64);
    match bytes[read..] {
        [] => Ok(read),
        [a, b, b'=', b'='] => {
            let (a, b) = (six(a)?, six(b)?);
            if b & 15 != 0 {
                return Err(BAD_BASE64);
            }
            out.push((a << 2 | b >> 4) as u8);
            Ok(read + 2)
        }
        [a, b, c, b'='] => {
            let (a, b, c) = (six(a)?, six(b)?, six(c)?);
            if c & 3 != 0 {
                return Err(BAD_BASE64);
            }
            out.extend_from_slice(&[(a << 2 | b >> 4) as u8, (b << 4 | c >> 2) as u8]);
            Ok(read + 3)
        }
        _ => Err(BAD_BASE64),
    }
}

/// What an `unpack` has come to.
pub(super) enum Unpacked {
    Done(Value),
    /// The format or the offset is Ruby's to convert.
    Ask,
    /// A letter that is no directive.
    Unknown(u8),
}

/// Unpack `string`, which has the format and the offset it needs.
fn values(
    scope: &mut HandleScope<'_>,
    string: Value,
    format: Value,
    offset: usize,
    mode: Mode,
) -> Result<Value, Fault> {
    let end = bytes_of(scope, string).len();
    let string = scope.root(string);
    scope.root(format);
    let mut unpacking = Unpacking {
        scope,
        string,
        end,
        at: offset,
        mode,
        values: Vec::new(),
        nils: 0,
    };
    let read = unpacking.run(format);
    let Unpacking {
        mut values, nils, ..
    } = unpacking;
    match mode {
        Mode::First => {
            read?;
            return Ok(values.first().copied().unwrap_or(Value::NIL));
        }
        Mode::Each => values.push(super::bool_value(read.is_err())),
        Mode::All => read?,
    }
    let size = values.len() + nils;
    if u32::try_from(size).is_err() {
        return Err(NO_MEMORY);
    }
    if nils == 0 {
        return Ok(new_array(scope, &values));
    }
    const { assert!(ARRAY_SLOTS == 2) };
    let length = index_value(size);
    let class = Builtin::Array.id();
    let array = scope.alloc_with_storage(class, &[length], &values, size as u32);
    debug_assert_eq!(array_len(scope, array), size);
    Ok(scope.get(array))
}

/// `String#__unpack__(format, offset, mode)`, where the call stands.
#[inline(never)]
pub(super) fn unpack_light(
    scope: &mut HandleScope<'_>,
    string: Value,
    format: Value,
    offset: Value,
    mode: Value,
) -> Option<Value> {
    let offset = usize::try_from(offset.as_fixnum()?).ok()?;
    if !readable(scope, format) || offset > bytes_of(scope, string).len() {
        return None;
    }
    values(&mut scope.nested(), string, format, offset, Mode::of(mode)).ok()
}

/// `String#__unpack__(format, offset, mode)`.
pub(super) fn unpack(
    scope: &mut HandleScope<'_>,
    string: Value,
    format: Value,
    offset: Value,
    mode: Value,
) -> Result<Unpacked, Error> {
    let Some(offset) = crate::bignum::read(scope, offset).and_then(|n| n.to_i64()) else {
        return Ok(Unpacked::Ask);
    };
    if !read_format(scope, format)? {
        return Ok(Unpacked::Ask);
    }
    let Ok(offset) = usize::try_from(offset) else {
        return Err(Error::raise("ArgumentError", "offset can't be negative"));
    };
    if offset > bytes_of(scope, string).len() {
        return Err(Error::raise("ArgumentError", "offset outside of string"));
    }
    match values(scope, string, format, offset, Mode::of(mode)) {
        Ok(value) => Ok(Unpacked::Done(value)),
        Err(fault) => match fault.error() {
            Ok(error) => Err(error),
            Err(letter) => Ok(Unpacked::Unknown(letter)),
        },
    }
}
