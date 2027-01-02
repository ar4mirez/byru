//! A `Hash`'s store, its look-ups, and the passes over all its pairs (#131).
//!
//! The pairs are one list, in the order of the Hash: `code, key, value` for
//! each, in a classless object that a slot of the Hash's cell holds and no
//! program can see. A pair's place in the list is its *position*. Past
//! [`SCANNED`] pairs there is a table beside it, from a key's code to its
//! position, which the first look-up that wants it builds.
//!
//! Deleting a pair leaves a *hole* where it was, a key that is
//! [`Value::UNDEF`], so no other position changes and an iteration under way
//! goes on from the one it has. The table keeps naming the hole, whose code
//! matches nothing, until a store takes its slot. Holes before the first pair are passed over at once
//! ([`Store::start`]), which makes a Hash a queue. The list is *packed*, the
//! holes closed up and the positions given out anew, only while no iteration
//! is counted: when a store finds it full ([`make_room`]), and when a delete
//! leaves more holes than pairs ([`tidy`]). Each pair moved is then paid for by
//! a store or a delete since the last time. [`Store::stamp`] says that it
//! happened, to a look-up that a key's own `eql?` interrupted.
//!
//! This file has the look-ups and stores, the copies, comparisons and filters
//! that go over every pair, and the methods that a call site answers without a
//! frame when the whole answer is here ([`light`]).
//!
//! Nothing in here calls Ruby. A key is compared here when it is the very
//! object stored, when the hash compares by identity, or when it is a String,
//! a Float or an Integer whose `eql?` is still the core library's; any other
//! key with a matching code is Ruby's to ask, with `eql?`, and the walk says
//! where it stopped so that the asking goes on from there. So a program's own
//! `hash` and `eql?` run as often, and in the order, that `core/hash.rb` alone
//! would run them.

use super::{
    Error, HeapKind, SLOT_IVARS, alloc_hash_object, array_calls, array_reserve, array_set_window,
    array_window, class_handle, class_of, dup_cell, dup_value, hash_value, heap_kind, ivar_set,
    known_class_of, native_mask, new_array,
};
use crate::callcache::NativePlan;
use crate::class::{Builtin, HASH_GUARD, Method, OBJECT_GUARD, STRING_GUARD, Visibility};
use crate::heap::{Handle, HandleScope, Payload};
use crate::method::{Definition, HashOp, Native};
use crate::shape::ShapeId;
use crate::value::Value;

/// The most pairs a Hash is scanned for rather than given a table: a scan of a
/// few codes costs less than building and probing one, and most hashes, such
/// as keyword arguments and small literals, never grow past it. Measured: at
/// twelve pairs a table was a fifth slower.
const SCANNED: usize = 16;

/// `eql?`'s number among the sealed operators of String, Integer and Float, and
/// `String#freeze`'s, which a key stored as a copy is sent.
pub(super) const EQL_GUARD: usize = super::CASE_GUARD + 1;
pub(super) const FREEZE_GUARD: usize = EQL_GUARD + 1;
/// `Hash#default`'s among `Hash`'s.
pub(super) const DEFAULT_GUARD: usize = 0;
/// `Hash#initialize_copy`'s, and those of the `initialize_dup` and the
/// `initialize_clone` a Hash inherits.
pub(super) const COPY_GUARD: usize = DEFAULT_GUARD + 1;
pub(super) const COPY_DUP_GUARD: usize = COPY_GUARD + 1;
pub(super) const COPY_CLONE_GUARD: usize = COPY_GUARD + 2;

/// The most pairs one call here makes an Array of, stores or compares: a few
/// milliseconds' work. `core/hash.rb` goes over a larger Hash in a loop of
/// such passes. What copies the list whole is not held to it.
const PASS: usize = 10_000;

/// The slots of a Hash's cell, after the one for its instance variables. They
/// are the VM's, so no reflection or dump of a Hash can show them, and nil in
/// each is an empty Hash.
///
/// How many iterations are under way, CRuby's `iter_lev`: nil for none.
const SLOT_ITERATIONS: usize = SLOT_IVARS + 1;
/// The list of pairs, or nil.
const SLOT_ENTRIES: usize = SLOT_IVARS + 2;
/// The table, or nil: see [`build_table`].
const SLOT_TABLE: usize = SLOT_IVARS + 3;
/// [`Store::identity`], [`Store::uncoded`], [`Store::end`] and
/// [`Store::stamp`], in one fixnum.
const SLOT_EXTENT: usize = SLOT_IVARS + 4;
/// [`Store::live`] and [`Store::start`], in one fixnum.
const SLOT_LIVE: usize = SLOT_IVARS + 5;
/// Slots in a `Hash`.
pub(super) const HASH_SLOTS: u32 = SLOT_LIVE as u32 + 1;

/// The values of one pair in the list: its code, its key and its value.
const WIDTH: usize = 3;
const CODE: usize = 0;
const KEY: usize = 1;
const VALUE: usize = 2;
/// What a deleted pair leaves. No key's code is nil.
const HOLE: [Value; WIDTH] = [Value::NIL, Value::UNDEF, Value::NIL];

/// The bits of a position or a count, and of a stamp. A list is an object of
/// fewer than 2^32 slots, so its positions need no more.
const POSITION_BITS: u32 = 31;
const POSITION_MASK: u64 = (1 << POSITION_BITS) - 1;
const STAMP_MASK: u64 = (1 << 24) - 1;
/// The bits of how far a scan had to go, in a [`place`].
const AHEAD_BITS: u32 = 6;

/// What a Hash's cell says of its pairs.
#[derive(Clone, Copy)]
struct Store {
    iterations: i64,
    entries: Value,
    table: Value,
    /// Whether it compares by identity.
    identity: bool,
    /// Whether some pair may have no code yet: the VM files pairs so
    /// ([`of_pairs`]), and [`take_codes`] fills them in.
    uncoded: bool,
    /// The position past the last pair.
    end: usize,
    /// Another number once a position names another pair than it did.
    stamp: u64,
    /// How many pairs there are.
    live: usize,
    /// The position of the first pair: what is before it is not read.
    start: usize,
}

impl Store {
    const EMPTY: Store = Store {
        iterations: 0,
        entries: Value::NIL,
        table: Value::NIL,
        identity: false,
        uncoded: false,
        end: 0,
        stamp: 0,
        live: 0,
        start: 0,
    };

    /// Whether it is scanned rather than probed: few pairs, and not many more
    /// holes.
    fn is_scanned(&self) -> bool {
        self.live <= SCANNED && self.end - self.start <= 2 * SCANNED
    }

    /// Whether the holes are worth closing up.
    fn is_sparse(&self) -> bool {
        self.end > 2 * SCANNED && self.end - self.live > self.live
    }

    /// The positions are about to name other pairs.
    fn renumber(&mut self, end: usize) {
        self.table = Value::NIL;
        self.start = 0;
        self.end = end;
        self.stamp = (self.stamp + 1) & STAMP_MASK;
    }
}

/// `None` for an object that is not made as a Hash.
#[inline]
fn store_of(scope: &HandleScope<'_>, hash: Value) -> Option<Store> {
    let slots = scope.slots_of::<{ HASH_SLOTS as usize }>(hash)?;
    let word = |slot: usize| slots[slot].as_fixnum().unwrap_or(0) as u64;
    let (extent, live) = (word(SLOT_EXTENT), word(SLOT_LIVE));
    Some(Store {
        iterations: slots[SLOT_ITERATIONS].as_fixnum().unwrap_or(0),
        entries: slots[SLOT_ENTRIES],
        table: slots[SLOT_TABLE],
        identity: extent & 1 != 0,
        uncoded: extent & 2 != 0,
        end: (extent >> 2 & POSITION_MASK) as usize,
        stamp: extent >> (2 + POSITION_BITS),
        live: (live & POSITION_MASK) as usize,
        start: (live >> POSITION_BITS) as usize,
    })
}

/// Write back how far `store` reaches and how much it holds.
#[inline]
fn set_extent(scope: &mut HandleScope<'_>, hash: Value, store: &Store) {
    let extent = u64::from(store.identity)
        | u64::from(store.uncoded) << 1
        | (store.end as u64) << 2
        | store.stamp << (2 + POSITION_BITS);
    let live = store.live as u64 | (store.start as u64) << POSITION_BITS;
    for (slot, word) in [(SLOT_EXTENT, extent), (SLOT_LIVE, live)] {
        scope.set_immediate_slot_of(hash, slot, Value::fixnum_in_range(word as i64));
    }
}

/// Write back all of `store` but the count of iterations.
fn set_store(scope: &mut HandleScope<'_>, hash: Value, store: &Store) {
    scope.set_slot_of(hash, SLOT_ENTRIES, store.entries);
    scope.set_slot_of(hash, SLOT_TABLE, store.table);
    set_extent(scope, hash, store);
}

/// The pair at a position that the list reaches, hole or not.
#[inline]
fn entry_at(scope: &HandleScope<'_>, entries: Value, at: usize) -> Option<[Value; WIDTH]> {
    let from = at * WIDTH;
    scope
        .slice_of(entries)?
        .get(from..from + WIDTH)?
        .try_into()
        .ok()
}

/// The key and the value at position `at`, and `None` where there is no pair.
#[inline]
fn pair_of(scope: &HandleScope<'_>, store: &Store, at: usize) -> Option<[Value; 2]> {
    if at < store.start || at >= store.end {
        return None;
    }
    let [_, key, value] = entry_at(scope, store.entries, at)?;
    (key != Value::UNDEF).then_some([key, value])
}

