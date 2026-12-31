//! What a call site answers itself of `core/string.rb` (#131).
//!
//! The methods of that file say what a String's search, `split` and `sub`
//! are, for every argument there is. Most calls pass Strings in an encoding a
//! search goes through by its bytes, and for those the whole answer is here:
//! [`light`] gives it where the call stands, with no frame. It declines
//! anything else before it has changed a thing, and the method in
//! `core/string.rb` then answers as if it had not been asked: what has to be
//! converted, what raises or warns, a block, a Hash, a backslash in a
//! replacement, a character of several bytes that are not UTF-8.
//!
//! Nothing in here calls Ruby. The methods those bodies themselves call, on an
//! Integer, a String or an Array, are sealed ([`steps`]), and so is what they
//! ask a replacement ([`converts_as_text`]): a program that has replaced one is
//! declined everything, and sees the calls it always saw.

use super::{
    Seek, known_class_of, match_data_new, native_mask, new_array, regexp_deadline,
    regexp_match_encoding, regexp_offsets, regexp_program, string_bytes_in, string_slice,
};
use crate::bytecode::BinOp;
use crate::callcache::NativePlan;
use crate::class::{ARRAY_GUARD, Builtin, ClassId, STRING_GUARD};
use crate::heap::HandleScope;
use crate::method::{Definition, Native, StrCall};
use crate::strings;
use crate::value::{SymbolId, Value};

/// The number of the first method sealed here of each class, after the ones
/// `hash.rs` seals of it.
const FIRST_OF_INTEGER: usize = super::hash::EQL_GUARD + 1;
const FIRST_OF_STRING: usize = super::hash::FREEZE_GUARD + 1;
const FIRST_OF_ARRAY: usize = super::hash::STORE_GUARD + 1;

/// The methods the bodies in `core/string.rb` call that nothing else has
/// sealed, numbered from there in this order.
const INTEGER_STEPS: [&str; 2] = ["nil?", "<=>"];
const STRING_STEPS: [&str; 7] = [
    "<<",
    "[]",
    "empty?",
    "bytesize",
    "ascii_only?",
    "encoding",
    "force_encoding",
];
const ARRAY_STEPS: [&str; 9] = [
    "any?", "push", "pop", "last", "empty?", "size", "[]", "each", "min",
];

/// The guards of `count` methods numbered from `first`.
const fn guards(first: usize, count: usize) -> u32 {
    ((1 << count) - 1) << first
}

/// The guards of every method those bodies call: the operators, and the steps
/// above.
const OF_INTEGER: u32 = 1 << BinOp::Add as usize
    | 1 << BinOp::Sub as usize
    | 1 << BinOp::Eq as usize
    | 1 << BinOp::Lt as usize
    | 1 << BinOp::Le as usize
    | 1 << BinOp::Gt as usize
    | 1 << BinOp::Ge as usize
    | guards(FIRST_OF_INTEGER, INTEGER_STEPS.len());
const OF_STRING: u32 = 1 << BinOp::Eq as usize | guards(FIRST_OF_STRING, STRING_STEPS.len());
const OF_ARRAY: u32 = guards(FIRST_OF_ARRAY, ARRAY_STEPS.len());

/// The steps, for [`super::watch_optimised`] to seal.
pub(super) fn steps() -> impl Iterator<Item = (usize, ClassId, usize, SymbolId)> {
    let numbered = |which, class: Builtin, first, names: &'static [&'static str]| {
        names.iter().enumerate().map(move |(at, name)| {
            let name = crate::shared::symbols::intern(name);
            (which, class.id(), first + at, name)
        })
    };
    numbered(0, Builtin::Integer, FIRST_OF_INTEGER, &INTEGER_STEPS)
        .chain(numbered(
            STRING_GUARD,
            Builtin::String,
            FIRST_OF_STRING,
            &STRING_STEPS,
        ))
        .chain(numbered(
            ARRAY_GUARD,
            Builtin::Array,
            FIRST_OF_ARRAY,
            &ARRAY_STEPS,
        ))
}

/// Whether every method the bodies in `core/string.rb` call on a String, an
/// Integer or an Array is still the core library's.
fn untouched(scope: &mut HandleScope<'_>) -> bool {
    native_mask(scope, 0) & OF_INTEGER == OF_INTEGER
        && native_mask(scope, STRING_GUARD) & OF_STRING == OF_STRING
        && native_mask(scope, ARRAY_GUARD) & OF_ARRAY == OF_ARRAY
}

