//! What a call site answers itself of `core/array.rb` (#131).
//!
//! `include?`, `join`, `flatten`, `|` and `uniq!` are written there for every
//! element there is, and a walk in Ruby costs several calls an element. Most
//! calls are over Strings, Symbols, numbers and objects with no `==`, `eql?`
//! or `to_ary` of their own, and for those the whole answer is here, given by
//! [`light`] where the call stands, with no frame. It declines anything else
//! before it has changed a thing, and the method in `core/array.rb` then
//! answers as if it had not been asked: an element whose own method decides,
//! what has to be converted, and what raises or warns.
//!
//! Nothing in here calls Ruby, so nothing can change the Array part-way. A
//! program's own `==`, `eql?`, `to_ary` or `respond_to?` is one of those that
//! decide. Its own `String#<<`, `Array#push` or `Hash#key?` is not: the bodies
//! in Ruby use them to build an answer, and CRuby's C does not call them.

use super::{
    array_elements_of, array_len, array_slice_of, array_splice, check_funcall, class_of, hash,
    known_class_of, native_mask, new_array, string_bytes_in, string_calls, value_eq,
};
use crate::bytecode::BinOp;
use crate::callcache::NativePlan;
use crate::class::{Builtin, ClassId, OBJECT_GUARD, STRING_GUARD, Visibility};
use crate::heap::HandleScope;
use crate::method::ArrayCall;
use crate::strings;
use crate::value::Value;

/// The methods of `core/array.rb` whose plain cases a call site answers. The
/// private names that file gives them are the same bodies.
pub(super) const SHORTCUTS: [(&str, ArrayCall); 5] = [
    ("include?", ArrayCall::Include),
    ("join", ArrayCall::Join),
    ("flatten", ArrayCall::Flatten),
    ("|", ArrayCall::Union),
    ("uniq!", ArrayCall::UniqBang),
];

/// How many Arrays inside one another [`flatten`] opens, each compared with
/// those it is in.
// ponytail: a deeper one is walked by `core/array.rb`, which files its path in
// a Hash; do the same here if programs that nest past this turn up.
const DEEPEST: usize = 16;

impl ArrayCall {
    /// Whether a call with `argc` positional arguments may be answered where
    /// it stands.
    pub(super) fn has_light(self, argc: usize) -> bool {
        match self {
            ArrayCall::Include | ArrayCall::Union => argc == 1,
            ArrayCall::Join => argc <= 1,
            ArrayCall::Flatten | ArrayCall::UniqBang => argc == 0,
        }
    }
}

/// The answer of `op`'s method for the Array `receiver`, under
/// [`super::native_light`]'s rules: `None`, with nothing changed, sends the
/// call to the method in `core/array.rb`.
///
/// Out of line, as the light forms beside it are.
#[inline(never)]
pub(super) fn light(
    scope: &mut HandleScope<'_>,
    plan: &NativePlan,
    op: ArrayCall,
    receiver: Value,
    args: &[Value],
    may_allocate: bool,
) -> Option<Value> {
    if scope.classes().repr(plan.class) != Some(Builtin::Array) {
        return None;
    }
    match (op, args) {
        (ArrayCall::Include, &[wanted]) => includes(scope, receiver, wanted, may_allocate),
        (ArrayCall::UniqBang, []) => uniq_bang(scope, receiver, may_allocate),
        (ArrayCall::Join, args) if may_allocate => {
            join(scope, receiver, args.first().copied().unwrap_or(Value::NIL))
        }
        (ArrayCall::Flatten, []) if may_allocate => flatten(scope, receiver),
        (ArrayCall::Union, &[other]) if may_allocate => {
            let kept = distinct(scope, &[receiver, other])?;
            // Every one of them is in `receiver` or `other`, both rooted.
            Some(new_array(&mut scope.nested(), &kept))
        }
        _ => None,
    }
}

