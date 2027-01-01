//! A `Hash`'s look-up and store, and the passes over all its pairs (#131).
//!
//! `core/hash.rb` says what a Hash is: `@__pairs__`, the ordered truth, with
//! each key's code in `@__hashes__` and the index from code to position in
//! `@__table__`. This is the walk over those three, the copies, comparisons and
//! filters that go over every pair ([`whole`]), and the methods that a call
//! site answers without a frame when the whole answer is here ([`light`]).
//!
//! Nothing in here calls Ruby. A key is compared here when it is the very
//! object stored, when the hash compares by identity, or when it is a String,
//! a Float or an Integer whose `eql?` is still the core library's; any other
//! key with a matching code is Ruby's to ask, with `eql?`, and the walk says
//! where it stopped so that the asking goes on from there. So a program's own
//! `hash` and `eql?` run as often, and in the order, that `core/hash.rb` alone
//! would run them.

use super::{
    ARRAY_LENGTH, ARRAY_LENGTH_BITS, ARRAY_STORAGE, Error, HeapKind, SLOT_IVARS, alloc_hash_object,
    array_calls, array_elements_of, array_get, array_len, array_push, array_set, array_slice_of,
    class_handle, class_of, dup_cell, dup_value, hash_value, heap_kind, ivar_set, known_class_of,
    native_mask, new_array,
};
use crate::callcache::NativePlan;
use crate::class::{
    ARRAY_GUARD, Builtin, HASH_GUARD, Method, OBJECT_GUARD, STRING_GUARD, Visibility,
};
use crate::heap::{Handle, HandleScope};
use crate::method::{Definition, HashOp, Native};
use crate::shape::ShapeId;
use crate::value::Value;

/// The most pairs a Hash is scanned for rather than given a table:
/// `core/hash.rb`'s `__find__` says why.
const SCANNED: usize = 16;

/// `eql?`'s number among the sealed operators of String, Integer and Float, and
/// `String#freeze`'s, which a key stored as a copy is sent.
pub(super) const EQL_GUARD: usize = super::CASE_GUARD + 1;
pub(super) const FREEZE_GUARD: usize = EQL_GUARD + 1;
/// `Array#[]=`'s among `Array`'s, which writes a pair's new value.
pub(super) const STORE_GUARD: usize = super::CASE_GUARD + 1;
/// `Hash#default`'s among `Hash`'s.
pub(super) const DEFAULT_GUARD: usize = 0;
/// `Hash#initialize_copy`'s, and those of the `initialize_dup` and the
/// `initialize_clone` a Hash inherits.
pub(super) const COPY_GUARD: usize = DEFAULT_GUARD + 1;
pub(super) const COPY_DUP_GUARD: usize = COPY_GUARD + 1;
pub(super) const COPY_CLONE_GUARD: usize = COPY_GUARD + 2;

/// The most pairs one call here copies, stores or compares: a few
/// milliseconds' work. `core/hash.rb` goes over a larger Hash in a loop of
/// such passes, and between two of them other threads run and interrupts
/// arrive.
const PASS: usize = 10_000;

/// The instance variables of `core/hash.rb`, nil for one the Hash does not
/// have yet.
struct Parts {
    pairs: Value,
    hashes: Value,
    table: Value,
    identity: bool,
    default: Value,
    default_is_proc: bool,
}

/// The slot that counts the iterations of a Hash that are under way, CRuby's
/// `iter_lev`: nil when there is none. It is the VM's, so no reflection, copy
/// or dump of a Hash can show it, and it is beside the instance variables, in
/// room the cell has anyway.
const SLOT_ITERATIONS: usize = SLOT_IVARS + 1;

/// How many iterations of `hash` are under way.
fn iterations(scope: &HandleScope<'_>, hash: Value) -> i64 {
    scope
        .slots_of::<{ SLOT_ITERATIONS + 1 }>(hash)
        .and_then(|slots| slots[SLOT_ITERATIONS].as_fixnum())
        .unwrap_or(0)
}

/// `Hash#__iterate__`: count an iteration that begins, and whether it was
/// counted. A frozen Hash is not written, as in CRuby's `rb_hash_foreach`: it
/// takes no key anyway, and other Ractors may be reading it.
fn iterate(scope: &mut HandleScope<'_>, hash: Value) -> bool {
    if scope.is_frozen_or_chilled_of(hash) {
        return false;
    }
    set_iterations(scope, hash, iterations(scope, hash) + 1);
    true
}

fn set_iterations(scope: &mut HandleScope<'_>, hash: Value, count: i64) {
    let count = if count > 0 {
        Value::fixnum(count).unwrap_or(Value::NIL)
    } else {
        Value::NIL
    };
    scope.set_slot_of(hash, SLOT_ITERATIONS, count);
}

/// `copy` has just been made of a Hash, whose iterations are not its own.
pub(crate) fn not_iterated<'h>(scope: &mut HandleScope<'h>, copy: Handle<'h>) {
    scope.set_slot(copy, SLOT_ITERATIONS, Value::NIL);
}

/// `None` for an object that does not keep its instance variables where a
/// Hash does.
fn parts_of(scope: &mut HandleScope<'_>, hash: Value) -> Option<Parts> {
    if hash.is_immediate() {
        return None;
    }
    let mut nested = scope.nested();
    let handle = nested.root(hash);
    let shape = nested.shape(handle);
    if shape == ShapeId::NONE || nested.has_side_ivars(handle) {
        return None;
    }
    let at = nested
        .shapes()
        .indices_of(shape, crate::shared::symbols::hash_ivars());
    let held = nested.slice_of(nested.slot(handle, SLOT_IVARS))?;
    let [pairs, hashes, table, identity, default, default_is_proc] = at.map(|index| {
        index
            .and_then(|index| held.get(usize::from(index)).copied())
            .unwrap_or(Value::NIL)
    });
    Some(Parts {
        pairs,
        hashes,
        table,
        identity: identity.is_truthy(),
        default,
        default_is_proc: default_is_proc.is_truthy(),
    })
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

/// `key.__object_id__`, a key's code under `compare_by_identity`, when it is
/// a fixnum.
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
        return small_object_id(key);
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
    /// The key, at this position in the pairs.
    At(usize),
    Absent,
    /// A key with this code that only the program's `eql?` can compare. For a
    /// scan the position in the pairs, and with a table the slot.
    Ask(usize),
}