/// The first pair at position `at` or after it.
#[inline]
fn live_from(scope: &HandleScope<'_>, store: &Store, at: usize) -> Option<usize> {
    let from = at.max(store.start);
    let list = scope
        .slice_of(store.entries)?
        .get(from * WIDTH..store.end * WIDTH)?;
    list.chunks_exact(WIDTH)
        .position(|entry| entry[KEY] != Value::UNDEF)
        .map(|ahead| from + ahead)
}

/// The next pair of `hash` from position `at` on: its position, its key and
/// its value. For the VM's own walks, which run nothing between two pairs that
/// could change the Hash.
pub(super) fn next_pair(
    scope: &HandleScope<'_>,
    hash: Value,
    at: usize,
) -> Option<(usize, Value, Value)> {
    let store = store_of(scope, hash)?;
    let at = live_from(scope, &store, at)?;
    let [key, value] = pair_of(scope, &store, at)?;
    Some((at, key, value))
}

/// The pairs of `hash`, in its order; `None` for what is not one.
pub(super) fn pairs(scope: &HandleScope<'_>, hash: Value) -> Option<Vec<(Value, Value)>> {
    let store = store_of(scope, hash)?;
    let mut pairs = Vec::with_capacity(store.live);
    pairs.extend((store.start..store.end).filter_map(|at| {
        let [key, value] = pair_of(scope, &store, at)?;
        Some((key, value))
    }));
    Some(pairs)
}

/// How many pairs to make room for when `pairs` are wanted: as many as the
/// cell that holds them has room for.
fn capacity_for(pairs: usize) -> usize {
    match pairs {
        0..=2 => 2,
        3..=4 => 4,
        5..=10 => 10,
        11..=20 => 20,
        more => more,
    }
}

/// The slots of a list with room for `capacity` pairs.
fn slots_for(capacity: usize) -> u32 {
    u32::try_from(capacity * WIDTH).expect("a Hash of under 2^32 slots")
}

/// A copy of `store`'s list without its holes, with room for `capacity` pairs.
/// It allocates, so the Hash must be rooted.
fn packed<'h>(scope: &mut HandleScope<'h>, store: &Store, capacity: usize) -> Handle<'h> {
    let slots = slots_for(capacity);
    if store.live == 0 {
        return scope.alloc_slots(None, &[], slots);
    }
    let range = store.start * WIDTH..store.end * WIDTH;
    if store.live == store.end - store.start {
        return scope.alloc_slots_from(store.entries, range, slots);
    }
    let mut kept = Vec::with_capacity(store.live * WIDTH);
    for entry in scope.slice_of(store.entries).expect("a list of pairs")[range].chunks_exact(WIDTH)
    {
        if entry[KEY] != Value::UNDEF {
            kept.extend_from_slice(entry);
        }
    }
    scope.alloc_slots(None, &kept, slots)
}

/// Close the holes up, into a list with room for `capacity` pairs. No
/// iteration may be under way.
fn pack(scope: &mut HandleScope<'_>, hash: Value, store: &mut Store, capacity: usize) {
    let mut nested = scope.nested();
    let scope = &mut nested;
    scope.root(hash);
    let entries = packed(scope, store, capacity);
    store.entries = scope.get(entries);
    if store.live != store.end {
        store.renumber(store.live);
    }
    set_store(scope, hash, store);
}

/// Room for one more pair, where the list is full: packed, and with twice the
/// room its pairs need, or half as much again for a very large one.
#[cold]
#[inline(never)]
fn make_room(scope: &mut HandleScope<'_>, hash: Value, store: &mut Store) {
    let wanted = if store.live < 1 << 16 {
        store.live * 2
    } else {
        store.live + store.live / 2
    };
    pack(scope, hash, store, capacity_for(wanted));
}

/// What a delete, or the end of the last iteration, leaves to do: an empty
/// Hash starts over, and one of mostly holes is packed.
fn tidy(scope: &mut HandleScope<'_>, hash: Value, store: &mut Store) {
    if store.iterations > 0 {
        return;
    }
    if store.live == 0 {
        if store.end > capacity_for(SCANNED) {
            store.entries = Value::NIL;
        }
        store.renumber(0);
        set_store(scope, hash, store);
    } else if store.is_sparse() {
        pack(
            scope,
            hash,
            store,
            capacity_for(store.live + store.live / 2),
        );
    }
}

/// `Hash#__iterate__`: count an iteration that begins, and whether it was
/// counted. A frozen Hash is not written, as in CRuby's `rb_hash_foreach`: it
/// takes no key anyway, and is never packed.
fn iterate(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    if scope.is_frozen_or_chilled_of(hash) {
        return Some(Value::FALSE);
    }
    let count = store_of(scope, hash)?.iterations + 1;
    scope.set_immediate_slot_of(hash, SLOT_ITERATIONS, Value::fixnum(count)?);
    Some(Value::TRUE)
}

/// `Hash#__iterated__`: a counted one has ended.
fn iterated(scope: &mut HandleScope<'_>, hash: Value, may_allocate: bool) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    let last = store.iterations <= 1;
    let untidy = store.is_sparse() || store.live < store.end.min(1);
    let tidied = last && untidy && !scope.is_frozen_or_chilled_of(hash);
    if tidied && !may_allocate {
        return None;
    }
    store.iterations = if last { 0 } else { store.iterations - 1 };
    let count = if last {
        Value::NIL
    } else {
        Value::fixnum_in_range(store.iterations)
    };
    scope.set_immediate_slot_of(hash, SLOT_ITERATIONS, count);
    if tidied {
        tidy(scope, hash, &mut store);
    }
    Some(Value::NIL)
}

/// `copy` has just been made of a Hash, whose iterations are not its own.
pub(crate) fn not_iterated<'h>(scope: &mut HandleScope<'h>, copy: Handle<'h>) {
    scope.set_slot(copy, SLOT_ITERATIONS, Value::NIL);
}

/// `copy`, whose cell has just been copied of a Hash's, has no pairs: the list
/// is the original's.
pub(super) fn blank<'h>(scope: &mut HandleScope<'h>, copy: Handle<'h>) {
    for slot in SLOT_ITERATIONS..HASH_SLOTS as usize {
        scope.set_slot(copy, slot, Value::NIL);
    }
}

/// A Hash's default, and whether it is a block: instance variables of
/// `core/hash.rb`, nil and false while it has not set them.
fn default_of(scope: &mut HandleScope<'_>, hash: Value) -> Option<(Value, bool)> {
    let mut nested = scope.nested();
    let handle = nested.root(hash);
    let shape = nested.shape(handle);
    if shape == ShapeId::ROOT {
        return Some((Value::NIL, false));
    }
    if shape == ShapeId::NONE || nested.has_side_ivars(handle) {
        return None;
    }
    let at = nested
        .shapes()
        .indices_of(shape, crate::shared::symbols::hash_ivars());
    let held = nested.slice_of(nested.slot(handle, SLOT_IVARS))?;
    let [default, is_proc] = at.map(|index| {
        index
            .and_then(|index| held.get(usize::from(index)).copied())
            .unwrap_or(Value::NIL)
    });
    Some((default, is_proc.is_truthy()))
}

/// The hash code of a key CRuby's `any_hash` hashes itself — nil, true,
/// false, an Integer, a Float, a Symbol and any String, a subclass's
/// included — and `None` for every other, whose own `hash` is asked.
pub(super) fn key_code(scope: &mut HandleScope<'_>, key: Value) -> Option<Value> {
    use std::hash::{Hash as _, Hasher as _};
    let mut nested = scope.nested();
    let scope = &mut nested;
    let mut hasher = crate::shared::hash_seed::hasher();
    if let Some(f) = crate::float::read(scope, key) {
        // By value, a boxed Float and an immediate one alike, and with
        // `-0.0` folded into `0.0` because the two are `eql?`.
        4u8.hash(&mut hasher);
        (if f == 0.0 { 0.0f64 } else { f })
            .to_bits()
            .hash(&mut hasher);
    } else if key.is_immediate()
        || heap_kind(scope, key) == Some(HeapKind::Str)
        || crate::bignum::is_big(scope, key)
    {
        hash_value(scope, key, &mut hasher, 0).ok()?;
    } else {
        return None;
    }
    // A fixnum, as `hash` always is: the same shift `HashValue` uses.
    Value::fixnum((hasher.finish() >> 2) as i64)
}

/// A key's code under `compare_by_identity`: of its word, which is another for
/// every other object. Two words may share one, so the keys are compared too.
fn identity_code(key: Value) -> Value {
    let mixed = key.to_bits().wrapping_mul(0x9e37_79b9_7f4a_7c15) >> 2;
    Value::fixnum_in_range(mixed as i64)
}

/// The id of `key` as an object, `key.__object_id__`, when it is a fixnum.
pub(super) fn small_object_id(key: Value) -> Option<Value> {
    use crate::value::Unpacked;
    let id = match key.unpack() {
        Unpacked::Fixnum(n) => n.checked_mul(2)?.checked_add(1)?,
        Unpacked::Nil => 8,
        Unpacked::True => 20,
        Unpacked::False => 0,
        Unpacked::Symbol(_) | Unpacked::Flonum(_) | Unpacked::Undef => key.to_bits() as i64,
        Unpacked::Heap(at) => crate::heap::object_id(at.as_ptr() as usize),
    };
    Value::fixnum(id)
}

