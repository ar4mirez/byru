//! Adding up an Array of numbers, and folding one with a named operator.
//!
//! [`sum`] is `Array#sum` without a block, and [`inject`] is `inject` and
//! `reduce` given an operator's name, for as far as the elements are Integers
//! and Floats and the operator is the engine's own. Nothing in here calls Ruby,
//! and an object is allocated only for an answer, once the elements have been
//! read, so an Array cannot change under it and no element needs a handle.
//!
//! At the first element it does not know it stops, and `core/array.rb` and
//! `core/enumerable.rb` go on. For a sum they keep its state in an Array of
//! four, which [`add`] and [`run`] take further: the compensated addition is
//! [`Sum::compensate`] and nowhere else.

use num_bigint::BigInt;
use num_traits::ToPrimitive;

use super::{array_elements_of, array_set, array_slice_of, class_of, new_array, string_calls};
use crate::bytecode::BinOp;
use crate::class::{Builtin, Visibility};
use crate::heap::HandleScope;
use crate::method::{BitOp, Definition, Native};
use crate::value::{SymbolId, Value};

/// The bits of a product past which Ruby multiplies the rest: each step costs
/// more than the one before, and a fold that can take seconds is one a program
/// may want to interrupt, which nothing in here lets it.
const LONG_PRODUCT: u64 = 1 << 15;

/// A number, borrowed from the heap.
#[derive(Clone, Copy)]
enum Number<'a> {
    Int(i64),
    Float(f64),
    /// An Integer past the fixnum range, as [`crate::bignum`] keeps it.
    Big(&'a [u8]),
}

impl<'a> Number<'a> {
    #[inline]
    fn of(scope: &'a HandleScope<'_>, value: Value) -> Option<Number<'a>> {
        if let Some(n) = value.as_fixnum() {
            return Some(Number::Int(n));
        }
        if let Some(f) = value.as_flonum() {
            return Some(Number::Float(f));
        }
        Number::boxed(scope, value)
    }

    fn boxed(scope: &'a HandleScope<'_>, value: Value) -> Option<Number<'a>> {
        let class = scope.class_object_of(value)?;
        if class == scope.class_object(Builtin::Float.id()) {
            let bytes = scope.bytes_of(value)?.try_into().ok()?;
            return Some(Number::Float(f64::from_le_bytes(bytes)));
        }
        if class == scope.class_object(Builtin::Integer.id()) {
            return scope.bytes_of(value).map(Number::Big);
        }
        None
    }

    fn to_f64(self) -> f64 {
        match self {
            Number::Int(n) => n as f64,
            Number::Float(f) => f,
            Number::Big(bytes) => wide(&BigInt::from_signed_bytes_le(bytes)),
        }
    }
}

/// A large Integer as the nearest Float, an infinity past the last.
fn wide(n: &BigInt) -> f64 {
    n.to_f64().unwrap_or(f64::NAN)
}

/// An exact total: a word, and what has not fitted one.
#[derive(Default)]
struct Exact {
    small: i64,
    large: Option<BigInt>,
}

impl Exact {
    #[inline]
    fn add(&mut self, n: i64) {
        match self.small.checked_add(n) {
            Some(small) => self.small = small,
            None => {
                self.add_large(BigInt::from(self.small));
                self.small = n;
            }
        }
    }

    fn add_large(&mut self, n: BigInt) {
        match &mut self.large {
            Some(large) => *large += n,
            None => self.large = Some(n),
        }
    }

    fn to_f64(&self) -> f64 {
        match &self.large {
            Some(large) => wide(&(large + self.small)),
            None => self.small as f64,
        }
    }

    fn value(&self, scope: &mut HandleScope<'_>) -> Value {
        match &self.large {
            Some(large) => crate::bignum::value(scope, &(large + self.small)),
            None => integer(scope, self.small),
        }
    }
}

fn integer(scope: &mut HandleScope<'_>, n: i64) -> Value {
    Value::fixnum(n).unwrap_or_else(|| crate::bignum::value(scope, &BigInt::from(n)))
}

/// What a sum has come to: CRuby's `rb_ary_sum` between two elements.
///
/// Integers are added exactly until the first Float, and from there on Floats
/// are, with the error of each addition carried beside the total.
#[derive(Default)]
struct Sum {
    exact: Exact,
    /// The total and its compensation, once there is a Float.
    float: Option<(f64, f64)>,
    /// A Float the sum started from, which is added when the first Float comes
    /// or at the end: Integers before that stay exact.
    first: Option<f64>,
    /// Whether there is an exact part only Ruby can add, a Rational.
    held: bool,
}

/// The places of a [`Sum`] in the Array Ruby keeps it in, which
/// `core/array.rb` describes: the fourth is Ruby's own.
const TOTAL: usize = 0;
const COMPENSATION: usize = 1;
const FIRST: usize = 2;