/// The methods of `core/string.rb` whose plain cases a call site answers. The
/// private names that file gives them are the same bodies.
pub(super) const SHORTCUTS: [(&str, StrCall); 16] = [
    ("index", StrCall::Index),
    ("rindex", StrCall::Rindex),
    ("include?", StrCall::Include),
    ("start_with?", StrCall::StartWith),
    ("end_with?", StrCall::EndWith),
    ("delete_prefix", delete(false, false)),
    ("delete_suffix", delete(true, false)),
    ("delete_prefix!", delete(false, true)),
    ("delete_suffix!", delete(true, true)),
    ("split", StrCall::Split),
    ("sub", substitution(false, false, false)),
    ("gsub", substitution(true, false, false)),
    ("sub!", substitution(false, true, false)),
    ("gsub!", substitution(true, true, false)),
    ("__quiet_sub__", substitution(false, false, true)),
    ("__quiet_gsub__", substitution(true, false, true)),
];

const fn delete(suffix: bool, bang: bool) -> StrCall {
    StrCall::Delete { suffix, bang }
}

const fn substitution(global: bool, bang: bool, quiet: bool) -> StrCall {
    StrCall::Sub {
        global,
        bang,
        quiet,
    }
}

impl StrCall {
    /// Whether a call with `argc` positional arguments may be answered where
    /// it stands.
    pub(super) fn has_light(self, argc: usize) -> bool {
        match self {
            StrCall::Index => argc == 1 || argc == 2,
            StrCall::Rindex | StrCall::Include | StrCall::Delete { .. } => argc == 1,
            StrCall::StartWith | StrCall::EndWith => argc >= 1,
            StrCall::Split => argc <= 2,
            StrCall::Sub { .. } => argc == 2,
        }
    }
}

/// The answer of `op`'s method for the String `receiver`, under
/// [`super::native_light`]'s rules: `None`, with nothing changed, sends the
/// call to the method in `core/string.rb`. A [`StrCall::Sub`] that is not
/// quiet leaves its match, or nil, as the heap's last, for the caller to put
/// where its `$~` is.
///
/// Out of line, as the light forms beside it are.
#[inline(never)]
pub(super) fn light(
    scope: &mut HandleScope<'_>,
    plan: &NativePlan,
    op: StrCall,
    receiver: Value,
    args: &[Value],
    may_allocate: bool,
) -> Option<Value> {
    if scope.classes().repr(plan.class) != Some(Builtin::String) || !untouched(scope) {
        return None;
    }
    match (op, args) {
        (StrCall::Index, &[needle]) => index(scope, receiver, needle, 0),
        (StrCall::Index, &[needle, start]) => index(scope, receiver, needle, start.as_fixnum()?),
        (StrCall::Rindex, &[needle]) => rindex(scope, receiver, needle),
        (StrCall::Include, &[needle]) => {
            let at = index(scope, receiver, needle, 0)?;
            Some(super::bool_value(at != Value::NIL))
        }
        (StrCall::StartWith, prefixes) => any(prefixes, |prefix| {
            starts_with(text(scope, receiver)?, text(scope, prefix)?)
        }),
        (StrCall::EndWith, suffixes) => any(suffixes, |suffix| {
            ends_with(text(scope, receiver)?, text(scope, suffix)?)
        }),
        (StrCall::Delete { suffix, bang }, &[affix]) => {
            delete_affix(scope, receiver, affix, suffix, bang, may_allocate)
        }
        (StrCall::Split, args) if may_allocate => split(scope, receiver, args),
        (
            StrCall::Sub {
                global,
                bang,
                quiet,
            },
            &[pattern, replacement],
        ) if may_allocate => {
            let how = How {
                global,
                bang,
                quiet,
            };
            substitute(scope, receiver, pattern, replacement, how)
        }
        _ => None,
    }
}

/// `args.any?`, over an answer that may be to decline: what comes before the
/// first yes is asked, and what comes after it is not.
fn any(args: &[Value], mut one: impl FnMut(Value) -> Option<bool>) -> Option<Value> {
    for &arg in args {
        if one(arg)? {
            return Some(Value::TRUE);
        }
    }
    Some(Value::FALSE)
}

