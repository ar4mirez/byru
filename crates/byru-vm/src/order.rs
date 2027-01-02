//! The order of values the engine itself knows, and the sorts and extremes
//! made from it.
//!
//! [`Orders::order`] is what `<=>` answers for two Integers, Floats, Strings or
//! Symbols, for an Integer and a Float, and for two Arrays of those. Everything
//! here goes through it: the `<=>` of those classes, `Array#sort`, `sort_by`,
//! `min`, `max` and the forms of both with a count.
//!
//! Nothing in here calls Ruby or allocates an object before it has its answer,
//! so an Array cannot change under it and no element needs a handle. A value it
//! does not know, NaN, two that do not compare, or a class whose `<=>` a
//! program has replaced is declined with nil, and the Ruby method that asked
//! compares as if it had not.
//!
//! A sort or a walk that goes on for long stops where something waits for the
//! thread, a signal, or another thread's turn, and answers how far it got. Ruby
//! has that met and calls again to go on ([`sort_on`], [`extreme_on`]), since
//! a program may change anything in between.

use std::cell::Cell;
use std::cmp::Ordering;
use std::time::Instant;

use super::{
    HeapKind, array_elements_of, big_cmp_float, heap_kind, int_cmp_float, new_array, still_native,
    threads,
};
use crate::class::Builtin;
use crate::heap::HandleScope;
use crate::method::Native;
use crate::shared::symbols::{self, Names};
use crate::strings;
use crate::value::Value;

/// A value as the order reads it, borrowed from the heap.
#[derive(Clone, Copy)]
enum Key<'a> {
    Int(i64),
    Float(f64),
    /// An Integer past the fixnum range: its two's complement, least byte
    /// first and no longer than it has to be, as [`crate::bignum`] keeps it.
    Big(&'a [u8]),
    /// A String's bytes and encoding.
    Text(&'a [u8], u8),
    /// A Symbol's.
    Name(&'a [u8], u8),
    List(&'a [Value]),
}

/// The classes whose `<=>` has to be the engine's own, a bit for each.
const INTEGER: u8 = 1;
const FLOAT: u8 = 1 << 1;
const STRING: u8 = 1 << 2;
const SYMBOL: u8 = 1 << 3;
const ARRAY: u8 = 1 << 4;
/// Beside [`INTEGER`], for one past the fixnum range.
const BIG: u8 = 1 << 5;

/// What reads and compares values: the heap they are in, the symbols' names
/// when one may be needed, and the classes read so far.
struct Orders<'a, 'h> {
    scope: &'a HandleScope<'h>,
    names: Option<Names<'a>>,
    seen: Cell<u8>,
}

impl<'a> Orders<'a, '_> {
    /// `value` as a key, unless it is one only Ruby can compare. A String or
    /// an Array of a subclass, or with a singleton class, is one of those.
    #[inline]
    fn key(&self, value: Value) -> Option<Key<'a>> {
        if let Some(key) = self.scalar(value) {
            return Some(key);
        }
        let class = self.scope.class_object_of(value)?;
        if class != self.scope.class_object(Builtin::Array.id()) {
            return None;
        }
        self.saw(ARRAY);
        array_elements_of(self.scope, value).map(Key::List)
    }

    /// [`Orders::key`] for anything but an Array, which is as deep as it looks
    /// into one: an Array in an Array is left to Ruby, which knows what to do
    /// when it is the same one.
    #[inline]
    fn scalar(&self, value: Value) -> Option<Key<'a>> {
        if let Some(n) = value.as_fixnum() {
            self.saw(INTEGER);
            return Some(Key::Int(n));
        }
        if let Some(f) = value.as_flonum() {
            self.saw(FLOAT);
            return Some(Key::Float(f));
        }
        if let Some(id) = value.as_symbol() {
            self.saw(SYMBOL);
            let (bytes, encoding) = self.names?.name(id);
            return Some(Key::Name(bytes, encoding));
        }
        let scope = self.scope;
        let class = scope.class_object_of(value)?;
        if class == scope.class_object(Builtin::String.id()) {
            self.saw(STRING);
            let (bytes, encoding) = strings::content_of(scope, value)?;
            return Some(Key::Text(bytes, encoding));
        }
        if class == scope.class_object(Builtin::Float.id()) {
            self.saw(FLOAT);
            let bytes = scope.bytes_of(value)?.try_into().ok()?;
            return Some(Key::Float(f64::from_le_bytes(bytes)));
        }
        if class == scope.class_object(Builtin::Integer.id()) {
            self.saw(INTEGER | BIG);
            return scope.bytes_of(value).map(Key::Big);
        }
        None
    }

    #[inline]
    fn saw(&self, class: u8) {
        self.seen.set(self.seen.get() | class);
    }

    /// Whether CRuby calls a `<=>` to compare values like those read so far,
    /// and so meets what waits for the thread in between.
    fn listens(&self) -> bool {
        let seen = self.seen.get();
        seen & (SYMBOL | ARRAY | BIG) != 0 || seen & (INTEGER | FLOAT) == INTEGER | FLOAT
    }

    /// What `a <=> b` is, or `None` where that is nil or Ruby's to say.
    #[inline]
    fn order(&self, a: Key<'a>, b: Key<'a>) -> Option<Ordering> {
        let (Key::List(a), Key::List(b)) = (a, b) else {
            return scalar_order(a, b);
        };
        for (&a, &b) in a.iter().zip(b) {
            match scalar_order(self.scalar(a)?, self.scalar(b)?)? {
                Ordering::Equal => {}
                decided => return Some(decided),
            }
        }
        Some(a.len().cmp(&b.len()))
    }
}