impl Sum {
    fn read(scope: &HandleScope<'_>, state: Value) -> Option<Sum> {
        let &[total, compensation, first, held] = array_elements_of(scope, state)? else {
            return None;
        };
        let mut sum = Sum {
            held: held != Value::NIL,
            ..Sum::default()
        };
        match Number::of(scope, total)? {
            Number::Int(n) => sum.exact.small = n,
            Number::Big(bytes) => sum.exact.large = Some(BigInt::from_signed_bytes_le(bytes)),
            Number::Float(f) => sum.float = Some((f, Number::of(scope, compensation)?.to_f64())),
        }
        if first != Value::NIL {
            sum.first = Some(Number::of(scope, first)?.to_f64());
        }
        Some(sum)
    }

    fn write(&self, scope: &mut HandleScope<'_>, state: Value) {
        let state = scope.root(state);
        let Some((f, c)) = self.float else {
            let total = self.exact.value(scope);
            array_set(scope, state, TOTAL, total);
            return;
        };
        let total = crate::float::value(scope, f);
        array_set(scope, state, TOTAL, total);
        let compensation = crate::float::value(scope, c);
        array_set(scope, state, COMPENSATION, compensation);
        array_set(scope, state, FIRST, Value::NIL);
    }

    /// Add one number, or answer false, having changed nothing, where a part
    /// Ruby holds has to be added first.
    #[inline]
    fn add(&mut self, number: Number<'_>) -> bool {
        if let Some((f, c)) = &mut self.float {
            Sum::compensate(f, c, number.to_f64());
            return true;
        }
        match number {
            Number::Int(n) => self.exact.add(n),
            Number::Big(_) | Number::Float(_) if self.held => return false,
            Number::Big(bytes) => self.exact.add_large(BigInt::from_signed_bytes_le(bytes)),
            Number::Float(x) => {
                let (mut f, mut c) = (self.exact.to_f64(), 0.0);
                if let Some(first) = self.first.take() {
                    Sum::compensate(&mut f, &mut c, first);
                }
                Sum::compensate(&mut f, &mut c, x);
                self.float = Some((f, c));
            }
        }
        true
    }

    /// Kahan and Babuska's compensated addition of `x`, with CRuby's rules for
    /// what is not finite: NaN stays, two infinities of different sign are
    /// NaN, and neither has an error to carry.
    #[inline]
    fn compensate(f: &mut f64, c: &mut f64, x: f64) {
        if f.is_nan() {
            return;
        }
        if !x.is_finite() {
            *f = if x.is_infinite() && f.is_infinite() && x != *f {
                f64::NAN
            } else {
                x
            };
            return;
        }
        if f.is_infinite() {
            return;
        }
        let t = *f + x;
        *c += if f.abs() >= x.abs() {
            (*f - t) + x
        } else {
            (x - t) + *f
        };
        *f = t;
    }

    /// Add `elements` from `at` on, and answer where it stopped.
    fn run(&mut self, scope: &HandleScope<'_>, elements: &[Value], mut at: usize) -> usize {
        while let Some(number) = elements
            .get(at)
            .and_then(|&element| Number::of(scope, element))
        {
            if !self.add(number) {
                break;
            }
            at += 1;
        }
        at
    }

    /// The answer, where nothing is left for Ruby to add.
    fn value(&self, scope: &mut HandleScope<'_>) -> Value {
        match (self.float, self.first) {
            (Some((f, c)), _) => crate::float::value(scope, f + c),
            (None, Some(first)) => crate::float::value(scope, first + self.exact.to_f64()),
            (None, None) => self.exact.value(scope),
        }
    }
}

/// [`Native::ArraySum`]: the sum of `array` from `initial` on, or else what
/// Ruby's `__sum_slow__` is given to go on with.
pub(super) fn sum(
    scope: &mut HandleScope<'_>,
    array: Value,
    initial: Value,
    block: bool,
) -> Result<Value, [Value; 4]> {
    let none = super::index_value(0);
    let (reached, sum, size) = {
        let scope = &*scope;
        let elements = array_slice_of(scope, array).unwrap_or(&[]);
        if elements.is_empty() {
            return Ok(initial);
        }
        let mut sum = Sum::default();
        match Number::of(scope, initial) {
            Some(Number::Float(f)) if !block => sum.first = Some(f),
            Some(number @ (Number::Int(_) | Number::Big(_))) => {
                if block {
                    return Err([initial, Value::TRUE, Value::NIL, none]);
                }
                sum.add(number);
            }
            _ => return Err([initial, Value::FALSE, Value::NIL, none]),
        }
        (sum.run(scope, elements, 0), sum, elements.len())
    };
    if reached == size {
        return Ok(sum.value(scope));
    }
    let at = super::index_value(reached);
    if sum.float.is_none() && sum.first.is_none() {
        let total = sum.exact.value(scope);
        return Err([total, Value::FALSE, Value::NIL, at]);
    }
    // An initial Float still waits only where `initial` is that Float.
    let first = sum.first.map_or(Value::NIL, |_| initial);
    let state = new_array(scope, &[Value::NIL, Value::NIL, first, Value::NIL]);
    sum.write(scope, state);
    Err([Value::NIL, Value::FALSE, state, at])
}