/// A String's encoding and its live bytes, where they stand.
type Text<'a> = (u8, &'a [u8]);

/// `value` as a [`Text`], when it is a String, of a subclass or not, in an
/// encoding that is [`strings::plain`].
fn text<'s>(scope: &'s HandleScope<'_>, value: Value) -> Option<Text<'s>> {
    if !is_plain(scope, value) {
        if value.is_immediate() {
            return None;
        }
        let class = known_class_of(scope, value)?;
        if scope.classes().repr(class) != Some(Builtin::String) {
            return None;
        }
    }
    let (bytes, encoding) = strings::content_of(scope, value)?;
    strings::plain(encoding).then_some((encoding, bytes))
}

/// Whether `value` is an instance of `String` itself, with no singleton class.
pub(super) fn is_plain(scope: &HandleScope<'_>, value: Value) -> bool {
    scope.class_object_of(value) == Some(scope.class_object(Builtin::String.id()))
}

fn number(n: usize) -> Option<Value> {
    Value::fixnum(i64::try_from(n).ok()?)
}

/// Where `needle` first is in `text` from byte `from`, `Some(None)` when it is
/// not there; `None` when the two do not combine, which raises. A broken
/// needle is found nowhere.
fn find(text: Text<'_>, needle: Text<'_>, from: usize) -> Option<Option<usize>> {
    strings::compatible(text, needle)?;
    if strings::valid(needle.0, needle.1) != Some(true) {
        return Some(None);
    }
    Some(strings::find(text.1, needle.1, from))
}

fn index(scope: &HandleScope<'_>, receiver: Value, needle: Value, start: i64) -> Option<Value> {
    let text = text(scope, receiver)?;
    let needle = self::text(scope, needle)?;
    let (encoding, bytes) = text;
    let mut start = start;
    if start < 0 {
        let length = strings::char_count(encoding, bytes, 0, bytes.len())?;
        start += i64::try_from(length).ok()?;
    }
    let from = match usize::try_from(start) {
        Ok(char) if char <= bytes.len() => strings::char_byte(encoding, bytes, char)?,
        _ => None,
    };
    let Some(from) = from else {
        return Some(Value::NIL);
    };
    let Some(at) = find(text, needle, from)? else {
        return Some(Value::NIL);
    };
    let ahead = strings::char_count(encoding, bytes, from, at)?;
    Value::fixnum(start + i64::try_from(ahead).ok()?)
}

fn rindex(scope: &HandleScope<'_>, receiver: Value, needle: Value) -> Option<Value> {
    let text = text(scope, receiver)?;
    let needle = self::text(scope, needle)?;
    strings::compatible(text, needle)?;
    if strings::valid(needle.0, needle.1) != Some(true) {
        return Some(Value::NIL);
    }
    let (encoding, bytes) = text;
    match strings::rfind(bytes, needle.1, bytes.len()) {
        Some(at) => number(strings::char_count(encoding, bytes, 0, at)?),
        None => Some(Value::NIL),
    }
}

/// `start_with?` of one String: its bytes, comparable, and no character of
/// the receiver cut by where they end.
fn starts_with(text: Text<'_>, prefix: Text<'_>) -> Option<bool> {
    let (encoding, bytes) = text;
    let len = prefix.1.len();
    Some(
        bytes.starts_with(prefix.1)
            && strings::comparable((encoding, &bytes[..len]), prefix)
            && (len == 0 || strings::starts_char(encoding, bytes, len)),
    )
}

/// `end_with?` of one String, `None` when the two do not combine: that
/// raises, though the suffix could never match.
fn ends_with(text: Text<'_>, suffix: Text<'_>) -> Option<bool> {
    strings::compatible(text, suffix)?;
    let (encoding, bytes) = text;
    let len = suffix.1.len();
    Some(
        bytes.ends_with(suffix.1) && {
            let at = bytes.len() - len;
            strings::comparable((encoding, &bytes[at..]), suffix)
                && (len == 0 || strings::starts_char(encoding, bytes, at))
        },
    )
}