/// `include?`: CRuby's `rb_equal_opt` for each element in turn.
fn includes(
    scope: &mut HandleScope<'_>,
    receiver: Value,
    wanted: Value,
    may_allocate: bool,
) -> Option<Value> {
    let size = array_slice_of(scope, receiver)?.len();
    let mut by_identity = None;
    for at in 0..size {
        let element = array_elements_of(scope, receiver)?[at];
        if element == wanted || equal(scope, element, wanted, &mut by_identity, may_allocate)? {
            return Some(Value::TRUE);
        }
    }
    Some(Value::FALSE)
}

/// `element == wanted`, for two that are not one object, when the core
/// library's `==` says so. `by_identity` is the last class seen to have
/// `BasicObject`'s.
#[inline]
pub(super) fn equal(
    scope: &mut HandleScope<'_>,
    element: Value,
    wanted: Value,
    by_identity: &mut Option<ClassId>,
    may_allocate: bool,
) -> Option<bool> {
    if element.is_immediate() {
        if element.as_fixnum().is_none() && !element.is_flonum() {
            // The `==` of nil, true, false and a Symbol is identity.
            return Some(false);
        }
        if element.fixnum_order(wanted).is_some() {
            return Some(false);
        }
        // Refuses an object that is not a number, whose own `==` is asked.
        return value_eq(&mut scope.nested(), element, wanted).ok();
    }
    if string_calls::is_plain(scope, element) {
        if native_mask(scope, STRING_GUARD) & (1 << BinOp::Eq as usize) == 0 {
            return None;
        }
        if wanted.is_immediate() {
            return Some(false);
        }
        // Anything else may have a `to_str`, and then its `==` is asked.
        let (right, right_encoding) = text(scope, wanted)?;
        let (left, left_encoding) = strings::content_of(scope, element)?;
        return Some(
            left == right && strings::comparable((left_encoding, left), (right_encoding, right)),
        );
    }
    let class = class(scope, element, may_allocate)?;
    if *by_identity != Some(class) {
        let [identity, _] = scope
            .classes()
            .sealed_operator(OBJECT_GUARD, BinOp::Eq as usize);
        let (name, body) = identity?;
        let method = scope.lookup_method(class, name)?;
        if method.body != body || method.visibility != Visibility::Public {
            return None;
        }
        *by_identity = Some(class);
    }
    Some(false)
}

/// The class `value`'s methods are looked up in. A class object may have to be
/// given its singleton class first, as a call on it gives it one.
#[inline]
fn class(scope: &mut HandleScope<'_>, value: Value, may_allocate: bool) -> Option<ClassId> {
    match known_class_of(scope, value) {
        None if may_allocate => class_of(&mut scope.nested(), value),
        known => known,
    }
}

/// The live bytes and the encoding of `value`, when it is a String, of a
/// subclass or not.
fn text<'s>(scope: &'s HandleScope<'_>, value: Value) -> Option<(&'s [u8], u8)> {
    if !string_calls::is_plain(scope, value) {
        if value.is_immediate() {
            return None;
        }
        let class = known_class_of(scope, value)?;
        if scope.classes().repr(class) != Some(Builtin::String) {
            return None;
        }
    }
    strings::content_of(scope, value)
}

/// `join` of Strings alone, whose bytes go on the end of the first as they
/// are: the answer is then in the first one's encoding.
fn join(scope: &mut HandleScope<'_>, receiver: Value, separator: Value) -> Option<Value> {
    if separator == Value::NIL {
        // One that is set is the separator, with a warning.
        let [default, ..] = *crate::shared::symbols::array_calls();
        if scope.global(default).unwrap_or(Value::NIL) != Value::NIL {
            return None;
        }
    }
    let (joined, encoding) = {
        let elements = array_slice_of(scope, receiver)?;
        match elements.split_first() {
            // Whatever the separator is: it is not converted.
            None => (Vec::new(), strings::US_ASCII),
            Some((&first, rest)) => {
                let (bytes, encoding) = text(scope, first)?;
                let between = if separator == Value::NIL {
                    &[]
                } else {
                    let (between, theirs) = text(scope, separator)?;
                    if !strings::appends_as_is(encoding, theirs, between) {
                        return None;
                    }
                    between
                };
                let mut joined = bytes.to_vec();
                for &element in rest {
                    let (bytes, theirs) = text(scope, element)?;
                    if !strings::appends_as_is(encoding, theirs, bytes) {
                        return None;
                    }
                    joined.extend_from_slice(between);
                    joined.extend_from_slice(bytes);
                }
                (joined, encoding)
            }
        }
    };
    let mut nested = scope.nested();
    Some(string_bytes_in(
        &mut nested,
        Builtin::String.id(),
        &joined,
        encoding,
    ))
}