/// Where a walk begins.
enum From {
    /// Where the key's code does.
    Start,
    /// After the pair at this position, which a walk over what may have been
    /// another table named.
    Past(usize),
    /// At this position in the pairs for a scan, or slot of the table.
    Place(usize),
}

/// The walk: a probe of the table `index`, or a scan of the codes when that
/// is how many pairs to scan.
fn walk(
    scope: &mut HandleScope<'_>,
    [pairs, hashes, index]: [Value; 3],
    identity: bool,
    key: Value,
    code: Value,
    from: From,
) -> Option<Found> {
    let count = index.as_fixnum().and_then(|n| usize::try_from(n).ok());
    let probing = count.is_none();
    let mask = match count {
        Some(_) => 0,
        None => array_elements_of(scope, index)?.len().checked_sub(1)?,
    };
    let mut place = match from {
        From::Place(place) if probing => place & mask,
        From::Place(place) => place,
        From::Past(at) if !probing => at + 1,
        From::Start if !probing => 0,
        From::Start | From::Past(_) => first_slot(scope, code, mask),
    };
    if probing && let From::Past(at) = from {
        let table = array_elements_of(scope, index)?;
        while table[place] != Value::NIL {
            let passed = table[place] == position(at);
            place = (place + 1) & mask;
            if passed {
                break;
            }
        }
    }
    // Whether `eql?` is answered here, worked out at the first candidate.
    let mut asked = None;
    loop {
        // To the next candidate, over slices nothing can move meanwhile.
        let codes = array_elements_of(scope, hashes)?;
        let candidate = |held: Value| held == code || !(held.is_immediate() || code.is_immediate());
        let at = if probing {
            let table = array_elements_of(scope, index)?;
            loop {
                let Some(at) = table[place].as_fixnum() else {
                    return Some(Found::Absent);
                };
                let at = at as usize;
                if codes.get(at).is_some_and(|&held| candidate(held)) {
                    break at;
                }
                place = (place + 1) & mask;
            }
        } else {
            let end = count.unwrap_or(0).min(codes.len());
            match codes[place.min(end)..end]
                .iter()
                .position(|&held| candidate(held))
            {
                Some(ahead) => place += ahead,
                None => return Some(Found::Absent),
            }
            place
        };
        let held = codes[at];
        if held == code || same_code(scope, held, code) {
            let Some(&pair) = array_elements_of(scope, pairs)?.get(at) else {
                return Some(Found::Ask(place));
            };
            let stored = array_elements_of(scope, pair)?
                .first()
                .copied()
                .unwrap_or(Value::NIL);
            if identity || stored == key {
                return Some(Found::At(at));
            }
            let plain = *asked.get_or_insert_with(|| plain(scope, key));
            match plain.and_then(|plain| core_eql(scope, key, plain, stored)) {
                Some(true) => return Some(Found::At(at)),
                Some(false) => {}
                None => return Some(Found::Ask(place)),
            }
        }
        place += 1;
        if probing {
            place &= mask;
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

/// A key looked for in a Hash: the Hash's parts, the key's code, and what
/// the walk found, with the position in the pairs for an [`Found::Ask`].
struct Looked {
    parts: Parts,
    code: Value,
    found: Found,
}

impl Looked {
    /// The key's position if it is there, and `None` when it is Ruby's to
    /// say.
    fn at(&self) -> Option<Option<usize>> {
        match self.found {
            Found::At(at) => Some(Some(at)),
            Found::Absent => Some(None),
            Found::Ask(_) => None,
        }
    }
}

/// Look `key` up in `hash`, whose code is `given` when the caller has taken
/// it. The codes of a Hash the VM built, or a copy, and the table of one
/// past [`SCANNED`] pairs are made first when they are missing, as
/// `core/hash.rb` makes them, which takes leave to allocate.
///
/// `None` when it is Ruby's to answer. The program can then have seen
/// nothing: at most those two were made, which `core/hash.rb` would have
/// made next.
fn look(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    given: Option<Value>,
    storing: bool,
    may_allocate: bool,
) -> Option<Looked> {
    let mut parts = parts_of(scope, hash)?;
    let code = match given {
        Some(code) => code,
        None => code_of(scope, parts.identity, key, may_allocate)?,
    };
    let count = array_slice_of(scope, parts.pairs)?.len();
    if count == 0 {
        return Some(Looked {
            parts,
            code,
            found: Found::Absent,
        });
    }
    let frozen = {
        let mut nested = scope.nested();
        let handle = nested.root(hash);
        nested.is_frozen(handle)
    };
    if parts.hashes == Value::NIL {
        // Keyword arguments, mostly: Symbols, which no `hash` or `eql?` is
        // asked about and whose codes never change, so a look-up needs none.
        if !storing
            && key.is_immediate()
            && count <= SCANNED
            && let Some(at) = scan_immediates(scope, parts.pairs, key)
        {
            let found = at.map_or(Found::Absent, Found::At);
            return Some(Looked { parts, code, found });
        }
        if frozen || !may_allocate {
            return None;
        }
        parts.hashes = codes_of(scope, hash, &parts)?;
    }
    if parts.table == Value::NIL && count > SCANNED && !frozen {
        if !may_allocate {
            return None;
        }
        parts.table = {
            let mut nested = scope.nested();
            let table = index_codes(&mut nested, parts.hashes)?;
            ivar_set(&mut nested, hash, name(2), table).ok()?
        };
    }
    let index = if parts.table == Value::NIL {
        position(count)
    } else {
        parts.table
    };
    let found = walk(
        &mut scope.nested(),
        [parts.pairs, parts.hashes, index],
        parts.identity,
        key,
        code,
        From::Start,
    )?;
    let found = match found {
        Found::Ask(slot) if parts.table != Value::NIL => {
            let at = array_slice_of(scope, parts.table)?.get(slot)?.as_fixnum()?;
            Found::Ask(usize::try_from(at).ok()?)
        }
        found => found,
    };
    Some(Looked { parts, code, found })
}

/// What `hash` has under the String `key`, `Some(None)` when it has no such
/// key: a look-up by the VM itself. `None` when it is Ruby's to answer.
pub(super) fn fetch(scope: &mut HandleScope<'_>, hash: Value, key: Value) -> Option<Option<Value>> {
    let looked = look(scope, hash, key, None, false, true)?;
    match looked.found {
        Found::At(at) => value_at(scope, looked.parts.pairs, at).map(Some),
        Found::Absent => Some(None),
        Found::Ask(_) => None,
    }
}

/// The keys of `hash`, in its order.
pub(super) fn keys(scope: &mut HandleScope<'_>, hash: Value) -> Option<Vec<Value>> {
    let pairs = parts_of(scope, hash)?.pairs;
    array_slice_of(scope, pairs)?
        .iter()
        .map(|&pair| array_slice_of(scope, pair)?.first().copied())
        .collect()
}

/// The position of the immediate `key` among keys that are all immediates,
/// `Some(None)` when it is not one of them, and `None` when they are not all:
/// two immediates are `eql?` when they are the same word. Every key is looked
/// at, the match found or not: one with a `hash` of its own, or that can
/// change, has its code taken at the first look-up, whatever that is for.
fn scan_immediates(scope: &HandleScope<'_>, pairs: Value, key: Value) -> Option<Option<usize>> {
    let mut found = None;
    for (at, &pair) in array_slice_of(scope, pairs)?.iter().enumerate() {
        let stored = *array_slice_of(scope, pair)?.first()?;
        if !stored.is_immediate() {
            return None;
        }
        if stored == key && found.is_none() {
            found = Some(at);
        }
    }
    Some(found)
}

/// The instance variable `HASH_IVARS[at]`'s name.
fn name(at: usize) -> crate::value::SymbolId {
    crate::shared::symbols::hash_ivars()[at]
}

/// `Hash#__hashes__` for a Hash whose keys all have a code here, kept in it.
/// `None`, with nothing kept, when a key's own `hash` has to be asked.
fn codes_of(scope: &mut HandleScope<'_>, hash: Value, parts: &Parts) -> Option<Value> {
    let pairs = array_slice_of(scope, parts.pairs)?.to_vec();
    let mut nested = scope.nested();
    let mut codes = Vec::with_capacity(pairs.len());
    for pair in pairs {
        let key = *array_slice_of(&nested, pair)?.first()?;
        codes.push(code_of(&mut nested.nested(), parts.identity, key, true)?);
    }
    let codes = new_array(&mut nested, &codes);
    ivar_set(&mut nested, hash, name(1), codes).ok()
}

/// `Hash#__index_codes__`: a table at most half full from each code to its
/// position.
fn index_codes(scope: &mut HandleScope<'_>, hashes: Value) -> Option<Value> {
    let codes = array_elements_of(scope, hashes)?.to_vec();
    let size = (codes.len() * 2 + 2).next_power_of_two().max(16);
    let mut table = vec![Value::NIL; size];
    for (at, code) in codes.into_iter().enumerate() {
        let mut slot = first_slot(scope, code, size - 1);
        while table[slot] != Value::NIL {
            slot = (slot + 1) & (size - 1);
        }
        table[slot] = position(at);
    }
    Some(new_array(scope, &table))
}

/// A position in the pairs, as the table holds it.
fn position(at: usize) -> Value {
    i64::try_from(at)
        .ok()
        .and_then(Value::fixnum)
        .expect("a position in an Array is a fixnum")
}

/// `Hash#__append__`: file a pair `hash` has no key for, which every new key
/// goes through, and which a Hash that is being iterated refuses: the
/// iteration would go on into the pairs it adds. The code goes with
/// the codes — a Hash with no pairs starts keeping them here — and into the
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
    if iterations(scope, hash) > 0 {
        return Err(Error::raise(
            "RuntimeError",
            "can't add a new key into hash during iteration",
        ));
    }
    let mut nested = scope.nested();
    let scope = &mut nested;
    let hash_handle = scope.root(hash);
    let [key, value, code] = [key, value, code].map(|held| scope.root(held));
    let Some(mut parts) = parts_of(scope, hash) else {
        return Err(not_a_hash());
    };
    let pairs = scope.root(parts.pairs);
    let count = array_len(scope, pairs);
    // Frozen by the key's own `hash`, it keeps the pair and no code.
    if count == 0 && parts.hashes == Value::NIL && !scope.is_frozen(hash_handle) {
        let codes = new_array(scope, &[]);
        parts.hashes = ivar_set(scope, hash, name(1), codes)?;
    }
    let pair = [scope.get(key), scope.get(value)];
    let pair = new_array(scope, &pair);
    // Rooted: the pairs may have to grow for it.
    let pair = scope.root(pair);
    let pair = scope.get(pair);
    array_push(scope, pairs, pair);
    if parts.hashes == Value::NIL {
        return Ok(());
    }
    let hashes = scope.root(parts.hashes);
    let code = scope.get(code);
    array_push(scope, hashes, code);
    let slots = match array_elements_of(scope, parts.table) {
        Some(table) => table.len(),
        None => return Ok(()),
    };
    if (count + 1) * 2 > slots {
        ivar_set(scope, hash, name(2), Value::NIL)?;
        return Ok(());
    }
    let mut slot = first_slot(scope, code, slots - 1);
    let table = scope.root(parts.table);
    while array_get(scope, table, slot) != Value::NIL {
        slot = (slot + 1) & (slots - 1);
    }
    array_set(scope, table, slot, position(count));
    Ok(())
}

fn not_a_hash() -> Error {
    Error::NoDispatch {
        op: "a Hash's look-up",
        operands: "an object that is not made as one",
    }
}

/// `pairs[at][1]`.
fn value_at(scope: &HandleScope<'_>, pairs: Value, at: usize) -> Option<Value> {
    let pair = *array_slice_of(scope, pairs)?.get(at)?;
    array_slice_of(scope, pair)?.get(1).copied()
}

/// `pairs[at][1] = value`, `None` with nothing changed for a pair the
/// program, which `each_pair` hands it to, has frozen or cut short, or when
/// the program has an `Array#[]=` of its own.
fn set_value_at(scope: &mut HandleScope<'_>, pairs: Value, at: usize, value: Value) -> Option<()> {
    let pair = *array_slice_of(scope, pairs)?.get(at)?;
    if array_slice_of(scope, pair)?.len() < 2
        || scope.is_frozen_or_chilled_of(pair)
        || native_mask(scope, ARRAY_GUARD) & (1 << STORE_GUARD) == 0
    {
        return None;
    }
    let slots = scope.slots_of::<2>(pair)?;
    let head = usize::try_from(slots[ARRAY_LENGTH].as_fixnum()? >> ARRAY_LENGTH_BITS).ok()?;
    scope.set_slot_of(slots[ARRAY_STORAGE], head + 1, value);
    Some(())
}

/// `Hash#[]=` for a key the Hash does not have: [`append`], of a frozen copy
/// for a String that is not frozen.
fn store_new(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
    looked: &Looked,
) -> Option<()> {
    let mut nested = scope.nested();
    let scope = &mut nested;
    let mut key = key;
    if !looked.parts.identity && !key.is_immediate() {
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
    append(scope, hash, key, value, looked.code).ok()
}

impl HashOp {
    /// Whether a call with `argc` positional arguments may be answered where
    /// it stands.
    pub(super) fn has_light(self, argc: usize) -> bool {
        match self {
            HashOp::Get | HashOp::KeyP | HashOp::Index | HashOp::Cut | HashOp::Merge => argc == 1,
            HashOp::Set | HashOp::Seek => argc == 2,
            HashOp::Fetch => argc == 1 || argc == 2,
            HashOp::Walk => argc == 6,
            HashOp::Iterate | HashOp::Iterated | HashOp::Iterating => argc == 0,
            HashOp::Pair | HashOp::Put => argc == 3,
            HashOp::Keys | HashOp::Values | HashOp::Rows | HashOp::Dup | HashOp::Clone => argc == 0,
            HashOp::Copied | HashOp::Laid => argc == 0,
            HashOp::Column | HashOp::Drop => argc == 1,
            HashOp::Fill => argc == 2,
            HashOp::TakeIn | HashOp::Same => argc == 3,
            HashOp::Gather => argc == 4,
            HashOp::Table | HashOp::Append | HashOp::Filed | HashOp::Turn => false,
        }
    }
}

/// The methods of `core/hash.rb` whose plain cases a call site answers.
pub(super) const SHORTCUTS: [(&str, HashOp); 9] = [
    ("[]", HashOp::Get),
    ("[]=", HashOp::Set),
    ("key?", HashOp::KeyP),
    ("fetch", HashOp::Fetch),
    ("__index__", HashOp::Index),
    ("keys", HashOp::Keys),
    ("values", HashOp::Values),
    ("to_a", HashOp::Rows),
    ("merge", HashOp::Merge),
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
            let looked = look(scope, receiver, key, None, false, may_allocate)?;
            if let Some(at) = looked.at()? {
                return value_at(scope, looked.parts.pairs, at);
            }
            // `default(key)`, which a subclass or the program may have
            // written, and which runs a default block.
            (!looked.parts.default_is_proc
                && plan.class == Builtin::Hash.id()
                && native_mask(scope, HASH_GUARD) & (1 << DEFAULT_GUARD) != 0)
                .then_some(looked.parts.default)
        }
        (HashOp::KeyP, &[key]) => {
            let looked = look(scope, receiver, key, None, false, may_allocate)?;
            Some(super::bool_value(looked.at()?.is_some()))
        }
        (HashOp::Fetch, &[key, ref default @ ..]) => {
            let looked = look(scope, receiver, key, None, false, may_allocate)?;
            match looked.at()? {
                Some(at) => value_at(scope, looked.parts.pairs, at),
                None => default.first().copied(),
            }
        }
        (HashOp::Index, &[key]) => {
            let looked = look(scope, receiver, key, None, false, may_allocate)?;
            Some(looked.at()?.map_or(Value::NIL, position))
        }
        (HashOp::Seek, &[key, code]) => seek(scope, receiver, key, code, may_allocate),
        (HashOp::Set, &[key, value]) => {
            if scope.is_frozen_or_chilled_of(receiver) {
                return None;
            }
            let looked = look(scope, receiver, key, None, true, may_allocate)?;
            match looked.at()? {
                Some(at) => set_value_at(scope, looked.parts.pairs, at, value)?,
                None if may_allocate => store_new(scope, receiver, key, value, &looked)?,
                None => return None,
            }
            Some(value)
        }
        (HashOp::Walk, args) => walk_from_ruby(scope, receiver, args),
        (HashOp::Pair, &[walked, now, at]) => pair_at(scope, walked, now, at),
        (HashOp::Cut, &[at]) if may_allocate => cut(scope, receiver, at),
        (HashOp::Keys, []) if may_allocate => column(scope, receiver, Column::Keys),
        (HashOp::Values, []) if may_allocate => column(scope, receiver, Column::Values),
        (HashOp::Rows, []) if may_allocate => column(scope, receiver, Column::Rows),
        (HashOp::Dup, []) if may_allocate => dup(scope, plan, receiver, COPY_DUP_GUARD),
        (HashOp::Clone, []) if may_allocate => {
            let plain = !scope.is_frozen_or_chilled_of(receiver)
                && !scope.classes().is_singleton(plan.class);
            plain.then(|| dup(scope, plan, receiver, COPY_CLONE_GUARD))?
        }
        (HashOp::Merge, &[other]) if may_allocate => merge(scope, receiver, other),
        (HashOp::Put, &[pairs, at, value]) => put(scope, receiver, pairs, at, value),
        (
            HashOp::Copied
            | HashOp::Laid
            | HashOp::Gather
            | HashOp::Column
            | HashOp::Drop
            | HashOp::Fill
            | HashOp::TakeIn
            | HashOp::Same,
            args,
        ) => {
            if !may_allocate {
                return None;
            }
            whole(scope, op, receiver, args)?
        }
        (op, []) => count_iteration(scope, op, receiver),
        _ => None,
    }
}

/// What is taken of each pair.
#[derive(Clone, Copy)]
enum Column {
    Keys,
    Values,
    /// A `[key, value]` of its own.
    Rows,
}

impl Column {
    fn of(which: Value) -> Option<Self> {
        Some(match which.as_fixnum()? {
            0 => Column::Keys,
            1 => Column::Values,
            2 => Column::Rows,
            _ => return None,
        })
    }
}

/// A pair's key and value, nil for what the program, which `each_pair` hands
/// it to, has cut off it.
fn row(scope: &HandleScope<'_>, pair: Value) -> [Value; 2] {
    let held = array_elements_of(scope, pair).unwrap_or(&[]);
    [0, 1].map(|at| held.get(at).copied().unwrap_or(Value::NIL))
}

/// The pairs at `range` of the Array `list`, each replaced by what `which`
/// says. What a pair holds stays held by it until it is, and it by the Hash
/// or the Array the caller has rooted.
fn turn(
    scope: &mut HandleScope<'_>,
    list: Value,
    which: Column,
    range: std::ops::Range<usize>,
) -> Option<()> {
    for at in range {
        let pair = *array_elements_of(scope, list)?.get(at)?;
        let [key, value] = row(scope, pair);
        let taken = match which {
            Column::Keys => key,
            Column::Values => value,
            Column::Rows => new_array(&mut scope.nested(), &[key, value]),
        };
        let slots = scope.slots_of::<2>(list)?;
        let head = usize::try_from(slots[ARRAY_LENGTH].as_fixnum()? >> ARRAY_LENGTH_BITS).ok()?;
        scope.set_slot_of(slots[ARRAY_STORAGE], head + at, taken);
    }
    Some(())
}

/// `Hash#__column__`: an Array of what `which` says of every pair, `None` when
/// they are more than one [`PASS`].
fn column(scope: &mut HandleScope<'_>, hash: Value, which: Column) -> Option<Value> {
    let pairs = parts_of(scope, hash)?.pairs;
    let held = array_elements_of(scope, pairs)?;
    if held.len() > PASS {
        return None;
    }
    if let Column::Rows = which {
        return rows(scope, pairs);
    }
    let at = usize::from(matches!(which, Column::Values));
    let taken: Vec<Value> = held.iter().map(|&pair| row(scope, pair)[at]).collect();
    Some(new_array(&mut scope.nested(), &taken))
}

/// An Array of a copy of each of `pairs`, which a Hash holds.
fn rows(scope: &mut HandleScope<'_>, pairs: Value) -> Option<Value> {
    let held = array_elements_of(scope, pairs)?.to_vec();
    let mut nested = scope.nested();
    let list = new_array(&mut nested, &held);
    nested.root(list);
    turn(&mut nested, list, Column::Rows, 0..held.len())?;
    Some(list)
}

/// A copy of the codes of a Hash and one of its table, nil for what it does
/// not keep. Not of codes that are fewer than the pairs, as those of a Hash
/// that a key's own `hash` froze are.
fn filed(scope: &mut HandleScope<'_>, parts: &Parts) -> [Value; 2] {
    let count = array_elements_of(scope, parts.pairs).map(<[Value]>::len);
    let codes = array_elements_of(scope, parts.hashes).filter(|codes| Some(codes.len()) == count);
    let Some(codes) = codes.map(<[Value]>::to_vec) else {
        return [Value::NIL; 2];
    };
    let codes = new_array(scope, &codes);
    scope.root(codes);
    let table = array_elements_of(scope, parts.table).map(<[Value]>::to_vec);
    let table = table.map_or(Value::NIL, |table| new_array(scope, &table));
    [codes, table]
}

/// `Hash#__fill__`: see [`HashOp::Fill`]. `None` for a frozen Hash, which
/// raises, and for more pairs than one [`PASS`].
fn fill(scope: &mut HandleScope<'_>, hash: Value, other: Value, default: bool) -> Option<Value> {
    if scope.is_frozen_or_chilled_of(hash) {
        return None;
    }
    let mut nested = scope.nested();
    let scope = &mut nested;
    let mine = parts_of(scope, hash)?;
    let theirs = parts_of(scope, other)?;
    if array_elements_of(scope, theirs.pairs)?.len() > PASS {
        return None;
    }
    // `other` may be `hash`, or hold its Arrays, until the new ones are made.
    let pairs = rows(scope, theirs.pairs)?;
    scope.root(pairs);
    let [codes, table] = filed(scope, &theirs);
    scope.root(table);
    for (which, value) in [(0, pairs), (1, codes), (2, table)] {
        ivar_set(scope, hash, name(which), value).ok()?;
    }
    if mine.identity != theirs.identity {
        ivar_set(scope, hash, name(3), super::bool_value(theirs.identity)).ok()?;
    }
    if default && (mine.default, mine.default_is_proc) != (theirs.default, theirs.default_is_proc) {
        ivar_set(scope, hash, name(4), theirs.default).ok()?;
        let is_proc = super::bool_value(theirs.default_is_proc);
        ivar_set(scope, hash, name(5), is_proc).ok()?;
    }
    Some(Value::TRUE)
}

/// `copy`, just made of a Hash by [`dup_cell`], as CRuby's allocator leaves
/// one: with no pair and no default. `initialize_copy` gives it those, and
/// a class's own may not.
pub(super) fn empty(scope: &mut HandleScope<'_>, copy: Value) -> Result<(), Error> {
    let mut nested = scope.nested();
    let scope = &mut nested;
    scope.root(copy);
    let Some(parts) = parts_of(scope, copy) else {
        return Err(not_a_hash());
    };
    let pairs = new_array(scope, &[]);
    ivar_set(scope, copy, name(0), pairs)?;
    for (which, held, blank) in [
        (1, parts.hashes, Value::NIL),
        (2, parts.table, Value::NIL),
        (3, super::bool_value(parts.identity), Value::FALSE),
        (4, parts.default, Value::NIL),
        (5, super::bool_value(parts.default_is_proc), Value::FALSE),
    ] {
        if held != blank {
            ivar_set(scope, copy, name(which), blank)?;
        }
    }
    Ok(())
}

/// `Hash#__copied__`: CRuby's `rb_hash_dup`, without a subclass's own
/// `initialize_copy`.
fn copied(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let parts = parts_of(scope, hash)?;
    if array_elements_of(scope, parts.pairs)?.len() > PASS {
        return None;
    }
    let mut nested = scope.nested();
    let copy = dup_cell(&mut nested, hash).ok()?;
    nested.root(copy);
    fill(&mut nested, copy, hash, true)?;
    Some(copy)
}

/// `Hash#__laid__`: see [`HashOp::Laid`].
fn laid(scope: &mut HandleScope<'_>, hash: Value) -> Option<Value> {
    let parts = parts_of(scope, hash)?;
    let held = array_elements_of(scope, parts.pairs)?;
    if held.len() > PASS {
        return None;
    }
    let (keys, values): (Vec<Value>, Vec<Value>) =
        held.iter().map(|&pair| row(scope, pair).into()).unzip();
    let codes = array_elements_of(scope, parts.hashes)
        .filter(|codes| codes.len() == held.len())
        .map(<[Value]>::to_vec);
    let mut nested = scope.nested();
    let scope = &mut nested;
    let keys = new_array(scope, &keys);
    scope.root(keys);
    let values = new_array(scope, &values);
    scope.root(values);
    let codes = codes.map_or(Value::NIL, |codes| new_array(scope, &codes));
    scope.root(codes);
    let identity = super::bool_value(parts.identity);
    Some(new_array(scope, &[keys, values, codes, identity]))
}

/// `Hash#__gather__`: see [`HashOp::Gather`]. Nothing of the program's has seen
/// `laid`, whose lists are as long as each other.
fn gather(
    scope: &mut HandleScope<'_>,
    laid: Value,
    doomed: Value,
    out: Value,
    from: usize,
) -> Option<Value> {
    let &[keys, values, codes, identity] = array_elements_of(scope, laid)? else {
        return None;
    };
    let count = array_elements_of(scope, keys)?.len();
    let range = from..count.min(from + PASS);
    let kept: Vec<usize> = match array_elements_of(scope, doomed) {
        None => range.collect(),
        Some(doomed) => {
            let first = doomed.partition_point(|at| at.as_fixnum() < i64::try_from(from).ok());
            let mut next = doomed[first..].iter().peekable();
            range
                .filter(|&at| next.next_if(|&&gone| gone == position(at)).is_none())
                .collect()
        }
    };
    let mut nested = scope.nested();
    let scope = &mut nested;
    // The pairs not made yet are nil.
    let pairs = new_array(scope, &vec![Value::NIL; kept.len()]);
    let pairs = scope.root(pairs);
    for (to, &at) in kept.iter().enumerate() {
        let key = *array_elements_of(scope, keys)?.get(at)?;
        let value = *array_elements_of(scope, values)?.get(at)?;
        let mut nested = scope.nested();
        let pair = new_array(&mut nested, &[key, value]);
        array_set(&mut nested, pairs, to, pair);
    }
    let codes = match array_elements_of(scope, codes) {
        Some(codes) if codes.len() == count => {
            let codes: Vec<Value> = kept.iter().map(|&at| codes[at]).collect();
            new_array(scope, &codes)
        }
        _ => Value::NIL,
    };
    let codes = scope.root(codes);
    if out != Value::NIL {
        let held = parts_of(scope, out)?;
        for (held, more) in [(held.pairs, pairs), (held.hashes, codes)] {
            let more = scope.get(more);
            if let Some(more) = array_elements_of(scope, more).map(<[Value]>::to_vec) {
                let held = scope.root(held);
                for value in more {
                    array_push(scope, held, value);
                }
            }
        }
        return Some(out);
    }
    let class = class_handle(scope, Builtin::Hash);
    let out = alloc_hash_object(scope, Some(class));
    let out = scope.get(out);
    let held = [
        scope.get(pairs),
        scope.get(codes),
        Value::NIL,
        identity,
        Value::NIL,
        Value::FALSE,
    ];
    for (which, value) in held.into_iter().enumerate() {
        ivar_set(scope, out, name(which), value).ok()?;
    }
    Some(out)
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
    let pairs = parts_of(scope, other)?.pairs;
    let count = array_elements_of(scope, pairs)?.len();
    if count > PASS {
        return None;
    }
    let copy = copied(scope, hash)?;
    let mut nested = scope.nested();
    nested.root(copy);
    (take_in(&mut nested, copy, other, pairs, 0)? == count).then_some(copy)
}

/// `Hash#__put__`: see [`HashOp::Put`].
fn put(
    scope: &mut HandleScope<'_>,
    hash: Value,
    pairs: Value,
    at: Value,
    value: Value,
) -> Option<Value> {
    let at = usize::try_from(at.as_fixnum()?).ok()?;
    if scope.is_frozen_or_chilled_of(hash) || parts_of(scope, hash)?.pairs != pairs {
        return Some(Value::FALSE);
    }
    Some(super::bool_value(
        set_value_at(scope, pairs, at, value).is_some(),
    ))
}

/// Whether the code `key` was stored under is the one it has now: no program's
/// `hash` says it, and nothing has changed it since. A String is stored as a
/// frozen copy, but one of a subclass as it is, so that one may have changed
/// and been frozen afterwards.
fn settled(scope: &mut HandleScope<'_>, key: Value) -> bool {
    key.is_immediate()
        || (scope.is_frozen_or_chilled_of(key)
            && scope.class_object_of(key) == Some(scope.class_object(Builtin::String.id())))
}

/// The code `other` keeps the key at `at` under, for a look-up in `hash`, if
/// it is the same there.
fn known_code(
    scope: &mut HandleScope<'_>,
    (hash, other): (&Parts, &Parts),
    at: usize,
    key: Value,
) -> Option<Value> {
    if hash.identity || other.identity || !settled(scope, key) {
        return None;
    }
    array_elements_of(scope, other.hashes)?.get(at).copied()
}

/// `Hash#__take_in__`: see [`HashOp::TakeIn`]. It stops at the first pair
/// Ruby has to store: of a key with a `hash` or `eql?` of its own, or one
/// that is refused.
fn take_in(
    scope: &mut HandleScope<'_>,
    hash: Value,
    other: Value,
    pairs: Value,
    from: usize,
) -> Option<usize> {
    let mine = parts_of(scope, hash)?;
    let theirs = parts_of(scope, other)?;
    if scope.is_frozen_or_chilled_of(hash) || theirs.pairs != pairs {
        return Some(from);
    }
    let end = array_elements_of(scope, pairs)?.len().min(from + PASS);
    for at in from..end {
        let pair = *array_elements_of(scope, pairs)?.get(at)?;
        let [key, value] = row(scope, pair);
        let mut nested = scope.nested();
        let scope = &mut nested;
        let code = known_code(scope, (&mine, &theirs), at, key);
        let stored = look(scope, hash, key, code, true, true).and_then(|looked| {
            match looked.at()? {
                Some(at) => set_value_at(scope, looked.parts.pairs, at, value),
                // A key changed since it was stored: refused, as by any Hash
                // that is being iterated.
                None if hash == other => None,
                None => store_new(scope, hash, key, value, &looked),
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
    let mine = parts_of(scope, hash)?;
    let theirs = parts_of(scope, other)?;
    let count = array_elements_of(scope, mine.pairs)?.len();
    if from == 0 {
        if count != array_elements_of(scope, theirs.pairs)?.len() {
            return Some(Value::FALSE);
        }
        if count > 0 && mine.identity != theirs.identity {
            return Some(Value::FALSE);
        }
    }
    let end = count.min(from + PASS);
    let mut by_identity = None;
    for at in from..end {
        let pair = *array_elements_of(scope, mine.pairs)?.get(at)?;
        let [key, value] = row(scope, pair);
        let mut nested = scope.nested();
        let scope = &mut nested;
        let code = known_code(scope, (&theirs, &mine), at, key);
        let Some(looked) = look(scope, other, key, code, false, true) else {
            return Some(position(at));
        };
        let held = match looked.at() {
            Some(Some(held)) => held,
            Some(None) => return Some(Value::FALSE),
            None => return Some(position(at)),
        };
        let held = value_at(scope, looked.parts.pairs, held).unwrap_or(Value::NIL);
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
    Some(if end == count {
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

/// `Hash#__drop__`: see [`HashOp::Drop`]. Into Arrays of their own, as [`cut`]
/// has it, and how many are gone.
fn drop_pairs(scope: &mut HandleScope<'_>, hash: Value, doomed: Value) -> Option<Value> {
    let parts = parts_of(scope, hash)?;
    let pairs = array_elements_of(scope, parts.pairs)?;
    let kept: Vec<usize> = if doomed == Value::NIL {
        (0..pairs.len())
            .filter(|&at| row(scope, pairs[at])[1] != Value::NIL)
            .collect()
    } else {
        let doomed = array_elements_of(scope, doomed)?;
        let mut next = doomed.iter().peekable();
        let kept = (0..pairs.len())
            .filter(|&at| next.next_if(|&&pair| pair == pairs[at]).is_none())
            .collect();
        if next.peek().is_none() {
            kept
        } else {
            // The program's block deleted some of them itself.
            let doomed: std::collections::HashSet<u64> =
                doomed.iter().map(|pair| pair.to_bits()).collect();
            (0..pairs.len())
                .filter(|&at| !doomed.contains(&pairs[at].to_bits()))
                .collect()
        }
    };
    let gone = pairs.len() - kept.len();
    if gone == 0 {
        return Value::fixnum(0);
    }
    let codes = array_elements_of(scope, parts.hashes).filter(|codes| codes.len() == pairs.len());
    let codes = codes.map(|codes| kept.iter().map(|&at| codes[at]).collect::<Vec<_>>());
    let pairs: Vec<Value> = kept.iter().map(|&at| pairs[at]).collect();
    let mut nested = scope.nested();
    let scope = &mut nested;
    let pairs = new_array(scope, &pairs);
    scope.root(pairs);
    let codes = codes.map_or(Value::NIL, |codes| new_array(scope, &codes));
    scope.root(codes);
    for (which, value) in [(0, pairs), (1, codes), (2, Value::NIL)] {
        ivar_set(scope, hash, name(which), value).ok()?;
    }
    Some(position(gone))
}

/// `Hash#__cut__(at)`: the pairs and the codes without the one at `at`, in
/// Arrays of their own, since an iteration may be going through the old ones,
/// and no table. The codes the remaining keys were stored under go with them.
fn cut(scope: &mut HandleScope<'_>, hash: Value, at: Value) -> Option<Value> {
    let at = usize::try_from(at.as_fixnum()?).ok()?;
    let parts = parts_of(scope, hash)?;
    // `nil` for a pair the program, which `each_pair` hands it to, cut short.
    let gone = value_at(scope, parts.pairs, at).unwrap_or(Value::NIL);
    let without = |scope: &HandleScope<'_>, array: Value| {
        let mut kept = array_slice_of(scope, array)?.to_vec();
        if at < kept.len() {
            kept.remove(at);
        }
        Some(kept)
    };
    let pairs = without(scope, parts.pairs)?;
    let codes = match parts.hashes {
        Value::NIL => None,
        hashes => Some(without(scope, hashes)?),
    };
    // What is kept is still held by the Hash's own Arrays while the new ones
    // are made, and what is gone by nothing but this.
    let mut nested = scope.nested();
    let scope = &mut nested;
    scope.root(hash);
    scope.root(gone);
    let pairs = new_array(scope, &pairs);
    scope.root(pairs);
    let codes = codes.map_or(Value::NIL, |codes| new_array(scope, &codes));
    scope.root(codes);
    for (which, value) in [(0, pairs), (1, codes), (2, Value::NIL)] {
        ivar_set(scope, hash, name(which), value).ok()?;
    }
    Some(gone)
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
    let looked = look(scope, hash, key, None, true, true)?;
    match looked.found {
        Found::Absent => store_new(scope, hash, key, value, &looked),
        Found::At(_) | Found::Ask(_) => None,
    }
}

/// `hash[key] = value` for a key the Hash has. `None` as for [`add`].
pub(super) fn replace(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    value: Value,
) -> Option<()> {
    let looked = look(scope, hash, key, None, true, true)?;
    let at = looked.at()??;
    set_value_at(scope, looked.parts.pairs, at, value)
}

/// `Hash#__pair__(walked, now, at)`, a step of an iteration in one call: the
/// end, a pair, or that the block has deleted one. The caller reads `now` from
/// its instance variable, which costs it less than it would here.
fn pair_at(scope: &HandleScope<'_>, walked: Value, now: Value, at: Value) -> Option<Value> {
    if walked != now {
        return Some(Value::FALSE);
    }
    let at = usize::try_from(at.as_fixnum()?).ok()?;
    let pair = array_slice_of(scope, walked)?.get(at).copied();
    Some(pair.unwrap_or(Value::NIL))
}

/// The three that keep the count of iterations, and none of the others.
fn count_iteration(scope: &mut HandleScope<'_>, op: HashOp, hash: Value) -> Option<Value> {
    Some(match op {
        HashOp::Iterate => super::bool_value(iterate(scope, hash)),
        HashOp::Iterated => {
            set_iterations(scope, hash, iterations(scope, hash) - 1);
            Value::NIL
        }
        HashOp::Iterating => super::bool_value(iterations(scope, hash) > 0),
        _ => return None,
    })
}

/// `Hash#__seek__(key, code)`: the key's position, nil when it is not there,
/// `-2 - at` when the pair at `at` is one only `key.eql?` can tell, and -1
/// when the codes or the table have to be made in Ruby first. A position and
/// not a slot, which would be another pair's in a table built since.
fn seek(
    scope: &mut HandleScope<'_>,
    hash: Value,
    key: Value,
    code: Value,
    may_allocate: bool,
) -> Option<Value> {
    Some(
        match look(scope, hash, key, Some(code), false, may_allocate) {
            Some(looked) => match looked.found {
                Found::At(at) => position(at),
                Found::Absent => Value::NIL,
                Found::Ask(at) => Value::fixnum(-2 - i64::try_from(at).ok()?)?,
            },
            None if may_allocate => Value::fixnum(-1)?,
            None => return None,
        },
    )
}

/// `Hash#__walk__(pairs, hashes, index, key, code, from)`, for `__find__`: a
/// position in the pairs, nil for a key that is not there, or `-1 - place`
/// for a candidate `key.eql?` is to be asked about. `from` is the place to go
/// on from after one that was not it, or what `__seek__` answered.
fn walk_from_ruby(scope: &mut HandleScope<'_>, hash: Value, args: &[Value]) -> Option<Value> {
    let &[pairs, hashes, index, key, code, from] = args else {
        return None;
    };
    let identity = parts_of(scope, hash)?.identity;
    let from = match from.as_fixnum()? {
        -1 => From::Start,
        from if from < -1 => From::Past(usize::try_from(-2 - from).ok()?),
        from => From::Place(usize::try_from(from).ok()?),
    };
    let mut nested = scope.nested();
    Some(
        match walk(
            &mut nested,
            [pairs, hashes, index],
            identity,
            key,
            code,
            from,
        )? {
            Found::At(at) => position(at),
            Found::Absent => Value::NIL,
            Found::Ask(place) => Value::fixnum(-1 - i64::try_from(place).ok()?)?,
        },
    )
}

/// A [`HashOp`] called as a method, by `core/hash.rb` alone.
pub(super) fn call(
    scope: &mut HandleScope<'_>,
    op: HashOp,
    receiver: Value,
    args: &[Value],
) -> Result<Value, Error> {
    match (op, args) {
        (HashOp::Seek, &[key, code]) => seek(scope, receiver, key, code, true),
        (HashOp::Walk, args) => walk_from_ruby(scope, receiver, args),
        (HashOp::Table, &[hashes]) => index_codes(scope, hashes),
        (HashOp::Append, &[key, value, code]) => {
            append(scope, receiver, key, value, code)?;
            Some(value)
        }
        (HashOp::Pair, &[walked, now, at]) => pair_at(scope, walked, now, at),
        (HashOp::Cut, &[at]) => cut(scope, receiver, at),
        (op, args) => match whole(scope, op, receiver, args) {
            Some(answer) => answer,
            None => count_iteration(scope, op, receiver),
        },
    }
    .ok_or_else(not_a_hash)
}

/// The operations over all the pairs of a Hash, one [`PASS`] at a time. `None`
/// for any other, and `Some(None)` for what is not a Hash's.
fn whole(
    scope: &mut HandleScope<'_>,
    op: HashOp,
    hash: Value,
    args: &[Value],
) -> Option<Option<Value>> {
    let index = |at: Value| at.as_fixnum().and_then(|at| usize::try_from(at).ok());
    let or_nil = |answer: Option<Value>| Some(answer.unwrap_or(Value::NIL));
    Some(match (op, args) {
        (HashOp::Column, &[which]) => {
            Column::of(which).and_then(|which| or_nil(column(scope, hash, which)))
        }
        (HashOp::Filed, &[codes]) => parts_of(scope, hash).and_then(|parts| {
            let pairs = array_elements_of(scope, parts.pairs)?.to_vec();
            let mut nested = scope.nested();
            let pairs = new_array(&mut nested, &pairs);
            nested.root(pairs);
            let [codes, table] = if codes.is_truthy() {
                filed(&mut nested, &parts)
            } else {
                [Value::NIL; 2]
            };
            nested.root(codes);
            nested.root(table);
            Some(new_array(&mut nested, &[pairs, codes, table]))
        }),
        (HashOp::Turn, &[list, which, at]) => (|| {
            let (which, at) = (Column::of(which)?, index(at)?);
            let count = array_elements_of(scope, list)?.len();
            let end = count.min(at + PASS);
            turn(scope, list, which, at..end)?;
            Some(if end < count {
                position(end)
            } else {
                Value::NIL
            })
        })(),
        (HashOp::Copied, []) => or_nil(copied(scope, hash)),
        (HashOp::Laid, []) => or_nil(laid(scope, hash)),
        (HashOp::Gather, &[laid, doomed, out, at]) => {
            index(at).and_then(|at| gather(scope, laid, doomed, out, at))
        }
        (HashOp::Fill, &[other, default]) => or_nil(fill(scope, hash, other, default.is_truthy())),
        (HashOp::TakeIn, &[other, pairs, at]) => index(at)
            .and_then(|at| take_in(scope, hash, other, pairs, at))
            .map(position),
        (HashOp::Same, &[other, strict, at]) => {
            index(at).and_then(|at| same(scope, hash, other, strict.is_truthy(), at))
        }
        (HashOp::Drop, &[doomed]) => drop_pairs(scope, hash, doomed),
        (HashOp::Put, &[pairs, at, value]) => put(scope, hash, pairs, at, value),
        _ => return None,
    })
}
