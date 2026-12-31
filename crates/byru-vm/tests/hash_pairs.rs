//! A `Hash` whose pairs the program cut short through `each`, which yields the
//! pair the Hash itself keeps: a missing key or value reads as nil.
//!
//! CRuby hands out a fresh pair, so it is not the oracle here: these are the
//! answers of `pair[0]` and `pair[1]` in `core/hash.rb`.

//! Skipped under miri: `byru_parse` calls into Prism, which is C.
#![cfg(not(miri))]

use byru_vm::Heap;
use byru_vm::compile;
use byru_vm::interp;

/// Run `source` against a booted heap and inspect its value.
fn eval(source: &str) -> String {
    let parsed = byru_parse::parse(source.as_bytes());
    assert!(parsed.errors.is_empty(), "{:?}", parsed.errors);
    let iseq = compile::program(&parsed.program).expect("compiles");
    let mut heap = Heap::new();
    let mut frame = interp::Frame::new(iseq.locals.len());
    let mut scope = heap.scope();
    scope.bootstrap();
    byru_core::boot(&mut scope);
    match interp::eval_in(&mut scope, &mut frame, &iseq) {
        Ok(value) => interp::inspect(&mut scope, value),
        Err(other) => panic!("{source}: {other}"),
    }
}

/// The answers for a Hash of `n` String keys after `change` ran on each pair.
fn answers(n: usize, change: &str) -> String {
    eval(&format!(
        "h = (0...{n}).to_h {{ |i| [\"k#{{i}}\", i] }}\n\
         h.each {{ |pair| {change} }}\n\
         found = [h[\"k1\"], h.key?(\"k1\"), h.fetch(\"k1\", :none), h[nil], h.key?(nil)]\n\
         h[\"k1\"] = 5\n\
         found + [h.size, h[\"k1\"]]"
    ))
}

/// Few enough pairs to be scanned, and enough to have a table.
const SIZES: [usize; 2] = [2, 20];

#[test]
fn an_emptied_pair_is_no_longer_found() {
    for n in SIZES {
        for change in ["pair.shift; pair.shift", "pair.clear"] {
            assert_eq!(
                answers(n, change),
                format!("[nil, false, :none, nil, false, {}, 5]", n + 1),
                "{n} pairs, {change}"
            );
        }
    }
}

#[test]
fn a_pair_without_its_value_answers_nil_and_takes_a_new_one() {
    for n in SIZES {
        assert_eq!(
            answers(n, "pair.pop"),
            format!("[nil, true, nil, nil, false, {n}, 5]"),
            "{n} pairs"
        );
    }
}