/// The code `hash` keeps `key` under, when no Ruby has to run to say it: an
/// object whose `hash` is `Kernel`'s has one too. `None` is the program's to
/// ask. It allocates, and so can collect, only with leave.
#[inline(always)]
fn code_of(
    scope: &mut HandleScope<'_>,
    identity: bool,
    key: Value,
    may_allocate: bool,
) -> Option<Value> {
    if identity {
        return Some(identity_code(key));
    }
    if let Some(code) = key_code(scope, key) {
        return Some(code);
    }
    object_code(scope, key, may_allocate)
}

/// `key.hash` for an object whose public `hash` is still `Kernel#hash`, which
/// goes by identity: a class, a module and most of a program's own objects.
/// Another object with the same code is left to `eql?` by [`walk`].
///
/// Out of line, and marked cold, so that a look-up of a Symbol or a String
/// keeps the code it had.
#[cold]
#[inline(never)]
fn object_code(scope: &mut HandleScope<'_>, key: Value, may_allocate: bool) -> Option<Value> {
    let mut nested = scope.nested();
    let scope = &mut nested;
    let class = match known_class_of(scope, key) {
        None if may_allocate => class_of(scope, key)?,
        known => known?,
    };
    let [.., hash] = *crate::shared::symbols::array_calls();
    let method = match scope.classes().cached_lookup(class, hash) {
        None if may_allocate => scope.lookup_method(class, hash),
        cached => cached?,
    }?;
    let kernels = method.visibility == Visibility::Public
        && matches!(
            scope.definitions().get(method.body),
            Some(Definition::Native(Native::HashValue))
        );
    // By content, were `Array#hash` taken away.
    if !kernels || heap_kind(scope, key).is_some() {
        return None;
    }
    let mut hasher = crate::shared::hash_seed::hasher();
    hash_value(scope, key, &mut hasher, 0).ok()?;
    // The shift `HashValue` uses.
    Value::fixnum((std::hash::Hasher::finish(&hasher) >> 2) as i64)
}

/// Where a probe for `code` starts in a table of `mask + 1` slots:
/// `(code ^ (code >> 2)) & mask`. A key's own `hash` may be a bignum.
fn first_slot(scope: &mut HandleScope<'_>, code: Value, mask: usize) -> usize {
    if let Some(code) = code.as_fixnum() {
        return (code ^ (code >> 2)) as usize & mask;
    }
    let Some(code) = crate::bignum::read(&mut scope.nested(), code) else {
        return 0;
    };
    let folded = (&code ^ (&code >> 2)) & num_bigint::BigInt::from(mask);
    usize::try_from(folded).unwrap_or(0)
}

/// Whether two codes are one Integer.
fn same_code(scope: &mut HandleScope<'_>, left: Value, right: Value) -> bool {
    if left == right {
        return true;
    }
    if left.is_immediate() || right.is_immediate() {
        return false;
    }
    let mut nested = scope.nested();
    let left = crate::bignum::read(&mut nested, left);
    left.is_some() && left == crate::bignum::read(&mut nested, right)
}

/// What a walk found.
enum Found {
    /// The key, at this position.
    At(usize),
    Absent,
    /// A key with this code, at this position, that only the program's `eql?`
    /// can compare; and the position the walk ends at, if it is a scan.
    Ask(usize, usize),
}

/// The slots of a table, each a position and one, or 0 for none.
fn table_slot(table: &[u8], slot: usize) -> usize {
    let at = slot * 4;
    u32::from_ne_bytes([table[at], table[at + 1], table[at + 2], table[at + 3]]) as usize
}

fn set_table_slot(table: &mut [u8], slot: usize, position: usize) {
    let held = u32::try_from(position + 1).expect("a position of under 2^32");
    table[slot * 4..slot * 4 + 4].copy_from_slice(&held.to_ne_bytes());
}

/// The walk: a probe of the table, or a scan of the codes when there is none.
/// From the start, or after the pair at the position `past` says, and then to
/// the position after that one, for a scan: CRuby's goes over the pairs there
/// were when it began, and not those that an `eql?` has added.
fn walk(
    scope: &mut HandleScope<'_>,
    store: &Store,
    key: Value,
    code: Value,
    past: Option<(usize, usize)>,
) -> Option<Found> {
    let probing = store.table != Value::NIL;
    let mut mask = 0;
    let mut place = past.map_or(store.start, |(at, _)| at + 1);
    let end = past.map_or(store.end, |(_, end)| end.min(store.end));
    if probing {
        mask = (scope.bytes_of(store.table)?.len() / 4).checked_sub(1)?;
        place = first_slot(scope, code, mask);
        if let Some((past, _)) = past {
            let first = place;
            let table = scope.bytes_of(store.table)?;
            loop {
                let held = table_slot(table, place);
                if held == 0 {
                    // The pair was deleted meanwhile, and another has its slot.
                    place = first;
                    break;
                }
                place = (place + 1) & mask;
                if held == past + 1 {
                    break;
                }
            }
        }
    }
    // Whether `eql?` is answered here, worked out at the first candidate.
    let mut asked = None;
    loop {
        // To the next candidate, over slices nothing can move meanwhile.
        let list = scope.slice_of(store.entries)?;
        let candidate = |held: Value| held == code || !(held.is_immediate() || code.is_immediate());
        let at = if probing {
            let table = scope.bytes_of(store.table)?;
            loop {
                let held = table_slot(table, place);
                if held == 0 {
                    return Some(Found::Absent);
                }
                place = (place + 1) & mask;
                if candidate(list[(held - 1) * WIDTH + CODE]) {
                    break held - 1;
                }
            }
        } else {
            let Some(rest) = list.get(place * WIDTH..end * WIDTH) else {
                return Some(Found::Absent);
            };
            let mut codes = rest.chunks_exact(WIDTH).map(|entry| entry[CODE]);
            let Some(ahead) = codes.position(candidate) else {
                return Some(Found::Absent);
            };
            place += ahead + 1;
            place - 1
        };
        let [held, stored, _] = entry_at(scope, store.entries, at)?;
        if held != code && !same_code(scope, held, code) {
            continue;
        }
        if stored == key {
            return Some(Found::At(at));
        }
        if store.identity {
            continue;
        }
        let plain = *asked.get_or_insert_with(|| plain(scope, key));
        match plain.and_then(|plain| core_eql(scope, key, plain, stored)) {
            Some(true) => return Some(Found::At(at)),
            Some(false) => {}
            None => return Some(Found::Ask(at, if probing { at } else { end })),
        }
    }
}

/// A key whose `eql?` is the core library's, which [`core_eql`] answers.
#[derive(Clone, Copy)]
enum Plain {
    String,
    Float(f64),
    /// An Integer past a fixnum: two of those are not one object for being
    /// equal.
    Big,
}

/// `None` for a key whose `eql?` is the program's: of another class, or
/// replaced. A String of a subclass is one of these when neither its class
/// nor its singleton class has an `eql?` or a `==`, which `String#eql?` asks.
fn plain(scope: &mut HandleScope<'_>, key: Value) -> Option<Plain> {
    let native =
        |scope: &mut HandleScope<'_>, which| native_mask(scope, which) & (1 << EQL_GUARD) != 0;
    let class = scope.class_object_of(key);
    if class.is_some() && class == Some(scope.class_object(Builtin::String.id())) {
        return native(scope, STRING_GUARD).then_some(Plain::String);
    }
    if let Some(float) = crate::float::read(scope, key) {
        return native(scope, 1).then_some(Plain::Float(float));
    }
    if key.is_immediate() {
        return None;
    }
    if crate::bignum::is_big(scope, key) {
        return native(scope, 0).then_some(Plain::Big);
    }
    let class = known_class_of(scope, key)?;
    if scope.classes().repr(class) != Some(Builtin::String) || !native(scope, STRING_GUARD) {
        return None;
    }
    let inherited = crate::shared::symbols::equality().iter().all(|&name| {
        scope.lookup_method(class, name).is_some_and(|method| {
            method.owner == Builtin::String.id() && method.visibility == Visibility::Public
        })
    });
    inherited.then_some(Plain::String)
}

/// `key.eql?(other)` for a key that is [`Plain`]; `None` when the class of
/// `other` is not at hand.
fn core_eql(scope: &mut HandleScope<'_>, key: Value, plain: Plain, other: Value) -> Option<bool> {
    match plain {
        Plain::String => string_eql(scope, key, other),
        Plain::Float(float) => Some(crate::float::read(scope, other) == Some(float)),
        Plain::Big => Some(crate::bignum::is_big(scope, other) && same_code(scope, key, other)),
    }
}

/// `String#eql?`: a String of the same bytes in a comparable encoding.
/// `None` when the class of `other` is not at hand.
fn string_eql(scope: &HandleScope<'_>, string: Value, other: Value) -> Option<bool> {
    if other.is_immediate() {
        return Some(false);
    }
    if scope.class_object_of(other) != Some(scope.class_object(Builtin::String.id())) {
        let class = known_class_of(scope, other)?;
        if scope.classes().repr(class) != Some(Builtin::String) {
            return Some(false);
        }
    }
    let (left, left_encoding) = crate::strings::content_of(scope, string)?;
    let (right, right_encoding) = crate::strings::content_of(scope, other)?;
    Some(
        left == right && crate::strings::comparable((left_encoding, left), (right_encoding, right)),
    )
}