/// `delete_prefix`, `delete_suffix` and their bang forms.
fn delete_affix(
    scope: &mut HandleScope<'_>,
    receiver: Value,
    affix: Value,
    suffix: bool,
    bang: bool,
    may_allocate: bool,
) -> Option<Value> {
    if bang && scope.is_frozen_or_chilled_of(receiver) {
        return None;
    }
    let (size, cut, there) = {
        let text = text(scope, receiver)?;
        let affix = self::text(scope, affix)?;
        let empty = affix.1.is_empty();
        let there = if bang && empty {
            false
        } else if suffix {
            ends_with(text, affix)?
        } else {
            starts_with(text, affix)?
        };
        (text.1.len(), affix.1.len(), there)
    };
    if bang && !there {
        return Some(Value::NIL);
    }
    if !may_allocate {
        return None;
    }
    let cut = if there { cut } else { 0 };
    if bang {
        let mut nested = scope.nested();
        let string = nested.root(receiver);
        let start = if suffix { size - cut } else { 0 };
        strings::splice(&mut nested, string, start, cut, &[]);
        return Some(receiver);
    }
    let start = if suffix { 0 } else { cut };
    Some(part(scope, receiver, start, size - cut))
}

/// `len` of `source`'s bytes from `start`, as a new `String`.
fn part(scope: &mut HandleScope<'_>, source: Value, start: usize, len: usize) -> Value {
    let mut nested = scope.nested();
    let source = nested.root(source);
    string_slice(&mut nested, source, start, len)
}

/// `split`, with no block: `None` for a pattern that is not a `String`, and
/// for a `$;` in place of one.
fn split(scope: &mut HandleScope<'_>, receiver: Value, args: &[Value]) -> Option<Value> {
    let pattern = args.first().copied().unwrap_or(Value::NIL);
    let limit = match args.get(1) {
        Some(limit) => i64::from(i32::try_from(limit.as_fixnum()?).ok()?),
        None => 0,
    };
    let fields = {
        let text = text(scope, receiver)?;
        // Raises, whatever the pattern is.
        if strings::valid(text.0, text.1) != Some(true) && text.0 != strings::BINARY {
            return None;
        }
        let separator = if pattern == Value::NIL {
            let [.., field_separator] = *crate::shared::symbols::string_calls();
            if scope.global(field_separator).unwrap_or(Value::NIL) != Value::NIL {
                return None;
            }
            None
        } else {
            if !is_plain(scope, pattern) {
                return None;
            }
            let pattern = self::text(scope, pattern)?;
            if strings::valid(pattern.0, pattern.1) != Some(true) {
                return None;
            }
            strings::compatible(text, pattern)?;
            (pattern.1 != b" ").then_some(pattern.1)
        };
        fields(text, separator, limit)
    };
    let mut nested = scope.nested();
    let mut pieces = Vec::with_capacity(fields.len());
    for (start, len) in fields {
        let piece = part(&mut nested, receiver, start, len);
        // Rooted: the next one allocates.
        nested.root(piece);
        pieces.push(piece);
    }
    Some(new_array(&mut nested, &pieces))
}

/// Where each field of `text` starts and how long it is, as `core/string.rb`
/// finds them: `__split_awk__` with no `separator`, `__split_chars__` with an
/// empty one and `__split_string__` with any other.
fn fields(
    (encoding, bytes): Text<'_>,
    separator: Option<&[u8]>,
    limit: i64,
) -> Vec<(usize, usize)> {
    let size = bytes.len();
    if size == 0 {
        return Vec::new();
    }
    if limit == 1 {
        return vec![(0, size)];
    }
    // How many fields may be cut off before what is left is the last.
    let most = usize::try_from(limit)
        .ok()
        .filter(|&n| n > 0)
        .map(|n| n - 1);
    let full = |fields: &Vec<(usize, usize)>| most.is_some_and(|most| fields.len() >= most);
    let mut fields = Vec::new();
    let mut rest = 0;
    match separator {
        None => {
            let mut inside = false;
            for (at, byte) in bytes.iter().enumerate() {
                if !matches!(byte, b' ' | 0x09..=0x0d) {
                    // The last field starts after the whole run of whitespace.
                    if full(&fields) {
                        break;
                    }
                    inside = true;
                    continue;
                }
                if inside {
                    fields.push((rest, at - rest));
                    inside = false;
                }
                rest = at + 1;
            }
        }
        Some([]) => {
            while rest < size {
                let len = strings::char_len(encoding, bytes, rest).unwrap_or(1);
                fields.push((rest, len));
                rest += len;
                if full(&fields) {
                    break;
                }
            }
        }
        Some(separator) => {
            while let Some(at) = strings::find(bytes, separator, rest) {
                fields.push((rest, at - rest));
                rest = at + separator.len();
                if full(&fields) {
                    break;
                }
            }
        }
    }
    if limit != 0 || size > rest {
        fields.push((rest, size - rest));
    }
    if limit == 0 {
        while fields.last().is_some_and(|&(_, len)| len == 0) {
            fields.pop();
        }
    }
    fields
}