#[inline]
fn scalar_order(a: Key<'_>, b: Key<'_>) -> Option<Ordering> {
    Some(match (a, b) {
        (Key::Int(a), Key::Int(b)) => a.cmp(&b),
        (Key::Float(a), Key::Float(b)) => return a.partial_cmp(&b),
        (Key::Int(a), Key::Float(b)) => return int_cmp_float(a, b),
        (Key::Float(a), Key::Int(b)) => return int_cmp_float(b, a).map(Ordering::reverse),
        (Key::Big(a), Key::Big(b)) => big_order(a, b),
        // Past the fixnum range, its sign says which side of every fixnum.
        (Key::Big(a), Key::Int(_)) => sign_order(a),
        (Key::Int(_), Key::Big(b)) => sign_order(b).reverse(),
        (Key::Big(a), Key::Float(b)) => return big_float_order(a, b),
        (Key::Float(a), Key::Big(b)) => return big_float_order(b, a).map(Ordering::reverse),
        (Key::Text(a, a_in), Key::Text(b, b_in)) | (Key::Name(a, a_in), Key::Name(b, b_in)) => {
            text_order((a_in, a), (b_in, b))
        }
        _ => return None,
    })
}

fn negative(big: &[u8]) -> bool {
    big.last().is_some_and(|&top| top & 0x80 != 0)
}

/// A large Integer against zero, or any fixnum.
fn sign_order(big: &[u8]) -> Ordering {
    if negative(big) {
        Ordering::Less
    } else {
        Ordering::Greater
    }
}

fn big_order(a: &[u8], b: &[u8]) -> Ordering {
    let below = negative(a);
    if below != negative(b) {
        return sign_order(a);
    }
    // Neither is longer than it has to be, so the longer is further from zero;
    // at one length two's complement orders as the bytes do, from the top.
    let longer = a.len().cmp(&b.len());
    let longer = if below { longer.reverse() } else { longer };
    longer.then_with(|| a.iter().rev().cmp(b.iter().rev()))
}

fn big_float_order(a: &[u8], b: f64) -> Option<Ordering> {
    big_cmp_float(&num_bigint::BigInt::from_signed_bytes_le(a), b)
}

/// CRuby's `rb_str_cmp`, of an encoding and bytes each: by the bytes, without
/// decoding, and where those are equal in two encodings that cannot be
/// compared, by the encodings' numbers.
pub(super) fn text_order(a: (u8, &[u8]), b: (u8, &[u8])) -> Ordering {
    a.1.cmp(b.1).then_with(|| {
        if strings::comparable(a, b) {
            Ordering::Equal
        } else {
            a.0.cmp(&b.0)
        }
    })
}

/// What a sort needs of its keys beyond each pair having an order: that the
/// pairs agree with each other. One kind throughout, and for Arrays one kind
/// in each place.
#[derive(Clone)]
enum Kind {
    Number,
    Text(u8),
    Name,
    List(Vec<Kind>),
}

impl Kind {
    /// The kind of a first key, or `None` for a NaN or what is in no order.
    fn of(orders: &Orders<'_, '_>, key: Key<'_>) -> Option<Kind> {
        Some(match key {
            Key::Float(f) if f.is_nan() => return None,
            Key::Int(_) | Key::Float(_) | Key::Big(_) => Kind::Number,
            Key::Text(_, encoding) => Kind::Text(encoding),
            Key::Name(..) => Kind::Name,
            Key::List(items) => Kind::List(
                items
                    .iter()
                    .map(|&item| Kind::of(orders, orders.scalar(item)?))
                    .collect::<Option<_>>()?,
            ),
        })
    }

    /// How many elements to sort at once: fewer of Arrays that are long, since
    /// comparing two of them may look at every place.
    fn piece(&self) -> usize {
        match self {
            Kind::List(places) => (PIECE / places.len().max(2)).max(64),
            _ => PIECE,
        }
    }

    /// Whether `key` can be sorted among the keys before it.
    #[inline]
    fn admits(&mut self, orders: &Orders<'_, '_>, key: Key<'_>) -> bool {
        match (self, key) {
            (Kind::Number, Key::Float(f)) => !f.is_nan(),
            (Kind::Number, Key::Int(_) | Key::Big(_)) | (Kind::Name, Key::Name(..)) => true,
            // Equal bytes in two encodings are in an order that holds for
            // three only where all of them hold ASCII as ASCII.
            (Kind::Text(first), Key::Text(_, encoding)) => {
                *first == encoding
                    || (strings::ascii_compatible(*first) && strings::ascii_compatible(encoding))
            }
            (Kind::List(places), Key::List(items)) => {
                items.iter().enumerate().all(|(at, &item)| {
                    let Some(key) = orders.scalar(item) else {
                        return false;
                    };
                    match places.get_mut(at) {
                        Some(place) => place.admits(orders, key),
                        None => Kind::of(orders, key)
                            .map(|kind| places.push(kind))
                            .is_some(),
                    }
                })
            }
            _ => false,
        }
    }
}

/// `f` of the order of values like `first`. The symbols' names are borrowed,
/// under their table's lock, only when that is a Symbol or can hold one.
///
/// ponytail: another Ractor that makes a new Symbol waits until a sort of
/// Symbols or Arrays is done, a second or so for a million. If one ever waits
/// too long, copy the names out first.
fn reading<R>(scope: &HandleScope<'_>, first: Value, f: impl FnOnce(&Orders<'_, '_>) -> R) -> R {
    let ask = |names: Option<Names<'_>>| {
        f(&Orders {
            scope,
            names,
            seen: Cell::new(0),
        })
    };
    if first.as_symbol().is_some()
        || scope.class_object_of(first) == Some(scope.class_object(Builtin::Array.id()))
    {
        symbols::with_names(|names| ask(Some(names)))
    } else {
        ask(None)
    }
}

/// `answer` of the order over the elements of `array`, if every class it read
/// still has the engine's `<=>`.
fn ordered<R>(
    scope: &mut HandleScope<'_>,
    array: Value,
    answer: impl FnOnce(&Orders<'_, '_>, &[Value]) -> Option<R>,
) -> Option<R> {
    if heap_kind(scope, array) != Some(HeapKind::Array) {
        return None;
    }
    let (found, seen) = {
        let scope = &*scope;
        let elements = array_elements_of(scope, array)?;
        let first = elements.first().copied().unwrap_or(Value::NIL);
        reading(scope, first, |orders| {
            (answer(orders, elements), orders.seen.get())
        })
    };
    found.filter(|_| untouched(scope, seen))
}