/// The hash code of a key the core library alone compares: a Symbol, nil,
/// true, false, a fixnum, a String, or an object with `Kernel`'s `hash` and
/// `eql?`, which is a key by identity. Two of those with one code are one key
/// when they are the same word or [`same_key`].
pub(super) fn plain_code(scope: &mut HandleScope<'_>, key: Value) -> Option<Value> {
    let core = if key.as_fixnum().is_some() {
        native_mask(scope, 0) & (1 << EQL_GUARD) != 0
    } else if key.is_immediate() {
        !key.is_flonum()
    } else {
        matches!(plain(scope, key), Some(Plain::String))
    };
    if core {
        key_code(scope, key)
    } else if key.is_immediate() {
        None
    } else {
        let class = known_class_of(scope, key)?;
        let [identity, _] = scope.classes().sealed_operator(OBJECT_GUARD, EQL_GUARD);
        let (eql, body) = identity?;
        let public = |method: &Method| method.visibility == Visibility::Public;
        let method = scope.lookup_method(class, eql).filter(public)?;
        if method.body != body {
            return None;
        }
        let [.., hash] = *crate::shared::symbols::array_calls();
        let method = scope.lookup_method(class, hash).filter(public)?;
        let kernels = matches!(
            scope.definitions().get(method.body),
            Some(Definition::Native(Native::HashValue))
        );
        if kernels { small_object_id(key) } else { None }
    }
}

/// Whether two keys [`plain_code`] gave one code are `eql?`, when they are
/// Strings; `None` for any other two.
pub(super) fn same_key(scope: &mut HandleScope<'_>, key: Value, other: Value) -> Option<bool> {
    match plain(scope, key) {
        Some(Plain::String) => string_eql(scope, key, other),
        _ => None,
    }
}
/// A key looked for in a Hash: the Hash's store, the key's code when one was
/// wanted to find out, and what the walk found.
struct Looked {
    store: Store,
    code: Option<Value>,
    found: Found,
}

impl Looked {
    /// The key's position if it is there, and `None` when it is Ruby's to
    /// say.
    fn at(&self) -> Option<Option<usize>> {
        match self.found {
            Found::At(at) => Some(Some(at)),
            Found::Absent => Some(None),
            Found::Ask(..) => None,
        }
    }
}

/// Look `key` up in `hash`, whose code is `given` when the caller has taken
/// it.
///
/// `None` when it is Ruby's to answer. The program can then have seen
/// nothing: at most codes were taken and a table built, which allocates and
/// needs leave.
fn look(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    given: Option<Value>,
    may_allocate: bool,
) -> Option<Looked> {
    let store = store_of(scope, hash)?;
    // Keyword arguments and small literals, mostly: Symbols, whose word is all
    // there is to compare and needs no code.
    if key.is_immediate()
        && store.is_scanned()
        && let Some(found) = scan_immediates(scope, &store, key)
    {
        return Some(Looked {
            store,
            code: given,
            found,
        });
    }
    let code = match given {
        Some(code) => code,
        None => code_of(scope, store.identity, key, may_allocate)?,
    };
    find(scope, hash, key, code, None, may_allocate)
}

/// The rest of [`look`], for a key whose code is `code`: from the start, or
/// after the pair at the position `past` says, as [`walk`] has it.
fn find(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    code: Value,
    past: Option<(usize, usize)>,
    may_allocate: bool,
) -> Option<Looked> {
    let mut store = store_of(scope, hash)?;
    let mut found = Found::Absent;
    if store.live > 0 {
        if store.uncoded {
            let from = store.start;
            take_codes(scope, hash, &mut store, from, may_allocate).ok()?;
        }
        if store.table == Value::NIL && !store.is_scanned() {
            if !may_allocate {
                return None;
            }
            build_table(scope, hash, &mut store);
        }
        found = walk(&mut scope.nested(), &store, key, code, past)?;
    }
    Some(Looked {
        store,
        code: Some(code),
        found,
    })
}

/// The immediate `key` among the keys, when their words say: it is the same
/// word as the one it is `eql?` to, unless that may be a boxed Float or an
/// object of the program's. While pairs may have no code every key is looked
/// at, the match found or not: one with a `hash` of its own, or that can
/// change, has its code taken at the first look-up, whatever that is for.
fn scan_immediates(scope: &HandleScope<'_>, store: &Store, key: Value) -> Option<Found> {
    if store.live == 0 {
        return Some(Found::Absent);
    }
    let list = scope
        .slice_of(store.entries)?
        .get(store.start * WIDTH..store.end * WIDTH)?;
    let mut found = None;
    let mut immediates = true;
    for (ahead, entry) in list.chunks_exact(WIDTH).enumerate() {
        if entry[KEY] == key {
            found = Some(Found::At(store.start + ahead));
            if !store.uncoded {
                return found;
            }
        }
        immediates &= entry[KEY].is_immediate();
    }
    if !immediates {
        return None;
    }
    found.or_else(|| (!key.is_flonum() || store.identity).then_some(Found::Absent))
}

/// What `hash` has under the String `key`, `Some(None)` when it has no such
/// key: a look-up by the VM itself. `None` when it is Ruby's to answer.
pub(super) fn fetch(scope: &mut HandleScope<'_>, hash: Value, key: Value) -> Option<Option<Value>> {
    let looked = look(scope, hash, key, None, true)?;
    Some(
        looked
            .at()?
            .and_then(|at| value_at(scope, &looked.store, at)),
    )
}

/// The keys of `hash`, in its order.
pub(super) fn keys(scope: &mut HandleScope<'_>, hash: Value) -> Option<Vec<Value>> {
    Some(
        pairs(scope, hash)?
            .into_iter()
            .map(|(key, _)| key)
            .collect(),
    )
}

/// The value `hash` keeps under the Symbol `key`, for the VM's own tables,
/// which have few pairs: it takes no code and builds no table.
pub(super) fn symbol_get(scope: &HandleScope<'_>, hash: Value, key: Value) -> Option<Value> {
    let store = store_of(scope, hash)?;
    (store.start..store.end).find_map(|at| {
        let [held, value] = pair_of(scope, &store, at)?;
        (held == key).then_some(value)
    })
}

/// A Hash of `pairs`, which are rooted, in their order, and of which no two
/// keys are `eql?`. The codes are taken at the first look-up that needs them,
/// which no keyword argument's does.
pub(super) fn of_pairs(scope: &mut HandleScope<'_>, pairs: &[(Value, Value)]) -> Value {
    let class = class_handle(scope, Builtin::Hash);
    let hash = alloc_hash_object(scope, Some(class));
    if !pairs.is_empty() {
        let list: Vec<Value> = pairs
            .iter()
            .flat_map(|&(key, value)| [Value::NIL, key, value])
            .collect();
        let slots = slots_for(capacity_for(pairs.len()));
        let entries = scope.alloc_slots(None, &list, slots);
        let store = Store {
            entries: scope.get(entries),
            uncoded: true,
            end: pairs.len(),
            live: pairs.len(),
            ..Store::EMPTY
        };
        let hash = scope.get(hash);
        set_store(scope, hash, &store);
    }
    scope.get(hash)
}

/// An empty Hash with room for `pairs`.
fn with_room(scope: &mut HandleScope<'_>, pairs: usize) -> Value {
    let class = class_handle(scope, Builtin::Hash);
    let hash = alloc_hash_object(scope, Some(class));
    if pairs > 0 {
        let entries = scope.alloc(None, Payload::Slots, slots_for(capacity_for(pairs)));
        let entries = scope.get(entries);
        scope.set_slot(hash, SLOT_ENTRIES, entries);
    }
    scope.get(hash)
}

/// The Hash of a literal's keys and values. `None` when Ruby has to make it,
/// from the start: no program's method has run yet.
fn literal(scope: &mut HandleScope<'_>, pairs: &[Value]) -> Option<Value> {
    let mut nested = scope.nested();
    let count = pairs.len() / 2;
    let hash = with_room(&mut nested, count);
    nested.root(hash);
    add_pairs(&mut nested, hash, pairs)
}

/// `Hash#__add_pairs__`: see [`HashOp::AddPairs`]. `None` when Ruby has to do
/// it, from the start: what was stored already is stored again as it was.
fn add_pairs(scope: &mut HandleScope<'_>, hash: Value, pairs: &[Value]) -> Option<Value> {
    let mut nested = scope.nested();
    for &held in pairs {
        if !held.is_immediate() {
            nested.root(held);
        }
    }
    for pair in pairs.chunks_exact(2) {
        let mut nested = nested.nested();
        let scope = &mut nested;
        let looked = look(scope, hash, pair[0], None, true)?;
        match looked.at()? {
            Some(at) => set_value_at(scope, &looked.store, at, pair[1]),
            None => store_new(scope, hash, pair[0], pair[1], &looked, true)?,
        }
    }
    Some(hash)
}

/// The Hash of a `**rest` parameter: see [`HashOp::Rest`]. The pairs stay
/// reachable through their Array, which the caller holds.
fn rest(scope: &mut HandleScope<'_>, pairs: Value) -> Option<Value> {
    let count = super::array_slice_of(scope, pairs)?.len();
    let mut nested = scope.nested();
    nested.root(pairs);
    let hash = with_room(&mut nested, count);
    nested.root(hash);
    for at in 0..count {
        let pair = *super::array_slice_of(&nested, pairs)?.get(at)?;
        let &[key, value] = super::array_slice_of(&nested, pair)? else {
            return None;
        };
        add_pairs(&mut nested, hash, &[key, value])?;
    }
    Some(hash)
}

/// The codes of the pairs from position `from` on that have none yet, those
/// before it having theirs. It stops at a key whose own `hash` has to be
/// asked, and answers its position: `core/hash.rb`'s `__take_codes__` does.
fn take_codes(
    scope: &mut HandleScope<'_>,
    hash: Value,
    store: &mut Store,
    from: usize,
    may_allocate: bool,
) -> Result<(), usize> {
    for at in from..store.end {
        let Some([Value::NIL, key, _]) = entry_at(scope, store.entries, at) else {
            continue;
        };
        if key != Value::UNDEF {
            let code = code_of(&mut scope.nested(), store.identity, key, may_allocate);
            scope.set_slot_of(store.entries, at * WIDTH + CODE, code.ok_or(at)?);
        }
    }
    store.uncoded = false;
    set_extent(scope, hash, store);
    Ok(())
}