/// Which of `sub`'s forms a call is of.
#[derive(Clone, Copy)]
struct How {
    global: bool,
    bang: bool,
    quiet: bool,
}

/// The most matches a `gsub` is answered for where it stands. A longer walk is
/// the Ruby method's, which lets signals and other threads in between matches.
const MOST_MATCHES: usize = 255;

/// What a pattern found: where each match starts and ends, and the last one's
/// offsets as a `MatchData` keeps them.
struct Matches {
    spans: Vec<(usize, usize)>,
    offsets: Vec<Value>,
}

/// `sub`, `gsub` and their other forms, for a replacement with no backslash
/// in it.
fn substitute(
    scope: &mut HandleScope<'_>,
    receiver: Value,
    pattern: Value,
    replacement: Value,
    how: How,
) -> Option<Value> {
    if (how.bang && scope.is_frozen_or_chilled_of(receiver)) || !is_plain(scope, replacement) {
        return None;
    }
    {
        let (encoding, _) = text(scope, receiver)?;
        let (theirs, with) = text(scope, replacement)?;
        // One in another encoding may change the answer's, or raise.
        if with.contains(&b'\\') || !strings::appends_as_is(encoding, theirs, with) {
            return None;
        }
    }
    if !converts_as_text(scope) {
        return None;
    }
    let found = if is_plain(scope, pattern) {
        matches_of_text(text(scope, receiver)?, text(scope, pattern)?, how.global)?
    } else {
        matches_of_regexp(scope, receiver, pattern, how.global)?
    };
    let mut nested = scope.nested();
    let Some(found) = found else {
        if !how.quiet {
            nested.set_last_match(Value::NIL);
        }
        if how.bang {
            return Some(Value::NIL);
        }
        let (_, bytes) = text(&nested, receiver)?;
        let size = bytes.len();
        return Some(part(&mut nested, receiver, 0, size));
    };
    let (encoding, out) = {
        let (encoding, bytes) = text(&nested, receiver)?;
        let (_, with) = text(&nested, replacement)?;
        let mut out = Vec::with_capacity(bytes.len() + with.len() * found.spans.len());
        let mut copied = 0;
        for &(start, end) in &found.spans {
            out.extend_from_slice(&bytes[copied..start]);
            out.extend_from_slice(with);
            copied = end;
        }
        out.extend_from_slice(&bytes[copied..]);
        (encoding, out)
    };
    // Before the receiver changes, which a bang form's match does not show.
    if !how.quiet {
        let data = match_of(&mut nested, receiver, pattern, &found.offsets);
        nested.set_last_match(data);
    }
    if how.bang {
        let string = nested.root(receiver);
        let size = strings::bytesize(&mut nested, string);
        strings::splice(&mut nested, string, 0, size, &out);
        return Some(receiver);
    }
    Some(string_bytes_in(
        &mut nested,
        Builtin::String.id(),
        &out,
        encoding,
    ))
}

/// Whether `core/string.rb` would take a `String` for its text without
/// calling a method of the program's: `respond_to?(:to_hash, true)`, asked of
/// every replacement, is `Kernel`'s and finds neither the method nor a
/// `respond_to_missing?`.
fn converts_as_text(scope: &mut HandleScope<'_>) -> bool {
    let string = Builtin::String.id();
    let [asked, missing, to_hash, _] = *crate::shared::symbols::string_calls();
    let kernels = scope.lookup_method(string, asked).is_some_and(|method| {
        matches!(
            scope.definitions().get(method.body),
            Some(Definition::Native(Native::RespondTo))
        )
    });
    kernels
        && scope.lookup_method(string, to_hash).is_none()
        && scope
            .lookup_method(string, missing)
            .is_none_or(|method| method.owner == Builtin::Kernel.id())
}