/// Whether the `<=>` of every class in `seen` is the engine's own.
fn untouched(scope: &mut HandleScope<'_>, seen: u8) -> bool {
    [
        (INTEGER, Builtin::Integer, Native::NumCompare),
        (FLOAT, Builtin::Float, Native::NumCompare),
        (STRING, Builtin::String, Native::StringCompare),
        (SYMBOL, Builtin::Symbol, Native::SymbolCompare),
        (ARRAY, Builtin::Array, Native::ArrayCompare),
    ]
    .into_iter()
    .all(|(class, builtin, native)| {
        seen & class == 0 || still_native(scope, builtin, symbols::compare(), native)
    })
}

/// How many elements are sorted at once, without a look at whether something
/// waits for the running thread: some 10 to 20 ms. Fewer under miri, as of
/// [`RUN`], where a test that sorts a few times as many would take an hour.
const PIECE: usize = if cfg!(miri) { 256 } else { 65536 };

/// How many are merged, or looked at once each, between two such looks; and
/// how many in order already are a run to merge.
const RUN: usize = if cfg!(miri) { 16 } else { 4096 };

/// Whether a sort or a walk should stop for now.
///
/// CRuby looks between two comparisons, but not where it compares without a
/// call: small Integers, Floats or Strings alone. Those never ask here either.
struct Turn {
    /// Since when the thread has kept others from running.
    since: Instant,
    /// How long to go on first: what was stopped once reads its keys again,
    /// and has to get further than that however often it is asked to stop.
    until: Option<Instant>,
}

impl Turn {
    fn new(scope: &HandleScope<'_>) -> Turn {
        Turn {
            since: threads::running_since(scope),
            until: None,
        }
    }

    /// Go on for twice as long as it took to get here from `began`.
    fn after(&mut self, began: Instant) {
        self.until = Some(Instant::now() + began.elapsed() * 2);
    }

    fn is_over(&self, scope: &HandleScope<'_>) -> bool {
        threads::wanted(scope, self.since) && self.until.is_none_or(|until| Instant::now() >= until)
    }
}

/// How far a sort got.
enum Sorted {
    /// The elements in order.
    Whole(Vec<Value>),
    /// Stopped: where in the elements each one comes from, and how they are.
    Part(Box<(Vec<usize>, Parts)>),
}

/// [`Native::SortPlain`]: a new Array of `array`'s elements in the order of
/// `keys`, one for each, or in their own; nil when that is Ruby's to find.
///
/// Stable: elements of equal keys stay in the order they were, as the merge
/// sort in `core/enumerable.rb` keeps them.
///
/// `Err` is a sort that stopped because something waits for the thread: what
/// [`sort_on`] goes on from. `array` is as it was.
pub(super) fn sort(
    scope: &mut HandleScope<'_>,
    array: Value,
    keys: Option<Value>,
) -> Result<Value, Value> {
    match sorted(scope, array, keys, None) {
        None => Ok(Value::NIL),
        Some(Sorted::Whole(sorted)) => Ok(new_array(scope, &sorted)),
        Some(Sorted::Part(stopped)) => Err(part(scope, array, keys, &stopped)),
    }
}

/// [`Native::SortOn`]: goes on with the sort that left `state`, an Array of
/// the elements, their keys or nil, and the ends of its [`Parts`]. Answers another
/// of those where it stopped again, an Array of the sorted Array alone at the
/// end, and one of the elements and the keys when the rest is Ruby's: a key or
/// a `<=>` is not what it was.
pub(super) fn sort_on(scope: &mut HandleScope<'_>, state: Value) -> Value {
    let Some(&[array, keys, ends]) = array_elements_of(scope, state) else {
        return Value::NIL;
    };
    let count = array_elements_of(scope, array).map_or(0, <[Value]>::len);
    let ends = array_elements_of(scope, ends).unwrap_or_default();
    let mut parts = Parts::from_ends(ends, count).unwrap_or_default();
    let by = (keys != Value::NIL).then_some(keys);
    match sorted(scope, array, by, Some(&mut parts)) {
        None => new_array(scope, &[array, keys]),
        Some(Sorted::Whole(sorted)) => {
            let sorted = new_array(scope, &sorted);
            scope.root(sorted);
            new_array(scope, &[sorted])
        }
        Some(Sorted::Part(stopped)) => part(scope, array, by, &stopped),
    }
}

/// What [`sort_on`] goes on from.
#[cold]
fn part(
    scope: &mut HandleScope<'_>,
    array: Value,
    keys: Option<Value>,
    (places, parts): &(Vec<usize>, Parts),
) -> Value {
    let mut moved = |array: Value| {
        let values: Vec<Value> = array_elements_of(scope, array)
            .map(|values| places.iter().map(|&place| values[place]).collect())
            .unwrap_or_default();
        let moved = new_array(scope, &values);
        scope.root(moved);
        moved
    };
    let array = moved(array);
    let keys = keys.map_or(Value::NIL, moved);
    let ends = new_array(scope, &parts.ends());
    scope.root(ends);
    new_array(scope, &[array, keys, ends])
}