/// Give `hash` a table from each code to its position, of 32-bit slots and at
/// most half full, so that a probe ends soon at an empty one. Its size is a
/// power of two, so the slot is a mask of the code ([`first_slot`]).
#[cold]
#[inline(never)]
fn build_table(scope: &mut HandleScope<'_>, hash: Value, store: &mut Store) {
    let mut nested = scope.nested();
    let scope = &mut nested;
    scope.root(hash);
    let size = (store.end * 2 + 2).next_power_of_two();
    let bytes = u32::try_from(size * 4).expect("a table of under 2^32 bytes");
    let table = scope.alloc(None, Payload::Bytes, bytes);
    store.table = scope.get(table);
    for at in store.start..store.end {
        let [code, key, _] = entry_at(scope, store.entries, at).expect("a pair in the list");
        if key != Value::UNDEF {
            file(scope, store, code, at);
        }
    }
    scope.set_slot_of(hash, SLOT_TABLE, store.table);
}

/// Put `code`'s `position` in the first slot for it that is free, or that a
/// hole still has: a key deleted and stored over and over, as a cache does with
/// one it uses, would otherwise fill the slots it is looked for in. The table
/// has room.
fn file(scope: &mut HandleScope<'_>, store: &Store, code: Value, position: usize) {
    let mask = scope.bytes_of(store.table).expect("a table").len() / 4 - 1;
    let mut slot = first_slot(scope, code, mask);
    let table = scope.bytes_of(store.table).expect("a table");
    let list = scope.slice_of(store.entries).expect("a list of pairs");
    loop {
        let held = table_slot(table, slot);
        if held == 0 || list[(held - 1) * WIDTH + KEY] == Value::UNDEF {
            break;
        }
        slot = (slot + 1) & mask;
    }
    let table = scope.bytes_mut_of(store.table).expect("a table");
    set_table_slot(table, slot, position);
}

/// A position in the pairs, as Ruby is given it.
fn position(at: usize) -> Value {
    Value::fixnum_in_range(at as i64)
}

/// `Hash#__append__`: file a pair `hash` has no key for, which every new key
/// goes through, and which a Hash that is being iterated refuses: the
/// iteration would go on into the pairs it adds. Its position goes into the
/// table while that stays half empty; past that the table is dropped, for the
/// next look-up to build one twice the size, which keeps a store amortised
/// O(1) (#729).
fn append(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
    code: Value,
) -> Result<(), Error> {
    let mut store = store_of(scope, hash).ok_or_else(not_a_hash)?;
    if store.iterations > 0 {
        return Err(Error::raise(
            "RuntimeError",
            "can't add a new key into hash during iteration",
        ));
    }
    if store.end == room(scope, &store) {
        let mut nested = scope.nested();
        for held in [key, value, code] {
            nested.root(held);
        }
        make_room(&mut nested, hash, &mut store);
    }
    let at = store.end;
    for (which, held) in [(CODE, code), (KEY, key), (VALUE, value)] {
        scope.set_slot_of(store.entries, at * WIDTH + which, held);
    }
    store.end += 1;
    store.live += 1;
    set_extent(scope, hash, &store);
    if store.table != Value::NIL {
        let slots = scope.bytes_of(store.table).map_or(0, <[u8]>::len) / 4;
        if store.end * 2 > slots {
            scope.set_immediate_slot_of(hash, SLOT_TABLE, Value::NIL);
        } else {
            file(scope, &store, code, at);
        }
    }
    Ok(())
}

fn not_a_hash() -> Error {
    Error::NoDispatch {
        op: "a Hash's look-up",
        operands: "an object that is not made as one",
    }
}

/// The value at a position a look-up has just answered.
#[inline]
fn value_at(scope: &HandleScope<'_>, store: &Store, at: usize) -> Option<Value> {
    scope
        .slice_of(store.entries)?
        .get(at * WIDTH + VALUE)
        .copied()
}

fn set_value_at(scope: &mut HandleScope<'_>, store: &Store, at: usize, value: Value) {
    scope.set_slot_of(store.entries, at * WIDTH + VALUE, value);
}

/// How many pairs the list has room for.
#[inline]
fn room(scope: &HandleScope<'_>, store: &Store) -> usize {
    scope.slice_of(store.entries).map_or(0, <[Value]>::len) / WIDTH
}

/// `Hash#[]=` for a key the Hash does not have: [`append`], of a frozen copy
/// for a String that is not frozen.
fn store_new(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
    looked: &Looked,
    may_allocate: bool,
) -> Option<()> {
    if !may_allocate && !(key.is_immediate() && looked.store.end < room(scope, &looked.store)) {
        return None;
    }
    let mut nested = scope.nested();
    let scope = &mut nested;
    let mut key = key;
    let code = match looked.code {
        Some(code) => code,
        None => code_of(scope, looked.store.identity, key, may_allocate)?,
    };
    if !looked.store.identity && !key.is_immediate() {
        let held = scope.root(key);
        if !scope.is_frozen(held) && heap_kind(scope, key) == Some(HeapKind::Str) {
            let string = scope.class_object(Builtin::String.id());
            if scope.class_object_of(key) != Some(string)
                || native_mask(scope, STRING_GUARD) & (1 << FREEZE_GUARD) == 0
            {
                return None;
            }
            key = dup_value(scope, key).ok()?;
            let copy = scope.root(key);
            scope.freeze(copy);
        }
    }
    append(scope, hash, key, value, code).ok()
}

impl HashOp {
    /// Whether a call with `argc` positional arguments may be answered where
    /// it stands.
    pub(super) fn has_light(self, argc: usize) -> bool {
        match self {
            HashOp::Get
            | HashOp::KeyP
            | HashOp::Index
            | HashOp::Delete
            | HashOp::Code
            | HashOp::Live
            | HashOp::Rest
            | HashOp::KeyAt
            | HashOp::ValueAt
            | HashOp::Cut
            | HashOp::Merge => argc == 1,
            HashOp::Set
            | HashOp::Seek
            | HashOp::Put
            | HashOp::Pair
            | HashOp::Fill
            | HashOp::TakeIn
            | HashOp::SetDefault => argc == 2,
            HashOp::Literal | HashOp::AddPairs => argc % 2 == 0,
            HashOp::Fetch => argc == 1 || argc == 2,
            HashOp::Same => argc == 3,
            HashOp::Column => argc == 1 || argc == 3,
            HashOp::Count
            | HashOp::EmptyP
            | HashOp::Shift
            | HashOp::Identity
            | HashOp::Iterate
            | HashOp::Iterated
            | HashOp::Iterating
            | HashOp::Keys
            | HashOp::Values
            | HashOp::Rows
            | HashOp::Dup
            | HashOp::Clone
            | HashOp::Copied
            | HashOp::Bare
            | HashOp::Compact
            | HashOp::Clear => argc == 0,
            HashOp::Next
            | HashOp::Uncoded
            | HashOp::FileCode
            | HashOp::Append
            | HashOp::ByIdentity => false,
        }
    }
}

/// The methods of `core/hash.rb` whose plain cases a call site answers.
pub(super) const SHORTCUTS: [(&str, HashOp); 14] = [
    ("[]", HashOp::Get),
    ("[]=", HashOp::Set),
    ("key?", HashOp::KeyP),
    ("fetch", HashOp::Fetch),
    ("delete", HashOp::Delete),
    ("shift", HashOp::Shift),
    ("__index__", HashOp::Index),
    ("keys", HashOp::Keys),
    ("values", HashOp::Values),
    ("to_a", HashOp::Rows),
    ("merge", HashOp::Merge),
    ("size", HashOp::Count),
    ("empty?", HashOp::EmptyP),
    ("compare_by_identity?", HashOp::Identity),
];