/// [`Native::SumAdd`] for a small Integer, or Floats that are all immediate,
/// and for what is no number: the answer where the call stands, with nothing
/// allocated.
#[inline(never)]
pub(super) fn add_light(scope: &mut HandleScope<'_>, state: Value, value: Value) -> Option<Value> {
    if Number::of(scope, value).is_none() {
        return Some(Value::FALSE);
    }
    let &[total, compensation, _, held] = array_elements_of(scope, state)? else {
        return None;
    };
    let (total, compensation) = if let Some(mut f) = total.as_flonum() {
        let mut c = compensation.as_flonum()?;
        let x = match value.as_flonum() {
            Some(x) => x,
            None => value.as_fixnum()? as f64,
        };
        Sum::compensate(&mut f, &mut c, x);
        (Value::flonum(f)?, Value::flonum(c)?)
    } else if held == Value::NIL {
        let total = total.as_fixnum()?.checked_add(value.as_fixnum()?)?;
        (Value::fixnum(total)?, Value::NIL)
    } else {
        return None;
    };
    let [storage, _] = scope.slots_of(state)?;
    scope.set_slot_of(storage, TOTAL, total);
    scope.set_slot_of(storage, COMPENSATION, compensation);
    Some(Value::TRUE)
}

/// [`Native::SumAdd`]: add `value` to the sum `state` holds, or answer false
/// where that is Ruby's to do.
pub(super) fn add(scope: &mut HandleScope<'_>, state: Value, value: Value) -> Value {
    let sum = {
        let scope = &*scope;
        Sum::read(scope, state).and_then(|mut sum| {
            let number = Number::of(scope, value)?;
            sum.add(number).then_some(sum)
        })
    };
    let Some(sum) = sum else {
        return Value::FALSE;
    };
    sum.write(scope, state);
    Value::TRUE
}

/// [`Native::SumRun`]: add the elements of `array` from `at` on to the sum
/// `state` holds, and answer the index of the first that is left.
pub(super) fn run(scope: &mut HandleScope<'_>, state: Value, array: Value, at: usize) -> usize {
    let (sum, reached) = {
        let scope = &*scope;
        let Some((mut sum, elements)) =
            Sum::read(scope, state).zip(array_elements_of(scope, array))
        else {
            return at;
        };
        let reached = sum.run(scope, elements, at);
        (sum, reached)
    };
    if reached > at {
        sum.write(scope, state);
    }
    reached
}

/// What a fold has come to.
enum Folded {
    Int(i64),
    Float(f64),
    Big(BigInt),
}

impl Folded {
    fn of(number: Number<'_>) -> Folded {
        match number {
            Number::Int(n) => Folded::Int(n),
            Number::Float(f) => Folded::Float(f),
            Number::Big(bytes) => Folded::Big(BigInt::from_signed_bytes_le(bytes)),
        }
    }

    fn value(&self, scope: &mut HandleScope<'_>) -> Value {
        match self {
            Folded::Int(n) => integer(scope, *n),
            Folded::Float(f) => crate::float::value(scope, *f),
            Folded::Big(n) => crate::bignum::value(scope, n),
        }
    }

    /// `self op number`, or `None`, having changed nothing, for an operator
    /// that is left to Ruby.
    #[inline]
    fn take(&mut self, op: Operator, number: Number<'_>) -> Option<()> {
        *self = match (&mut *self, number) {
            (Folded::Int(a), Number::Int(b)) => {
                let a = *a;
                let small = match op {
                    Operator::Add => a.checked_add(b),
                    Operator::Sub => a.checked_sub(b),
                    Operator::Mul => a.checked_mul(b),
                    Operator::And => Some(a & b),
                    Operator::Or => Some(a | b),
                    Operator::Xor => Some(a ^ b),
                };
                match small {
                    Some(small) => Folded::Int(small),
                    None => Folded::Big(large(op, BigInt::from(a), BigInt::from(b))),
                }
            }
            (Folded::Float(a), number) => Folded::Float(float(op, *a, number.to_f64())?),
            (Folded::Int(a), Number::Float(b)) => Folded::Float(float(op, *a as f64, b)?),
            (Folded::Big(a), Number::Float(b)) => Folded::Float(float(op, wide(a), b)?),
            (Folded::Int(a), Number::Big(b)) => {
                Folded::Big(large(op, BigInt::from(*a), BigInt::from_signed_bytes_le(b)))
            }
            (Folded::Big(a), number) => {
                let b = match number {
                    Number::Big(bytes) => BigInt::from_signed_bytes_le(bytes),
                    Number::Int(b) => BigInt::from(b),
                    Number::Float(_) => return None,
                };
                Folded::Big(large(op, std::mem::take(a), b))
            }
        };
        Some(())
    }
}