/// `array` in the order of `keys`, or its own, going on from `parts` if it was
/// stopped; `None` when that is Ruby's to find.
fn sorted(
    scope: &mut HandleScope<'_>,
    array: Value,
    keys: Option<Value>,
    parts: Option<&mut Parts>,
) -> Option<Sorted> {
    ordered(scope, keys.unwrap_or(array), |orders, keys| {
        let carried =
            array_elements_of(orders.scope, array).filter(|carried| carried.len() == keys.len())?;
        if keys.len() < 2 {
            return Some(Sorted::Whole(carried.to_vec()));
        }
        if let Some(words) = words(orders, keys) {
            let mut pairs: Vec<(i64, Value)> =
                words.into_iter().zip(carried.iter().copied()).collect();
            pairs.sort_by_key(|pair| pair.0);
            return Some(Sorted::Whole(
                pairs.into_iter().map(|(_, value)| value).collect(),
            ));
        }
        let began = parts.is_some().then(Instant::now);
        let first = orders.key(keys[0])?;
        let mut kind = Kind::of(orders, first)?;
        let mut pairs = Vec::with_capacity(keys.len());
        pairs.push((first, 0));
        for (place, &key) in keys.iter().enumerate().skip(1) {
            let key = orders.key(key)?;
            if !kind.admits(orders, key) {
                return None;
            }
            pairs.push((key, place));
        }
        let order = |a: &(Key<'_>, usize), b: &(Key<'_>, usize)| {
            orders.order(a.0, b.0).unwrap_or(Ordering::Equal)
        };
        if let Kind::Text(_) = kind
            && pairs.len() > SOME
        {
            let order = sort_texts(&pairs).into_iter();
            return Some(Sorted::Whole(
                order.map(|(_, place)| carried[place]).collect(),
            ));
        }
        let piece = kind.piece();
        if pairs.len() <= piece {
            pairs.sort_by(order);
            return Some(Sorted::Whole(
                pairs.into_iter().map(|(_, place)| carried[place]).collect(),
            ));
        }
        let mut turn = Turn::new(orders.scope);
        if let Some(began) = began {
            turn.after(began);
        }
        let mut parts = parts.map(std::mem::take).unwrap_or_default();
        let whole = sort_parts(&mut pairs, &mut parts, piece, order, || {
            turn.is_over(orders.scope)
        });
        Some(if whole {
            Sorted::Whole(pairs.into_iter().map(|(_, place)| carried[place]).collect())
        } else {
            let places = pairs.into_iter().map(|(_, place)| place).collect();
            Sorted::Part(Box::new((places, parts)))
        })
    })
}

/// Where a sort that can stop has got to: its elements as neighbouring parts.
#[derive(Default)]
struct Parts {
    /// The ends of the first ones, each in order.
    done: Vec<usize>,
    /// The ends of those after them, the nearest last, and whether each is in
    /// order. They are what one part was split into: all of one comes before
    /// all of the next. What follows them has not been looked at.
    todo: Vec<(usize, bool)>,
}

impl Parts {
    /// As Ruby keeps them: the ends, negative for a part in no order.
    fn ends(&self) -> Vec<Value> {
        let end = |&end: &usize| i64::try_from(end).expect("an index fits an i64");
        let todo = self.todo.iter().rev();
        let todo = todo.map(|(at, done)| if *done { end(at) } else { -end(at) });
        self.done
            .iter()
            .map(end)
            .chain(todo)
            .map(|end| Value::fixnum(end).expect("an index fits a fixnum"))
            .collect()
    }

    /// None where these are not `ends` of parts of `count` elements.
    fn from_ends(ends: &[Value], count: usize) -> Option<Parts> {
        let mut parts = Parts::default();
        let mut before = 0;
        for end in ends {
            let end = end.as_fixnum()?;
            let at = usize::try_from(end.unsigned_abs()).ok()?;
            if at <= before || at > count {
                return None;
            }
            before = at;
            if parts.todo.is_empty() && end > 0 {
                parts.done.push(at);
            } else {
                parts.todo.push((at, end > 0));
            }
        }
        parts.todo.reverse();
        Some(parts)
    }
}

/// Sort `items`, which are as `parts` says, unless `stop` says to leave it for
/// now: then `parts` says how they are. Equal ones stay in the order they were
/// throughout.
///
/// A quicksort down to `piece`, and a merge of the runs there were. It
/// splits because that compares many elements with one: a merge waits for each
/// comparison to know the next, and for the memory both are in.
///
/// ponytail: it does not stop while it goes once over a part, which takes 30
/// ms for a million Symbols.
#[inline(never)]
fn sort_parts<T: Copy>(
    items: &mut [T],
    parts: &mut Parts,
    piece: usize,
    order: impl Fn(&T, &T) -> Ordering,
    mut stop: impl FnMut() -> bool,
) -> bool {
    let mut spare = Vec::new();
    loop {
        let Parts { done, todo } = parts;
        let end = done.last().copied().unwrap_or(0);
        if let [.., middle, _] = done[..] {
            let start = done.len().checked_sub(3).map_or(0, |at| done[at]);
            if order(&items[middle - 1], &items[middle]) != Ordering::Greater {
                done.truncate(done.len() - 2);
                done.push(end);
                continue;
            }
            let last = end == items.len();
            if todo.is_empty() && (last || end - middle >= middle - start) {
                done.truncate(done.len() - 2);
                let run = &mut items[start..end];
                if let Some((merged, rest)) =
                    merge(run, middle - start, &mut spare, &order, &mut stop)
                {
                    done.extend([start + merged, start + rest, end]);
                    return false;
                }
                done.push(end);
                continue;
            }
        }
        if let Some((to, in_order)) = todo.pop() {
            let part = &mut items[end..to];
            if in_order || part.len() <= piece {
                if !in_order {
                    part.sort_by(&order);
                }
                done.push(to);
            } else {
                let (less, equal) = split(part, &mut spare, &order);
                let more = part.len() - less - equal;
                if less.max(more) > part.len() / 8 * 7 {
                    // Badly split: pieces are merged, so that it cannot be so
                    // each time.
                    todo.push((to, false));
                    let pieces = (end + piece..to).step_by(piece).rev();
                    todo.extend(pieces.map(|at| (at, false)));
                } else {
                    let ends = [
                        (more, to, false),
                        (equal, end + less + equal, true),
                        (less, end + less, false),
                    ];
                    let some = ends.iter().filter(|(count, ..)| *count > 0);
                    todo.extend(some.map(|&(_, at, in_order)| (at, in_order)));
                }
            }
        } else if end == items.len() {
            return true;
        } else {
            match next_part(&mut items[end..], &order) {
                (count, true) => done.push(end + count),
                (count, false) => todo.push((end + count, false)),
            }
        }
        if stop() {
            return false;
        }
    }
}