/// The answer of `op`'s method for the Hash `receiver`, under
/// [`super::native_light`]'s rules: `None`, with nothing changed that the
/// program could see, sends the call to the method in `core/hash.rb`.
///
/// Out of line, as the light forms beside it are.
#[inline(never)]
pub(super) fn light(
    scope: &mut HandleScope<'_>,
    plan: &NativePlan,
    op: HashOp,
    receiver: Value,
    args: &[Value],
    may_allocate: bool,
) -> Option<Value> {
    match (op, args) {
        (HashOp::Get, &[key]) => {
            let looked = look(scope, receiver, key, None, may_allocate)?;
            if let Some(at) = looked.at()? {
                return value_at(scope, &looked.store, at);
            }
            // `default(key)`, which a subclass or the program may have
            // written, and which runs a default block.
            let (default, is_proc) = default_of(scope, receiver)?;
            (!is_proc
                && plan.class == Builtin::Hash.id()
                && native_mask(scope, HASH_GUARD) & (1 << DEFAULT_GUARD) != 0)
                .then_some(default)
        }
        (HashOp::KeyP, &[key]) => {
            let looked = look(scope, receiver, key, None, may_allocate)?;
            Some(super::bool_value(looked.at()?.is_some()))
        }
        (HashOp::Fetch, &[key, ref default @ ..]) => {
            let looked = look(scope, receiver, key, None, may_allocate)?;
            match looked.at()? {
                Some(at) => value_at(scope, &looked.store, at),
                None => default.first().copied(),
            }
        }
        (HashOp::Index, &[key]) => {
            let looked = look(scope, receiver, key, None, may_allocate)?;
            Some(looked.at()?.map_or(Value::NIL, position))
        }
        (HashOp::Set, &[key, value]) => {
            if scope.is_frozen_or_chilled_of(receiver) {
                return None;
            }
            let looked = look(scope, receiver, key, None, may_allocate)?;
            match looked.at()? {
                Some(at) => set_value_at(scope, &looked.store, at, value),
                None => store_new(scope, receiver, key, value, &looked, may_allocate)?,
            }
            Some(value)
        }
        (HashOp::Delete, &[key]) if may_allocate => {
            if scope.is_frozen_or_chilled_of(receiver) {
                return None;
            }
            match look(scope, receiver, key, None, true)?.at()? {
                Some(at) => cut(scope, receiver, at),
                None => Some(Value::NIL),
            }
        }
        (HashOp::Shift, []) if may_allocate => {
            if scope.is_frozen_or_chilled_of(receiver) {
                return None;
            }
            let store = store_of(scope, receiver)?;
            let Some(first) = live_from(scope, &store, 0) else {
                return Some(Value::NIL);
            };
            let pair = pair_of(scope, &store, first)?;
            let mut nested = scope.nested();
            let pair = new_array(&mut nested, &pair);
            nested.root(pair);
            cut(&mut nested, receiver, first)?;
            Some(pair)
        }
        (HashOp::Keys, []) if may_allocate => column(scope, receiver, Column::Keys),
        (HashOp::Values, []) if may_allocate => column(scope, receiver, Column::Values),
        (HashOp::Rows, []) if may_allocate => rows(scope, receiver, PASS),
        (HashOp::Dup, []) if may_allocate => dup(scope, plan, receiver, COPY_DUP_GUARD),
        (HashOp::Clone, []) if may_allocate => {
            let plain = !scope.is_frozen_or_chilled_of(receiver)
                && !scope.classes().is_singleton(plan.class);
            plain.then(|| dup(scope, plan, receiver, COPY_CLONE_GUARD))?
        }
        (HashOp::Merge, &[other]) if may_allocate => merge(scope, receiver, other),
        (op, args) => primitive(scope, op, receiver, args, may_allocate),
    }
}

/// What is taken of each pair.
#[derive(Clone, Copy)]
enum Column {
    Keys,
    Values,
    /// A `[key, value]` of its own.
    Rows,
    /// The key and then the value.
    Both,
}

impl Column {
    fn of(which: Value) -> Option<Self> {
        Some(match which.as_fixnum()? {
            0 => Column::Keys,
            1 => Column::Values,
            2 => Column::Rows,
            3 => Column::Both,
            _ => return None,
        })
    }

    /// How many values it takes of a pair.
    fn each(self) -> usize {
        match self {
            Column::Keys | Column::Values => 1,
            Column::Rows | Column::Both => 2,
        }
    }
}

/// What `which` takes of the pairs at `places`, which are in the list, one
/// after the other: a row's key and value, for [`Column::Rows`].
fn taken_of(
    scope: &HandleScope<'_>,
    store: &Store,
    which: Column,
    places: std::ops::Range<usize>,
) -> Option<Vec<Value>> {
    if places.is_empty() {
        return Some(Vec::new());
    }
    let mut taken = Vec::with_capacity(places.len().min(store.live) * which.each());
    let dense = store.live == store.end - store.start;
    let list = scope
        .slice_of(store.entries)?
        .get(places.start * WIDTH..places.end * WIDTH)?
        .chunks_exact(WIDTH);
    let held = |entry: &&[Value]| entry[KEY] != Value::UNDEF;
    match which {
        // Most lists have no hole, and then nothing is asked of each pair.
        Column::Keys if dense => taken.extend(list.map(|entry| entry[KEY])),
        Column::Values if dense => taken.extend(list.map(|entry| entry[VALUE])),
        Column::Keys => taken.extend(list.filter(held).map(|entry| entry[KEY])),
        Column::Values => taken.extend(list.filter(held).map(|entry| entry[VALUE])),
        Column::Rows | Column::Both => {
            for entry in list.filter(held) {
                taken.extend([entry[KEY], entry[VALUE]]);
            }
        }
    }
    Some(taken)
}

/// An Array of what `which` takes of every pair, `None` when they are more
/// than one [`PASS`].
fn column(scope: &mut HandleScope<'_>, hash: Value, which: Column) -> Option<Value> {
    if let Column::Rows = which {
        return rows(scope, hash, PASS);
    }
    let store = store_of(scope, hash)?;
    if store.live > PASS {
        return None;
    }
    let taken = taken_of(scope, &store, which, store.start..store.end)?;
    Some(new_array(&mut scope.nested(), &taken))
}

/// An Array of a `[key, value]` for each pair, `None` when they are more than
/// `most`.
pub(super) fn rows(scope: &mut HandleScope<'_>, hash: Value, most: usize) -> Option<Value> {
    let store = store_of(scope, hash)?;
    if store.live > most {
        return None;
    }
    let mut nested = scope.nested();
    let list = new_array(&mut nested, &vec![Value::NIL; store.live]);
    nested.root(list);
    if store.live > 0 {
        // Its elements are the first of its storage, and nothing else has it.
        let storage = nested.slot_of(list, super::ARRAY_STORAGE);
        let mut to = 0;
        for at in store.start..store.end {
            if let Some(pair) = pair_of(&nested, &store, at) {
                let pair = new_array(&mut nested.nested(), &pair);
                nested.set_slot_of(storage, to, pair);
                to += 1;
            }
        }
    }
    Some(list)
}

/// `Hash#__column__`: see [`HashOp::Column`].
fn push_column(
    scope: &mut HandleScope<'_>,
    hash: Value,
    which: Column,
    out: Value,
    from: usize,
) -> Option<Value> {
    let store = store_of(scope, hash)?;
    let mut nested = scope.nested();
    let out = nested.root(out);
    let end = store.end.min(from + PASS);
    let places = from.max(store.start).min(end)..end;
    // Each is reachable from the Hash meanwhile.
    let taken = taken_of(&nested, &store, which, places)?;
    let rows = matches!(which, Column::Rows);
    let (_, length) = array_window(&mut nested, out);
    if length == 0 {
        // Room for every pair, made once.
        let room = store.live * if rows { 1 } else { which.each() };
        let storage = nested.alloc_slots(None, &[], u32::try_from(room).ok()?);
        let storage = nested.get(storage);
        nested.set_slot(out, super::ARRAY_STORAGE, storage);
    }
    let count = if rows { taken.len() / 2 } else { taken.len() };
    // The Hash may have grown between two passes.
    array_reserve(&mut nested, out, length + count);
    let (head, _) = array_window(&mut nested, out);
    let storage = nested.slot(out, super::ARRAY_STORAGE);
    let to = head + length;
    if rows {
        for (at, row) in taken.chunks_exact(2).enumerate() {
            let row = new_array(&mut nested.nested(), row);
            nested.set_slot_of(storage, to + at, row);
        }
    } else {
        for (at, &value) in taken.iter().enumerate() {
            nested.set_slot_of(storage, to + at, value);
        }
    }
    array_set_window(&mut nested, out, head, length + count);
    Some(if end < store.end {
        position(end)
    } else {
        Value::NIL
    })
}

/// Give `hash`, which may be anything's copy but is not iterated, a copy of
/// the pairs of `theirs`, with their codes and, if `table`, the table over
/// them. What it had goes once the copy is made.
fn take_store(scope: &mut HandleScope<'_>, hash: Value, theirs: &Store, table: bool) -> Option<()> {
    let mut nested = scope.nested();
    let scope = &mut nested;
    scope.root(hash);
    // The Hash they are of may be `hash`, or let go of them meanwhile.
    scope.root(theirs.entries);
    scope.root(theirs.table);
    let mut store = Store {
        iterations: 0,
        live: theirs.live,
        identity: theirs.identity,
        uncoded: theirs.uncoded,
        entries: Value::NIL,
        ..store_of(scope, hash)?
    };
    store.renumber(theirs.live);
    if theirs.live > 0 {
        let entries = packed(scope, theirs, capacity_for(theirs.live));
        store.entries = scope.get(entries);
    }
    if table && theirs.live == theirs.end && theirs.table != Value::NIL {
        let len = scope.bytes_of(theirs.table)?.len();
        let copy = scope.alloc(None, Payload::Bytes, u32::try_from(len).ok()?);
        store.table = scope.get(copy);
        scope.copy_bytes_of(theirs.table, 0, store.table, 0, len);
    }
    set_store(scope, hash, &store);
    Some(())
}

/// `Hash#__fill__`: see [`HashOp::Fill`].
fn fill(scope: &mut HandleScope<'_>, hash: Value, other: Value, default: bool) -> Option<Value> {
    let theirs = store_of(scope, other)?;
    take_store(scope, hash, &theirs, true)?;
    if default {
        let (mine, theirs) = (default_of(scope, hash)?, default_of(scope, other)?);
        set_default(scope, hash, mine, theirs).ok()?;
    }
    Some(hash)
}

/// Set a default that `mine` is not. The instance variables are only made for
/// a Hash that has one.
fn set_default(
    scope: &mut HandleScope<'_>,
    hash: Value,
    mine: (Value, bool),
    (default, is_proc): (Value, bool),
) -> Result<(), Error> {
    if mine != (default, is_proc) {
        let [named_default, named_is_proc] = *crate::shared::symbols::hash_ivars();
        ivar_set(scope, hash, named_default, default)?;
        ivar_set(scope, hash, named_is_proc, super::bool_value(is_proc))?;
    }
    Ok(())
}