/// The matches of a String, `Some(None)` when it has none. `None` for what a
/// Regexp made of it would raise for, for an empty one everywhere, which
/// matches between characters, and for more than [`MOST_MATCHES`], a walk that
/// has to let signals and other threads in.
fn matches_of_text(text: Text<'_>, pattern: Text<'_>, global: bool) -> Option<Option<Matches>> {
    strings::compatible(text, pattern)?;
    if strings::valid(pattern.0, pattern.1) != Some(true) || (global && pattern.1.is_empty()) {
        return None;
    }
    let (encoding, bytes) = text;
    let Some(mut at) = strings::find(bytes, pattern.1, 0) else {
        return Some(None);
    };
    if strings::valid(encoding, bytes) != Some(true) {
        return None;
    }
    let mut spans = vec![(at, at + pattern.1.len())];
    while global && let Some(next) = strings::find(bytes, pattern.1, at + pattern.1.len()) {
        if spans.len() == MOST_MATCHES {
            return None;
        }
        at = next;
        spans.push((at, at + pattern.1.len()));
    }
    let offsets = vec![number(at)?, number(at + pattern.1.len())?];
    Some(Some(Matches { spans, offsets }))
}

/// The matches of a Regexp, `Some(None)` when it has none. `None` for one with
/// a time limit, for what raises or warns, for an empty match of a `gsub`, for
/// more than [`MOST_MATCHES`], and for a search long enough to be asked whether
/// to stop: a long search or a long walk is the Ruby method's to do, which lets
/// signals and other threads in.
fn matches_of_regexp(
    scope: &mut HandleScope<'_>,
    receiver: Value,
    pattern: Value,
    global: bool,
) -> Option<Option<Matches>> {
    let regexp = scope.class_object(Builtin::Regexp.id());
    if scope.class_object_of(pattern) != Some(regexp) || scope.budget().is_some() {
        return None;
    }
    let mut nested = scope.nested();
    let program = regexp_program(&mut nested, pattern)?;
    if regexp_deadline(&mut nested, pattern).is_some() {
        return None;
    }
    let engine = regexp_match_encoding(&mut nested, pattern, receiver);
    if nested.take_pending_warning().is_some() {
        return None;
    }
    let engine = engine.ok()?;
    let (_, bytes) = text(&nested, receiver)?;
    let limits = byru_regex::Limits {
        asked: Some(&|| true),
        ..byru_regex::Limits::default()
    };
    let mut spans = Vec::new();
    let mut last = None;
    let mut from = 0;
    while let Some(caps) = Seek::From(from).run(&program, bytes, engine, limits).ok()? {
        if spans.len() == MOST_MATCHES {
            return None;
        }
        let (start, end) = caps.group(0)?;
        spans.push((start, end));
        last = Some(caps);
        if !global {
            break;
        }
        if start == end {
            return None;
        }
        from = end;
    }
    let Some(last) = last else {
        return Some(None);
    };
    let offsets = regexp_offsets(&last);
    Some(Some(Matches { spans, offsets }))
}

/// The `MatchData` of a match of `pattern` in `receiver`, whose text it keeps
/// a frozen copy of. One of a String keeps that String, and `MatchData#regexp`
/// makes the Regexp when it is asked for, as CRuby's does.
fn match_of(
    scope: &mut HandleScope<'_>,
    receiver: Value,
    pattern: Value,
    offsets: &[Value],
) -> Value {
    let mut nested = scope.nested();
    let frozen_copy = |nested: &mut HandleScope<'_>, value: Value| {
        let source = nested.root(value);
        let size = strings::bytesize(nested, source);
        let copy = string_slice(nested, source, 0, size);
        let copy = nested.root(copy);
        nested.freeze(copy);
        nested.get(copy)
    };
    let subject = frozen_copy(&mut nested, receiver);
    let regexp = if is_plain(&nested, pattern) {
        frozen_copy(&mut nested, pattern)
    } else {
        pattern
    };
    match_data_new(&mut nested, regexp, subject, offsets)
}