/// The length of the first part of `items`, and whether it is in order: a run
/// worth merging, turned round where it falls, or what comes before one.
fn next_part<T>(items: &mut [T], order: impl Fn(&T, &T) -> Ordering) -> (usize, bool) {
    let mut at = 0;
    while at < items.len() {
        let rest = &mut items[at..];
        let falling = |pair: &[T]| order(&pair[0], &pair[1]) == Ordering::Greater;
        let falls = rest.windows(2).next().is_some_and(falling);
        let run = rest.windows(2).take_while(|pair| falling(pair) == falls);
        let run = run.count() + 1;
        if run >= RUN {
            if at > 0 {
                break;
            }
            if falls {
                rest[..run].reverse();
            }
            return (run, true);
        }
        at += run.max(RUN).min(rest.len());
    }
    (at, false)
}

/// Put those of `items` less than one of them first and, where many are equal to
/// it, those next, each kind in the order it was: how many there are of both.
fn split<T: Copy>(
    items: &mut [T],
    spare: &mut Vec<T>,
    order: impl Fn(&T, &T) -> Ordering,
) -> (usize, usize) {
    const TRIED: usize = 63;
    let count = items.len();
    let mut tried: [T; TRIED] = std::array::from_fn(|at| items[count / TRIED * at]);
    tried.sort_by(&order);
    let pivot = tried[TRIED / 2];
    spare.clear();
    spare.reserve(count);
    // Each is written to both places it may belong, and counted in one: no
    // branch depends on a comparison nothing could foretell.
    let (mut less, mut equal) = (0, 0);
    for at in 0..count {
        let item = items[at];
        let order = order(&item, &pivot);
        items[less] = item;
        spare.truncate(at - less);
        spare.push(item);
        less += usize::from(order == Ordering::Less);
        equal += usize::from(order == Ordering::Equal);
    }
    let rest = count - less;
    if equal == 1 || equal < rest / 8 {
        // Too few to look for: they are with those greater.
        items[less..].copy_from_slice(&spare[..rest]);
        return (less, 0);
    }
    let (mut same, mut more) = (less, less + equal);
    for item in &spare[..rest] {
        let to = match order(item, &pivot) {
            Ordering::Equal => &mut same,
            _ => &mut more,
        };
        items[*to] = *item;
        *to += 1;
    }
    (less, equal)
}

/// Merge the two runs of `items`, the second from `middle` on. Where `stop`
/// ends it, answers where the merged ones end and where what is left of the
/// first run does; the rest of the second follows.
fn merge<T: Copy>(
    items: &mut [T],
    middle: usize,
    spare: &mut Vec<T>,
    order: impl Fn(&T, &T) -> Ordering,
    mut stop: impl FnMut() -> bool,
) -> Option<(usize, usize)> {
    if order(&items[0], &items[items.len() - 1]) == Ordering::Greater {
        items.rotate_left(middle);
        return None;
    }
    spare.clear();
    spare.extend_from_slice(&items[..middle]);
    let (mut left, mut right, mut at) = (0, middle, 0);
    while left < middle && right < items.len() {
        if order(&spare[left], &items[right]) == Ordering::Greater {
            items[at] = items[right];
            right += 1;
        } else {
            items[at] = spare[left];
            left += 1;
        }
        at += 1;
        if at % RUN == 0 && left < middle && right < items.len() && stop() {
            items[at..right].copy_from_slice(&spare[left..]);
            return Some((at, right));
        }
    }
    items[at..right].copy_from_slice(&spare[left..]);
    None
}