/// `copy`, just made of a Hash by [`dup_cell`], as CRuby's allocator leaves
/// one: with no pair and no default. `initialize_copy` gives it those, and
/// a class's own may not.
pub(super) fn without_default(scope: &mut HandleScope<'_>, copy: Value) -> Result<(), Error> {
    let mut nested = scope.nested();
    nested.root(copy);
    let held = default_of(&mut nested, copy).ok_or_else(not_a_hash)?;
    set_default(&mut nested, copy, held, (Value::NIL, false))
}

/// `Hash#__copied__`: CRuby's `rb_hash_dup`, without a subclass's own
/// `initialize_copy`.
fn copied(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let theirs = store_of(scope, hash)?;
    let mut nested = scope.nested();
    let copy = dup_cell(&mut nested, hash).ok()?;
    nested.root(copy);
    take_store(&mut nested, copy, &theirs, true)?;
    Some(copy)
}

/// `Hash#__bare__`: see [`HashOp::Bare`].
fn bare(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let theirs = store_of(scope, hash)?;
    let mut nested = scope.nested();
    let class = class_handle(&mut nested, Builtin::Hash);
    let copy = alloc_hash_object(&mut nested, Some(class));
    let copy = nested.get(copy);
    take_store(&mut nested, copy, &theirs, false)?;
    Some(copy)
}

/// `Kernel#dup`, or `clone`, of a Hash whose `initialize_dup`, or
/// `initialize_clone` as `hook` says, and `initialize_copy` are the core
/// library's, and that has no finalizer to copy.
fn dup(scope: &mut HandleScope<'_>, plan: &NativePlan, hash: Value, hook: usize) -> Option<Value> {
    for guard in [hook, COPY_GUARD] {
        let [hook, _] = scope.classes().sealed_operator(HASH_GUARD, guard);
        let (hook, body) = hook?;
        if scope.lookup_method(plan.class, hook)?.body != body {
            return None;
        }
    }
    {
        let mut nested = scope.nested();
        let handle = nested.root(hash);
        if !nested.finalizers(handle).is_empty() {
            return None;
        }
    }
    copied(scope, hash)
}

/// `Hash#merge` of one Hash, when its pairs are few and the VM can store them
/// all. What it has made is dropped when not.
fn merge(scope: &mut HandleScope<'_>, hash: Value, other: Value) -> Option<Value> {
    if !super::is_builtin(scope, other, Builtin::Hash) {
        return None;
    }
    let end = store_of(scope, other)?.end;
    if end > PASS {
        return None;
    }
    let copy = copied(scope, hash)?;
    let mut nested = scope.nested();
    nested.root(copy);
    (take_in(&mut nested, copy, other, 0)? == end).then_some(copy)
}

/// Whether the code `key` was stored under is the one it has now: no program's
/// `hash` says it, and nothing has changed it since. A String is stored as a
/// frozen copy, but one of a subclass as it is, so that one may have changed
/// and been frozen afterwards.
fn settled(scope: &HandleScope<'_>, key: Value) -> bool {
    key.is_immediate()
        || (scope.is_frozen_or_chilled_of(key)
            && scope.class_object_of(key) == Some(scope.class_object(Builtin::String.id())))
}

/// The code `theirs` keeps the key at `at` under, for a look-up in `mine`, if
/// it is the same there.
fn known_code(
    scope: &HandleScope<'_>,
    (mine, theirs): (&Store, &Store),
    at: usize,
    key: Value,
) -> Option<Value> {
    if mine.identity != theirs.identity || !(mine.identity || settled(scope, key)) {
        return None;
    }
    let [code, ..] = entry_at(scope, theirs.entries, at)?;
    (code != Value::NIL).then_some(code)
}

/// `Hash#__take_in__`: see [`HashOp::TakeIn`]. It stops at the first pair
/// Ruby has to store: of a key with a `hash` or `eql?` of its own, or one
/// that is refused.
fn take_in(scope: &mut HandleScope<'_>, hash: Value, other: Value, from: usize) -> Option<usize> {
    let mine = store_of(scope, hash)?;
    let theirs = store_of(scope, other)?;
    if scope.is_frozen_or_chilled_of(hash) {
        return Some(from);
    }
    // All of them, as they are: into an empty Hash that files them the same.
    if mine.live == 0
        && mine.iterations == 0
        && mine.identity == theirs.identity
        && (theirs.start..theirs.end).all(|at| {
            pair_of(scope, &theirs, at)
                .is_none_or(|[key, _]| theirs.identity || settled(scope, key))
        })
    {
        take_store(scope, hash, &theirs, true)?;
        return Some(theirs.end);
    }
    let end = theirs.end.min(from + PASS);
    for at in from..end {
        let Some([key, value]) = pair_of(scope, &theirs, at) else {
            continue;
        };
        let mut nested = scope.nested();
        let scope = &mut nested;
        let code = known_code(scope, (&mine, &theirs), at, key);
        let stored = look(scope, hash, key, code, true).and_then(|looked| {
            match looked.at()? {
                Some(at) => {
                    set_value_at(scope, &looked.store, at, value);
                    Some(())
                }
                // A key changed since it was stored: refused, as by any Hash
                // that is being iterated.
                None if hash == other => None,
                None => store_new(scope, hash, key, value, &looked, true),
            }
        });
        if stored.is_none() {
            return Some(at);
        }
    }
    Some(end.max(from))
}

/// `Hash#__same__`: see [`HashOp::Same`]. Two empty Hashes are equal whatever
/// their comparison, and two others only when it is the same.
fn same(
    scope: &mut HandleScope<'_>,
    hash: Value,
    other: Value,
    strict: bool,
    from: usize,
) -> Option<Value> {
    let mine = store_of(scope, hash)?;
    let theirs = store_of(scope, other)?;
    if from == 0
        && (mine.live != theirs.live || (mine.live > 0 && mine.identity != theirs.identity))
    {
        return Some(Value::FALSE);
    }
    let end = mine.end.min(from + PASS);
    let mut by_identity = None;
    for at in from..end {
        let Some([key, value]) = pair_of(scope, &mine, at) else {
            continue;
        };
        let mut nested = scope.nested();
        let scope = &mut nested;
        let code = known_code(scope, (&theirs, &mine), at, key);
        let Some(looked) = look(scope, other, key, code, true) else {
            return Some(position(at));
        };
        let held = match looked.at() {
            Some(Some(held)) => held,
            Some(None) => return Some(Value::FALSE),
            None => return Some(position(at)),
        };
        let held = value_at(scope, &looked.store, held)?;
        let equal = if held == value {
            Some(true)
        } else if strict {
            eql(scope, value, held)
        } else {
            array_calls::equal(scope, value, held, &mut by_identity, true)
        };
        match equal {
            Some(true) => {}
            Some(false) => return Some(Value::FALSE),
            None => return Some(position(at)),
        }
    }
    Some(if end == mine.end {
        Value::TRUE
    } else {
        position(end)
    })
}

/// `value.eql?(other)` for two that are not one object, when the core
/// library's says so.
fn eql(scope: &mut HandleScope<'_>, value: Value, other: Value) -> Option<bool> {
    if value.as_fixnum().is_some() {
        return (native_mask(scope, 0) & (1 << EQL_GUARD) != 0).then_some(false);
    }
    if value.is_immediate() && !value.is_flonum() {
        return Some(false);
    }
    let plain = plain(scope, value)?;
    core_eql(scope, value, plain, other)
}

/// Leave a hole at `at`, where there is a pair.
fn dig(scope: &mut HandleScope<'_>, store: &mut Store, at: usize) {
    for (which, held) in HOLE.into_iter().enumerate() {
        scope.set_immediate_slot_of(store.entries, at * WIDTH + which, held);
    }
    store.live -= 1;
    if at == store.start {
        store.start = live_from(scope, store, at).unwrap_or(store.end);
    }
}

/// `Hash#__cut__(at)`: the Hash without the pair at `at`, whose value it
/// answers, or nil for none.
fn cut(scope: &mut HandleScope<'_>, hash: Value, at: usize) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    let Some([_, gone]) = pair_of(scope, &store, at) else {
        return Some(Value::NIL);
    };
    dig(scope, &mut store, at);
    set_extent(scope, hash, &store);
    let mut nested = scope.nested();
    nested.root(gone);
    tidy(&mut nested, hash, &mut store);
    Some(gone)
}

/// `Hash#__compact__`: see [`HashOp::Compact`].
fn compact(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    let before = store.live;
    for at in store.start..store.end {
        if let Some([_, Value::NIL]) = pair_of(scope, &store, at) {
            dig(scope, &mut store, at);
        }
    }
    if store.live != before {
        set_extent(scope, hash, &store);
        tidy(scope, hash, &mut store);
    }
    Some(position(before - store.live))
}

/// `Hash#__clear__`. An iteration under way finds holes up to where the pairs
/// ended.
fn clear(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    store.entries = Value::NIL;
    store.table = Value::NIL;
    store.live = 0;
    store.start = store.end;
    if store.iterations == 0 {
        store.renumber(0);
    }
    set_store(scope, hash, &store);
    Some(hash)
}

/// `Hash#__by_identity__`: every code is taken afresh, as one.
fn by_identity(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    store.identity = true;
    store.uncoded = false;
    store.table = Value::NIL;
    for at in store.start..store.end {
        if let Some([key, _]) = pair_of(scope, &store, at) {
            scope.set_immediate_slot_of(store.entries, at * WIDTH + CODE, identity_code(key));
        }
    }
    set_store(scope, hash, &store);
    Some(hash)
}