/// The operators [`inject`] knows.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Operator {
    Add,
    Sub,
    Mul,
    And,
    Or,
    Xor,
}

impl Operator {
    /// What `name` is of `class`, when that is the engine's own method and a
    /// program may call it.
    fn of(scope: &mut HandleScope<'_>, class: Builtin, name: SymbolId) -> Option<Operator> {
        let method = scope
            .lookup_method(class.id(), name)
            .filter(|method| method.visibility == Visibility::Public)?;
        match scope.definitions().get(method.body)? {
            Definition::Native(Native::NumOp(op)) => match op {
                BinOp::Add => Some(Operator::Add),
                BinOp::Sub => Some(Operator::Sub),
                BinOp::Mul => Some(Operator::Mul),
                _ => None,
            },
            Definition::Native(Native::IntBits(op)) => match op {
                BitOp::And => Some(Operator::And),
                BitOp::Or => Some(Operator::Or),
                BitOp::Xor => Some(Operator::Xor),
                _ => None,
            },
            _ => None,
        }
    }
}

fn float(op: Operator, a: f64, b: f64) -> Option<f64> {
    match op {
        Operator::Add => Some(a + b),
        Operator::Sub => Some(a - b),
        Operator::Mul => Some(a * b),
        _ => None,
    }
}

fn large(op: Operator, a: BigInt, b: BigInt) -> BigInt {
    match op {
        Operator::Add => a + b,
        Operator::Sub => a - b,
        Operator::Mul => a * b,
        Operator::And => a & b,
        Operator::Or => a | b,
        Operator::Xor => a ^ b,
    }
}

/// How far a fold came: its value, and the index of the first element that is
/// left.
pub(super) struct Fold {
    pub(super) value: Value,
    pub(super) at: usize,
    /// Whether none is.
    pub(super) done: bool,
}

/// [`Native::Inject`] of an operator's name: `array` folded from `initial`, or
/// its first element, as far as it goes here. `None` when `array` is not an
/// Array or is walked by an `each` of the program's.
pub(super) fn inject(
    scope: &mut HandleScope<'_>,
    array: Value,
    initial: Option<Value>,
    name: SymbolId,
) -> Option<Fold> {
    let class = class_of(scope, array)?;
    if !string_calls::walks_as_an_array(scope, class) {
        return None;
    }
    let elements = array_slice_of(scope, array)?;
    let (from, at) = match (initial, elements.first()) {
        (Some(initial), _) => (initial, 0),
        (None, Some(&first)) => (first, 1),
        (None, None) => (Value::NIL, 0),
    };
    let here = Fold {
        value: from,
        at,
        done: at >= elements.len(),
    };
    let size = elements.len();
    if here.done {
        return Some(here);
    }
    // Asked only for the classes the fold comes to, and a lookup can write to
    // the class table, which no borrowed element lives through.
    let Some(starts) = Number::of(scope, from).map(Folded::of) else {
        return Some(here);
    };
    let mut floats = None;
    let op = if matches!(starts, Folded::Float(_)) {
        floats = Operator::of(scope, Builtin::Float, name);
        floats
    } else {
        let integers = Operator::of(scope, Builtin::Integer, name);
        // An Integer with a Float is a Float from there on.
        if integers.is_some() {
            floats = Operator::of(scope, Builtin::Float, name);
        }
        integers
    };
    let Some(op) = op else {
        return Some(here);
    };
    let same = floats == Some(op);
    let mut folded = starts;
    let mut reached = at;
    {
        let scope = &*scope;
        for &element in array_elements_of(scope, array)?.get(at..)? {
            match &folded {
                Folded::Float(_) if !same => break,
                Folded::Big(n) if op == Operator::Mul && n.bits() > LONG_PRODUCT => break,
                _ => {}
            }
            let Some(number) = Number::of(scope, element) else {
                break;
            };
            if folded.take(op, number).is_none() {
                break;
            }
            reached += 1;
        }
    }
    if reached == at {
        return Some(here);
    }
    Some(Fold {
        value: folded.value(scope),
        at: reached,
        done: reached == size,
    })
}