/// The places of `texts`, which are all Strings, in order.
///
/// A String's bytes are anywhere in the heap, so reading two for each
/// comparison is most of what sorting many costs. The eight bytes after those
/// all of them start with, as one number, decide nearly every one.
#[inline(never)]
fn sort_texts(texts: &[(Key<'_>, usize)]) -> Vec<(u64, usize)> {
    let mut order: Vec<(u64, usize)> = (0..texts.len()).map(|place| (0, place)).collect();
    // Some already in order, or in reverse, are read only the once.
    let falling = |pair: &[(Key<'_>, usize)]| whole(pair[0].0, pair[1].0) == Ordering::Greater;
    let falls = falling(texts);
    if texts.windows(2).all(|pair| falling(pair) == falls) {
        if falls {
            order.reverse();
        }
    } else {
        sort_from(texts, &mut order, 0, 0);
    }
    order
}

/// More Strings than this are sorted by their first bytes.
const SOME: usize = 8;

/// Strings fewer than this are compared whole when their first eight bytes
/// are equal, and so are more once this many times eight did not tell them
/// apart.
const FEW: usize = 20;

/// The encoding and the bytes of a String's key.
#[inline]
fn text<'a>(key: Key<'a>) -> (u8, &'a [u8]) {
    match key {
        Key::Text(bytes, encoding) => (encoding, bytes),
        _ => (0, &[]),
    }
}

fn whole(a: Key<'_>, b: Key<'_>) -> Ordering {
    text_order(text(a), text(b))
}

/// Sort `group`, places in `texts` whose bytes before `from` are equal.
fn sort_from(texts: &[(Key<'_>, usize)], group: &mut [(u64, usize)], from: usize, depth: usize) {
    let whole = |a: &(u64, usize), b: &(u64, usize)| whole(texts[a.1].0, texts[b.1].0);
    if depth == FEW {
        group.sort_by(whole);
        return;
    }
    let (encoding, first) = text(texts[group[0].1].0);
    let first = &first[from..];
    let mut shared = first.len();
    let mut alike = true;
    for &(_, place) in &group[1..] {
        let (its, bytes) = text(texts[place].0);
        let bytes = &bytes[from..];
        alike &= its == encoding && bytes.len() == first.len();
        if bytes.get(..shared) != Some(&first[..shared]) {
            shared = first.iter().zip(bytes).take_while(|(a, b)| a == b).count();
            alike = false;
        }
        if shared == 0 {
            break;
        }
    }
    if alike && shared == first.len() && shared > 0 {
        return;
    }
    let from = from + shared;
    for (head, place) in &mut *group {
        *head = head_of(&text(texts[*place].0).1[from..]);
    }
    if group.len() <= FEW {
        group.sort_by(|a, b| a.0.cmp(&b.0).then_with(|| whole(a, b)));
        return;
    }
    group.sort_by_key(|&(head, _)| head);
    for equal in group.chunk_by_mut(|a, b| a.0 == b.0) {
        if equal.len() == 1 {
            continue;
        }
        if equal.len() <= FEW {
            equal.sort_by(whole);
        } else if equal[0].0 & 0xff != 0 {
            sort_from(texts, equal, from + 8, depth + 1);
        } else {
            // With a zero last, some may have ended: those are what the longer
            // ones start with, so the shorter is the lesser.
            for (head, place) in &mut *equal {
                *head = (text(texts[*place].0).1.len() - from).min(9) as u64;
            }
            equal.sort_by_key(|&(length, _)| length);
            for equal in equal.chunk_by_mut(|a, b| a.0 == b.0) {
                let encoding = |&(_, place): &(u64, usize)| text(texts[place].0).0;
                if equal[0].0 == 9 {
                    sort_from(texts, equal, from + 8, depth + 1);
                } else if equal
                    .iter()
                    .any(|item| encoding(item) != encoding(&equal[0]))
                {
                    equal.sort_by(whole);
                }
            }
        }
    }
}

/// The first eight bytes as a number that orders as they do, zeros standing
/// for those a shorter one lacks.
#[inline]
fn head_of(bytes: &[u8]) -> u64 {
    if let Some(head) = bytes.first_chunk() {
        return u64::from_be_bytes(*head);
    }
    let mut head = [0; 8];
    head[..bytes.len()].copy_from_slice(bytes);
    u64::from_be_bytes(head)
}

/// `keys` as integers in the same order, when they are all fixnums or all
/// Floats and none is NaN: a Float's bits order as the number does once a
/// negative one's are turned over, and the two zeros are one.
fn words(orders: &Orders<'_, '_>, keys: &[Value]) -> Option<Vec<i64>> {
    if keys[0].as_fixnum().is_some() {
        orders.saw(INTEGER);
        return keys.iter().map(|key| key.as_fixnum()).collect();
    }
    keys.iter()
        .map(|&key| match orders.scalar(key)? {
            Key::Float(f) if !f.is_nan() => {
                let bits = (f + 0.0).to_bits() as i64;
                Some(if bits < 0 { bits ^ i64::MAX } else { bits })
            }
            _ => None,
        })
        .collect()
}

/// What `Array#min` or `max` came to.
pub(super) enum Extreme {
    Found(Value),
    /// Stopped, or with more to put in order than can be without stopping:
    /// what `Array#__extreme_on__` goes on from.
    Part(Value),
    /// Ruby's to find.
    Declined,
}

/// How far a walk for the extremes of an Array got.
enum Walked {
    /// All the way: the one, or those there are in order.
    One(Value),
    Many(Vec<Value>),
    /// All the way, but these are in no order.
    Unordered(Vec<Value>),
    /// To an index, with the one to beat, and with a count those still held.
    To(Box<(usize, Value, Option<Vec<Value>>)>),
}

/// [`Native::ArrayMin`], or `ArrayMax` when `most`: what the method answers for
/// `args`.
pub(super) fn array_extreme(
    scope: &mut HandleScope<'_>,
    array: Value,
    most: bool,
    args: &[Value],
) -> Extreme {
    let (count, walked) = match args {
        [] => (None, extreme(scope, array, most, None)),
        [count] if *count == Value::NIL => (None, extreme(scope, array, most, None)),
        &[count] => {
            // Ruby refuses a negative count, and one there is no room for.
            let Some(room) = count.as_fixnum().and_then(|n| u32::try_from(n).ok()) else {
                return Extreme::Declined;
            };
            let walked = extremes(scope, array, most, room as usize, None);
            (Some(count), walked)
        }
        _ => return Extreme::Declined,
    };
    match walked {
        None => Extreme::Declined,
        Some(Walked::One(found)) => Extreme::Found(found),
        Some(Walked::Many(found)) => Extreme::Found(new_array(scope, &found)),
        Some(walked) => Extreme::Part(walk_part(scope, count, walked)),
    }
}

/// [`Native::ExtremeOn`]: goes on over `array`, as it is now, from `state`,
/// what a walk left: the next index and the best so far, or the index, the
/// count, the limit and those held. Answers another of those where it stopped
/// again, three values, of which those held are the first, when they are still
/// to be put in order, an Array of the answer alone at the end, and nil when
/// it is Ruby's to find.
pub(super) fn extreme_on(
    scope: &mut HandleScope<'_>,
    array: Value,
    most: bool,
    state: Value,
) -> Value {
    let index = |value: Value| value.as_fixnum().and_then(|n| usize::try_from(n).ok());
    let (count, walked) = match array_elements_of(scope, state) {
        Some(&[at, best]) => {
            let from = index(at).map(|at| (at, best));
            (None, extreme(scope, array, most, from))
        }
        Some(&[at, count, limit, held]) => {
            let from = index(at).map(|at| (at, limit, held));
            let room = index(count).unwrap_or(0);
            (Some(count), extremes(scope, array, most, room, from))
        }
        _ => return Value::NIL,
    };
    match walked {
        None => Value::NIL,
        Some(walked) => walk_part(scope, count, walked),
    }
}

/// `walked` as [`extreme_on`] answers it.
#[cold]
fn walk_part(scope: &mut HandleScope<'_>, count: Option<Value>, walked: Walked) -> Value {
    let mut array = |values: &[Value]| {
        let made = new_array(scope, values);
        scope.root(made);
        made
    };
    match walked {
        Walked::One(found) => array(&[found]),
        Walked::Many(found) => {
            let found = array(&found);
            array(&[found])
        }
        Walked::Unordered(held) => {
            let held = array(&held);
            array(&[held, Value::NIL, Value::NIL])
        }
        Walked::To(stopped) => {
            let (at, best, held) = *stopped;
            let at = i64::try_from(at)
                .ok()
                .and_then(Value::fixnum)
                .expect("an index fits a fixnum");
            match held {
                None => array(&[at, best]),
                Some(held) => {
                    let held = array(&held);
                    array(&[at, count.unwrap_or(Value::NIL), best, held])
                }
            }
        }
    }
}

/// The least element of `array`, or the greatest when `most`, and the first of
/// them where several are equal; nil where there is none. `from` is the index
/// to go on at and the best of those before it.
fn extreme(
    scope: &mut HandleScope<'_>,
    array: Value,
    most: bool,
    from: Option<(usize, Value)>,
) -> Option<Walked> {
    let beaten = if most {
        Ordering::Less
    } else {
        Ordering::Greater
    };
    ordered(scope, array, |orders, elements| {
        let (mut at, mut best) = match (from, elements.first()) {
            (Some(from), _) => from,
            (None, Some(&first)) => (1, first),
            (None, None) => return Some(Walked::One(Value::NIL)),
        };
        if at >= elements.len() {
            return Some(Walked::One(best));
        }
        let mut held = orders.key(best)?;
        let mut turn = None;
        loop {
            let end = elements.len().min(at + RUN);
            for &element in &elements[at..end] {
                // A run of fixnums needs no more than this.
                if let (Key::Int(a), Some(b)) = (held, element.as_fixnum()) {
                    if a.cmp(&b) == beaten {
                        best = element;
                        held = Key::Int(b);
                    }
                    continue;
                }
                let key = orders.key(element)?;
                if orders.order(held, key)? == beaten {
                    best = element;
                    held = key;
                }
            }
            at = end;
            if at == elements.len() {
                return Some(Walked::One(best));
            }
            let turn = turn.get_or_insert_with(|| Turn::new(orders.scope));
            if orders.listens() && turn.is_over(orders.scope) {
                return Some(Walked::To(Box::new((at, best, None))));
            }
        }
    })
}

/// A new Array of the `count` least elements in order, or the greatest from
/// the top. `from` is the index to go on at, the limit or nil, and an Array of
/// those held.
///
/// CRuby's `rb_nmin_run`, as `__extremes__` in `core/enumerable.rb` is, and by
/// the same comparisons: they say which of several equal elements are kept.
///
/// ponytail: [`keep`] does not stop, and is most of the work where `count` is
/// a large part of the Array: 70 ms for a third of a million pairs. Keeping
/// where its two ends are would let it.
fn extremes(
    scope: &mut HandleScope<'_>,
    array: Value,
    most: bool,
    count: usize,
    from: Option<(usize, Value, Value)>,
) -> Option<Walked> {
    ordered(scope, array, |orders, elements| {
        let mut turn = (elements.len() > RUN).then(|| Turn::new(orders.scope));
        if count == 0 || elements.is_empty() && from.is_none() {
            return Some(Walked::Many(Vec::new()));
        }
        let began = from.is_some().then(Instant::now);
        let order = |a: Key<'_>, b: Key<'_>| {
            let order = orders.order(a, b).unwrap_or(Ordering::Equal);
            if most { order.reverse() } else { order }
        };
        let room = count.saturating_mul(4);
        let mut held: Vec<(Key<'_>, Value)> = Vec::with_capacity(room.min(elements.len()));
        // The key to come before, and the element it is of.
        let (mut limit, mut beaten) = (None, Value::NIL);
        let mut at = 0;
        let first = match from {
            None => elements[0],
            Some((_, _, before)) => *array_elements_of(orders.scope, before)?.first()?,
        };
        let mut kind = Kind::of(orders, orders.key(first)?)?;
        if let Some((next, limited, before)) = from {
            at = next.min(elements.len());
            beaten = limited;
            let limited = (beaten != Value::NIL).then_some(beaten);
            for &value in limited
                .iter()
                .chain(array_elements_of(orders.scope, before)?)
            {
                let key = orders.key(value)?;
                if !kind.admits(orders, key) {
                    return None;
                }
                held.push((key, value));
            }
            if limited.is_some() {
                limit = Some(held.remove(0).0);
            }
            if let (Some(turn), Some(began)) = (&mut turn, began) {
                turn.after(began);
            }
        }
        while at < elements.len() {
            let end = elements.len().min(at + RUN);
            for &element in &elements[at..end] {
                let key = orders.key(element)?;
                if !kind.admits(orders, key) {
                    return None;
                }
                if limit.is_some_and(|limit| order(key, limit) != Ordering::Less) {
                    continue;
                }
                held.push((key, element));
                if held.len() == room {
                    let (key, element) = keep(&mut held, count, order);
                    (limit, beaten) = (Some(key), element);
                }
            }
            at = end;
            if at < elements.len()
                && orders.listens()
                && turn.as_ref().is_some_and(|turn| turn.is_over(orders.scope))
            {
                let held = held.into_iter().map(|(_, element)| element).collect();
                return Some(Walked::To(Box::new((at, beaten, Some(held)))));
            }
        }
        if held.len() > count {
            keep(&mut held, count, order);
        }
        if held.len() > PIECE {
            let held = held.into_iter().map(|(_, element)| element).collect();
            return Some(Walked::Unordered(held));
        }
        // Sorted upwards and then turned round, as CRuby does it, so equal
        // elements are turned round too.
        held.sort_by(|a, b| {
            let order = order(a.0, b.0);
            if most { order.reverse() } else { order }
        });
        if most {
            held.reverse();
        }
        Some(Walked::Many(
            held.into_iter().map(|(_, element)| element).collect(),
        ))
    })
}

/// CRuby's `nmin_filter`, as `__keep_extremes__` has it: leaves the `count`
/// first of `held` by `order`, in no order, and answers the key a later one
/// has to come before, with the element it is of.
fn keep<'a>(
    held: &mut Vec<(Key<'a>, Value)>,
    count: usize,
    order: impl Fn(Key<'a>, Key<'a>) -> Ordering,
) -> (Key<'a>, Value) {
    let (mut left, mut right) = (0, held.len() - 1);
    let limit = loop {
        held.swap(left + (right - left) / 2, right);
        let limit = held[right];
        let pivot = limit.0;
        // Keys equal to the pivot are gathered at the right end, from `equal`.
        let mut equal = right;
        let (mut store, mut i) = (left, left);
        while i < equal {
            match order(held[i].0, pivot) {
                Ordering::Equal => {
                    equal -= 1;
                    held.swap(i, equal);
                    continue;
                }
                Ordering::Less => {
                    held.swap(i, store);
                    store += 1;
                }
                Ordering::Greater => {}
            }
            i += 1;
        }
        // And then moved to where the pivot belongs.
        let (mut from, mut to) = (right, store);
        while from > to && from >= equal {
            held.swap(to, from);
            from -= 1;
            to += 1;
        }
        let past = store + right + 1 - equal;
        if store <= count && count <= past {
            break limit;
        }
        if count < store {
            right = store - 1;
        } else {
            left = past;
        }
    };
    held.truncate(count);
    limit
}

/// What `<=>` is for two values: `Some(None)` for a number and NaN, and `None`
/// where it is Ruby's to say.
pub(super) fn compare(
    scope: &mut HandleScope<'_>,
    left: Value,
    right: Value,
) -> Option<Option<Ordering>> {
    let (order, seen) = reading(scope, left, |orders| {
        let order = match (orders.key(left)?, orders.key(right)?) {
            (
                a @ (Key::Int(_) | Key::Float(_) | Key::Big(_)),
                b @ (Key::Int(_) | Key::Float(_) | Key::Big(_)),
            ) => scalar_order(a, b),
            (a, b) => Some(orders.order(a, b)?),
        };
        Some((order, orders.seen.get()))
    })?;
    // Two Arrays ask their elements' `<=>`, which a program may have replaced.
    (seen & ARRAY == 0 || untouched(scope, seen & !ARRAY)).then_some(order)
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Numbers that repeat themselves from run to run, each below `most`.
    fn numbers(count: usize, most: u64) -> Vec<u64> {
        let mut state = 88_172_645_463_325_252_u64;
        let next = |_| {
            state ^= state << 13;
            state ^= state >> 7;
            state ^= state << 17;
            state % most
        };
        (0..count).map(next).collect()
    }

    /// Sorted however often it is stopped, going on from what Ruby is handed,
    /// with equal ones in the order they were.
    fn sorts(keys: &[u64]) {
        let items: Vec<(u64, usize)> = keys.iter().copied().zip(0..).collect();
        let order = |a: &(u64, usize), b: &(u64, usize)| a.0.cmp(&b.0);
        let mut wanted = items.clone();
        wanted.sort_by(order);
        for every in [1, 3, usize::MAX] {
            let mut sorting = items.clone();
            let mut parts = Parts::default();
            let (mut asked, mut stops) = (0, 0);
            let mut stop = || {
                asked += 1;
                asked % every == 0
            };
            while !sort_parts(&mut sorting, &mut parts, PIECE, order, &mut stop) {
                stops += 1;
                assert!(stops < 10_000, "a sort that is stopped gets no further");
                parts = Parts::from_ends(&parts.ends(), items.len()).expect("ends of parts");
            }
            assert!(sorting == wanted, "{} by {every}", items.len());
            assert!(every > 1 || stops > 0);
        }
    }

    #[test]
    fn a_sort_goes_on_from_where_it_stopped() {
        let count = PIECE * 3 + 77;
        let up: Vec<u64> = (0..count as u64).collect();
        let mut shapes = vec![
            numbers(count, u64::MAX),
            numbers(count, 9),
            numbers(count, 2),
            vec![7; count],
            up.iter().rev().copied().collect(),
            up.iter().map(|n| n / 5).collect(),
            // Runs to merge, in pairs that overlap, and some after no run.
            up.iter().map(|n| n % (RUN as u64 * 2 + 5)).collect(),
            up.iter().map(|n| n * 7 % 50_021).collect(),
        ];
        let mut mixed = numbers(RUN * 3, 1000);
        mixed.extend(&up[..RUN * 9]);
        mixed.extend(up[..RUN * 9].iter().rev());
        mixed.extend(numbers(PIECE + 1, 50_000));
        shapes.extend([mixed, up]);
        for shape in shapes {
            sorts(&shape);
        }
    }

    #[test]
    fn a_part_split_badly_is_merged() {
        // Every one tried for the middle is among the greatest.
        let count = PIECE * 2;
        let keys: Vec<u64> = (0..count as u64)
            .map(|n| {
                if n % (count as u64 / 63) == 0 {
                    u64::MAX - n
                } else {
                    n * 31 % 4099
                }
            })
            .collect();
        sorts(&keys);
    }

    #[test]
    fn only_ends_of_parts_are_taken_back() {
        let end = |n: i64| Value::fixnum(n).expect("a fixnum");
        for ends in [
            &[end(3), end(3)][..],
            &[end(9)],
            &[end(0)],
            &[Value::NIL],
            &[end(-4), end(2)],
        ] {
            assert!(Parts::from_ends(ends, 8).is_none());
        }
        let ends = [end(2), end(5), end(-6), end(7), end(-8)];
        let parts = Parts::from_ends(&ends, 8).expect("ends of parts");
        assert_eq!((&parts.done[..], parts.todo.len()), (&[2, 5][..], 3));
        assert_eq!(parts.ends(), ends);
    }
}