/// `hash[key] = value` for a frozen String the Hash does not have, by the VM
/// itself, once [`fetch`] has said so. `None` with nothing changed when it is
/// Ruby's to do.
pub(super) fn add(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
) -> Option<()> {
    if scope.is_frozen_or_chilled_of(hash) {
        return None;
    }
    let looked = look(scope, hash, key, None, true)?;
    match looked.found {
        Found::Absent => store_new(scope, hash, key, value, &looked, true),
        Found::At(_) | Found::Ask(..) => None,
    }
}

/// `hash[key] = value` for a key the Hash has. `None` as for [`add`].
pub(super) fn replace(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
) -> Option<()> {
    let looked = look(scope, hash, key, None, true)?;
    let at = looked.at()??;
    set_value_at(scope, &looked.store, at, value);
    Some(())
}

/// A place that Ruby is to hold while it calls the program: a position, the
/// stamp that says whether it still names the same pair, and how far past it
/// the `end` of a scan is, 0 for a probe. Told from a plain position by being
/// less than -1.
fn place(store: &Store, at: usize, end: usize) -> Value {
    let ahead = (end - at).min((1 << AHEAD_BITS) - 1) as u64;
    let word = (store.stamp << POSITION_BITS | at as u64) << AHEAD_BITS | ahead;
    Value::fixnum_in_range(-2 - word as i64)
}

/// The position of a [`place`] and its scan's end, and `None` when it names
/// another pair now.
fn placed(store: &Store, place: i64) -> Option<(usize, usize)> {
    let word = u64::try_from(-2 - place).ok()?;
    let at = (word >> AHEAD_BITS & POSITION_MASK) as usize;
    let end = match word & ((1 << AHEAD_BITS) - 1) {
        0 => usize::MAX,
        ahead => at + ahead as usize,
    };
    (word >> (AHEAD_BITS + POSITION_BITS) == store.stamp).then_some((at, end))
}

/// What a look-up answers Ruby: the key's position, nil when it is not there,
/// a [`place`] when the pair there is one only `key.eql?` can tell, and -1
/// when codes have to be taken in Ruby first.
fn answer(looked: Option<Looked>, may_allocate: bool) -> Option<Value> {
    Some(match looked {
        Some(looked) => match looked.found {
            Found::At(at) => position(at),
            Found::Absent => Value::NIL,
            Found::Ask(at, end) => place(&looked.store, at, end),
        },
        None if may_allocate => Value::fixnum_in_range(-1),
        None => return None,
    })
}

/// `Hash#__next__`: see [`HashOp::Next`].
fn next(
    scope: &mut HandleScope<'_>,
    hash: Value,
    [key, code, asked, equal]: [Value; 4],
) -> Option<Value> {
    let store = store_of(scope, hash)?;
    let past = placed(&store, asked.as_fixnum()?);
    if let Some((at, _)) = past
        && equal.is_truthy()
    {
        return Some(position(at));
    }
    answer(find(scope, hash, key, code, past, true), true)
}

/// `Hash#__uncoded__`: see [`HashOp::Uncoded`].
fn uncoded(scope: &mut HandleScope<'_>, hash: Value, after: Value) -> Option<Value> {
    let mut store = store_of(scope, hash)?;
    if !store.uncoded {
        return Some(Value::NIL);
    }
    let after = after.as_fixnum().and_then(|after| placed(&store, after));
    let from = after.map_or(store.start, |(at, _)| at);
    let first = take_codes(scope, hash, &mut store, from, true).err();
    Some(first.map_or(Value::NIL, |at| place(&store, at, at)))
}

/// A [`HashOp`] called as a method, by `core/hash.rb` alone.
///
/// An error for what [`asking`] has a method for says that it is wanted.
pub(super) fn call(
    scope: &mut HandleScope<'_>,
    op: HashOp,
    receiver: Value,
    args: &[Value],
) -> Result<Value, Error> {
    if let (HashOp::Append, &[key, value, code]) = (op, args) {
        append(scope, receiver, key, value, code)?;
        return Ok(value);
    }
    primitive(scope, op, receiver, args, true).ok_or_else(not_a_hash)
}

/// The method of `core/hash.rb` that does what `op` leaves to Ruby.
pub(super) fn asking(op: HashOp) -> Option<&'static str> {
    Some(match op {
        HashOp::Literal => "__new_hash_asking__",
        HashOp::Rest => "__hash_of_rest_asking__",
        HashOp::AddPairs => "__add_pairs_asking__",
        _ => return None,
    })
}

/// What `core/hash.rb` calls by name, and may be answered where it stands.
/// `None` for any other, for what is not a Hash's, and for what would allocate
/// without leave.
fn primitive(
    scope: &mut HandleScope<'_>,
    op: HashOp,
    hash: Value,
    args: &[Value],
    may_allocate: bool,
) -> Option<Value> {
    let index = |at: Value| at.as_fixnum().and_then(|at| usize::try_from(at).ok());
    Some(match (op, args) {
        (HashOp::Count, []) => position(store_of(scope, hash)?.live),
        (HashOp::EmptyP, []) => super::bool_value(store_of(scope, hash)?.live == 0),
        (HashOp::Identity, []) => super::bool_value(store_of(scope, hash)?.identity),
        (HashOp::Iterating, []) => super::bool_value(store_of(scope, hash)?.iterations > 0),
        (HashOp::Iterate, []) => iterate(scope, hash)?,
        (HashOp::Iterated, []) => iterated(scope, hash, may_allocate)?,
        (HashOp::Live, &[at]) => {
            let store = store_of(scope, hash)?;
            live_from(scope, &store, index(at)?).map_or(Value::NIL, position)
        }
        (HashOp::KeyAt | HashOp::ValueAt, &[at]) => {
            let store = store_of(scope, hash)?;
            let at = match at.as_fixnum()? {
                at if at < 0 => placed(&store, at).map(|(at, _)| at),
                at => usize::try_from(at).ok(),
            };
            let [key, value] = at
                .and_then(|at| pair_of(scope, &store, at))
                .unwrap_or([Value::NIL; 2]);
            if let HashOp::KeyAt = op { key } else { value }
        }
        (HashOp::Put, &[at, value]) => {
            let (store, at) = (store_of(scope, hash)?, index(at)?);
            if pair_of(scope, &store, at).is_some() {
                set_value_at(scope, &store, at, value);
            }
            Value::NIL
        }
        (HashOp::Code, &[key]) => {
            if store_of(scope, hash)?.identity {
                identity_code(key)
            } else {
                key_code(scope, key).unwrap_or(Value::NIL)
            }
        }
        (HashOp::Seek, &[key, code]) => answer(
            look(scope, hash, key, Some(code), may_allocate),
            may_allocate,
        )?,
        (HashOp::Pair, &[at, row]) if !row.is_immediate() => {
            let (store, at) = (store_of(scope, hash)?, index(at)?);
            match pair_of(scope, &store, at) {
                Some([key, value]) => {
                    let held = scope.slot_of(row, super::ARRAY_STORAGE);
                    scope.set_slot_of(held, 0, key);
                    scope.set_slot_of(held, 1, value);
                    row
                }
                None if at < store.end => Value::FALSE,
                None => Value::NIL,
            }
        }
        // All the others may allocate.
        _ if !may_allocate => return None,
        (HashOp::Literal, pairs) => literal(scope, pairs)?,
        (HashOp::Rest, &[pairs]) => rest(scope, pairs)?,
        (HashOp::AddPairs, pairs) => add_pairs(scope, hash, pairs)?,
        (HashOp::SetDefault, &[default, is_proc]) => {
            let mine = default_of(scope, hash)?;
            set_default(scope, hash, mine, (default, is_proc.is_truthy())).ok()?;
            Value::NIL
        }
        (HashOp::Pair, &[at, _]) => {
            let (store, at) = (store_of(scope, hash)?, index(at)?);
            match pair_of(scope, &store, at) {
                Some(pair) => new_array(&mut scope.nested(), &pair),
                None if at < store.end => Value::FALSE,
                None => Value::NIL,
            }
        }
        (HashOp::Cut, &[at]) => cut(scope, hash, index(at)?)?,
        (HashOp::Column, &[which]) => column(scope, hash, Column::of(which)?).unwrap_or(Value::NIL),
        (HashOp::Column, &[which, out, at]) => {
            push_column(scope, hash, Column::of(which)?, out, index(at)?)?
        }
        (HashOp::Copied, []) => copied(scope, hash)?,
        (HashOp::Bare, []) => bare(scope, hash)?,
        (HashOp::Fill, &[other, default]) => fill(scope, hash, other, default.is_truthy())?,
        (HashOp::TakeIn, &[other, at]) => position(take_in(scope, hash, other, index(at)?)?),
        (HashOp::Same, &[other, strict, at]) => {
            same(scope, hash, other, strict.is_truthy(), index(at)?)?
        }
        (HashOp::Compact, []) => compact(scope, hash)?,
        (HashOp::Clear, []) => clear(scope, hash)?,
        (HashOp::ByIdentity, []) => by_identity(scope, hash)?,
        (HashOp::Next, &[key, code, asked, equal]) => next(scope, hash, [key, code, asked, equal])?,
        (HashOp::Uncoded, &[after]) => uncoded(scope, hash, after)?,
        (HashOp::FileCode, &[asked, code]) => {
            let store = store_of(scope, hash)?;
            if let Some((at, _)) = placed(&store, asked.as_fixnum()?)
                && pair_of(scope, &store, at).is_some()
            {
                scope.set_slot_of(store.entries, at * WIDTH + CODE, code);
            }
            Value::NIL
        }
        _ => return None,
    })
}
