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

use std::cell::Cell;
use std::cmp::Ordering;

use super::{
    HeapKind, array_elements_of, big_cmp_float, heap_kind, int_cmp_float, new_array, still_native,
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
            self.saw(INTEGER);
            return scope.bytes_of(value).map(Key::Big);
        }
        None
    }

    #[inline]
    fn saw(&self, class: u8) {
        self.seen.set(self.seen.get() | class);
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

/// [`Native::SortPlain`]: a new Array of `array`'s elements in the order of
/// `keys`, one for each, or in their own; nil when that is Ruby's to find.
///
/// Stable: elements of equal keys stay in the order they were, as the merge
/// sort in `core/enumerable.rb` keeps them.
pub(super) fn sort(scope: &mut HandleScope<'_>, array: Value, keys: Option<Value>) -> Value {
    let sorted = ordered(scope, keys.unwrap_or(array), |orders, keys| {
        let carried =
            array_elements_of(orders.scope, array).filter(|carried| carried.len() == keys.len())?;
        if keys.len() < 2 {
            return Some(carried.to_vec());
        }
        if let Some(words) = words(orders, keys) {
            return Some(carry(words, carried, i64::cmp));
        }
        let first = orders.key(keys[0])?;
        let mut kind = Kind::of(orders, first)?;
        let mut read = Vec::with_capacity(keys.len());
        read.push(first);
        for &key in &keys[1..] {
            let key = orders.key(key)?;
            if !kind.admits(orders, key) {
                return None;
            }
            read.push(key);
        }
        Some(carry(read, carried, |&a, &b| {
            orders.order(a, b).unwrap_or(Ordering::Equal)
        }))
    });
    sorted.map_or(Value::NIL, |sorted| new_array(scope, &sorted))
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

/// `carried`, sorted by the keys beside it.
fn carry<K>(keys: Vec<K>, carried: &[Value], order: impl Fn(&K, &K) -> Ordering) -> Vec<Value> {
    let mut pairs: Vec<(K, Value)> = keys.into_iter().zip(carried.iter().copied()).collect();
    pairs.sort_by(|a, b| order(&a.0, &b.0));
    pairs.into_iter().map(|(_, value)| value).collect()
}

/// [`Native::ArrayMin`], or `ArrayMax` when `most`: what the method answers for
/// `args`, or `None` when that is Ruby's to find.
pub(super) fn array_extreme(
    scope: &mut HandleScope<'_>,
    array: Value,
    most: bool,
    args: &[Value],
) -> Option<Value> {
    match args {
        [] => extreme(scope, array, most),
        [count] if *count == Value::NIL => extreme(scope, array, most),
        [count] => {
            // Ruby refuses a negative count, and one there is no room for.
            let count = u32::try_from(count.as_fixnum()?).ok()?;
            extremes(scope, array, most, count as usize)
        }
        _ => None,
    }
}

/// The least element of `array`, or the greatest when `most`, and the first of
/// them where several are equal; nil where there is none.
fn extreme(scope: &mut HandleScope<'_>, array: Value, most: bool) -> Option<Value> {
    let beaten = if most {
        Ordering::Less
    } else {
        Ordering::Greater
    };
    ordered(scope, array, |orders, elements| {
        let Some((&first, rest)) = elements.split_first() else {
            return Some(Value::NIL);
        };
        if rest.is_empty() {
            return Some(first);
        }
        let mut best = first;
        let mut held = orders.key(first)?;
        for &element in rest {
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
        Some(best)
    })
}

/// A new Array of the `count` least elements in order, or the greatest from
/// the top.
///
/// CRuby's `rb_nmin_run`, as `__extremes__` in `core/enumerable.rb` is, and by
/// the same comparisons: they say which of several equal elements are kept.
fn extremes(scope: &mut HandleScope<'_>, array: Value, most: bool, count: usize) -> Option<Value> {
    let found = ordered(scope, array, |orders, elements| {
        if count == 0 || elements.is_empty() {
            return Some(Vec::new());
        }
        let order = |a: Key<'_>, b: Key<'_>| {
            let order = orders.order(a, b).unwrap_or(Ordering::Equal);
            if most { order.reverse() } else { order }
        };
        let room = count.saturating_mul(4);
        let mut held: Vec<(Key<'_>, Value)> = Vec::with_capacity(room.min(elements.len()));
        let mut limit = None;
        let mut kind = Kind::of(orders, orders.key(elements[0])?)?;
        for &element in elements {
            let key = orders.key(element)?;
            if !kind.admits(orders, key) {
                return None;
            }
            if limit.is_some_and(|limit| order(key, limit) != Ordering::Less) {
                continue;
            }
            held.push((key, element));
            if held.len() == room {
                limit = Some(keep(&mut held, count, order));
            }
        }
        if held.len() > count {
            keep(&mut held, count, order);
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
        Some(held.into_iter().map(|(_, element)| element).collect())
    })?;
    Some(new_array(scope, &found))
}

/// CRuby's `nmin_filter`, as `__keep_extremes__` has it: leaves the `count`
/// first of `held` by `order`, in no order, and answers the key a later one
/// has to come before.
fn keep<'a>(
    held: &mut Vec<(Key<'a>, Value)>,
    count: usize,
    order: impl Fn(Key<'a>, Key<'a>) -> Ordering,
) -> Key<'a> {
    let (mut left, mut right) = (0, held.len() - 1);
    let limit = loop {
        held.swap(left + (right - left) / 2, right);
        let pivot = held[right].0;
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
            break pivot;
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