/// `flatten` all the way, when no element that is not an Array has a `to_ary`
/// or a say in whether it does.
fn flatten(scope: &mut HandleScope<'_>, receiver: Value) -> Option<Value> {
    let [_, to_ary, _] = *crate::shared::symbols::array_calls();
    let mut kept = Vec::with_capacity(array_slice_of(scope, receiver)?.len());
    // The Arrays open from the top down, each with the element it is at.
    let mut open = vec![(receiver, 0)];
    let mut without = Vec::new();
    while let Some((array, at)) = open.last_mut() {
        let array = *array;
        let Some(&element) = array_elements_of(scope, array)?.get(*at) else {
            open.pop();
            continue;
        };
        *at += 1;
        if array_slice_of(scope, element).is_some() {
            // One that is inside itself raises.
            if open.len() == DEEPEST || open.iter().any(|&(array, _)| array == element) {
                return None;
            }
            open.push((element, 0));
            continue;
        }
        let class = class(scope, element, true)?;
        if !without.contains(&class) {
            // An Array whose class was not at hand is declined too.
            if scope.classes().repr(class) == Some(Builtin::Array)
                || check_funcall(scope, class, to_ary) != Some(false)
            {
                return None;
            }
            without.push(class);
        }
        kept.push(element);
    }
    // Every one of them is held by `receiver`, which is rooted.
    Some(new_array(&mut scope.nested(), &kept))
}

/// `uniq!`: nil when there is nothing to take out.
fn uniq_bang(scope: &mut HandleScope<'_>, receiver: Value, may_allocate: bool) -> Option<Value> {
    if scope.is_frozen_or_chilled_of(receiver) {
        return None;
    }
    let size = array_slice_of(scope, receiver)?.len();
    // No element is asked anything where there is no other.
    if size <= 1 {
        return Some(Value::NIL);
    }
    let kept = distinct(scope, &[receiver])?;
    if kept.len() == size {
        return Some(Value::NIL);
    }
    if !may_allocate {
        return None;
    }
    let mut nested = scope.nested();
    let array = nested.root(receiver);
    let size = array_len(&mut nested, array);
    array_splice(&mut nested, array, 0, size, &kept);
    Some(receiver)
}

/// The elements of `arrays` in order, each the first of those `eql?` to it,
/// when all of them are keys [`hash::plain_code`] has a code for.
fn distinct(scope: &mut HandleScope<'_>, arrays: &[Value]) -> Option<Vec<Value>> {
    let mut total = 0;
    for &array in arrays {
        total += array_slice_of(scope, array)?.len();
    }
    let mut kept = Vec::with_capacity(total);
    let mut seen = std::collections::HashMap::with_capacity(total);
    for &array in arrays {
        let size = array_elements_of(scope, array)?.len();
        for at in 0..size {
            let element = array_elements_of(scope, array)?[at];
            match seen.entry(hash::plain_code(scope, element)?) {
                std::collections::hash_map::Entry::Vacant(place) => {
                    place.insert(element);
                    kept.push(element);
                }
                // Two that share a code and are not `eql?` are left to Ruby.
                std::collections::hash_map::Entry::Occupied(place) => {
                    let first = *place.get();
                    if first != element && !hash::same_key(scope, element, first)? {
                        return None;
                    }
                }
            }
        }
    }
    Some(kept)
}
