//! Which overridable methods a core method calls, held to what CRuby calls.
//!
//! The expectations are in `tests/overrides.txt`, measured by
//! `scripts/overrides-oracle.rb`; `tests/fixtures/overrides.rb` does the
//! measuring, on both engines.
//!
//! The core library is Ruby, so a method that calls another reaches a subclass's
//! override of it, where CRuby's C calls the function. That is a difference both
//! ways: a call CRuby does not make recurses without end when the override is
//! written through the caller, and one it makes and this does not is an override
//! nobody runs. The table compares every call a snippet makes, not one of them.

//! Skipped under miri: `rosicler_parse` calls into Prism, which is C.
#![cfg(not(miri))]

use rosicler_vm::Heap;
use rosicler_vm::compile;
use rosicler_vm::interp;

const RECORDER: &str = include_str!("fixtures/overrides.rb");
const TABLE: &str = include_str!("overrides.txt");
/// Where `unicode_normalize` finds the file its first call requires.
const STDLIB: &str = concat!(env!("CARGO_MANIFEST_DIR"), "/../../stdlib");

#[test]
fn core_methods_call_the_overrides_ruby_calls() {
    let rows = TABLE.lines().filter(|line| line.contains("  #=> ")).count();
    assert!(rows > 1600, "the table lost its cases: {rows} rows left");

    // One heap for every row: the recorders are made once, and a row makes its
    // own objects. The rows that differ come back as the message of a raise,
    // which is text as it stands where a value would be inspected.
    let source = format!(
        "$LOAD_PATH.unshift({STDLIB:?})\n{RECORDER}\nwrong = Overrides.disagreements(<<'END_OF_TABLE', 'rosicler')\n{TABLE}\n\
         END_OF_TABLE\nraise wrong.join(\"\\n\") unless wrong.empty?\n"
    );
    let parsed = rosicler_parse::parse(source.as_bytes());
    assert!(parsed.errors.is_empty(), "{:?}", parsed.errors);
    let iseq = compile::program(&parsed.program).expect("the recorder compiles");
    let mut heap = Heap::new();
    let mut frame = interp::Frame::new(iseq.locals.len());
    let mut scope = heap.scope();
    scope.bootstrap();
    rosicler_core::boot(&mut scope);
    match interp::eval_in(&mut scope, &mut frame, &iseq) {
        Ok(_) => {}
        Err(interp::Error::Uncaught { class, message }) => panic!("{class}:\n{message}"),
        Err(other) => panic!("{other}"),
    }
}
