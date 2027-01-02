//! A `Hash` whose pairs the program changed as `each` yielded them: each is an
//! Array of its own, as CRuby's is, so the Hash stays as it was. And keys and
//! Arrays that were given a singleton class, which are found as any other.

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
fn a_changed_pair_leaves_the_hash_as_it_was() {
    for n in SIZES {
        for change in ["pair.clear", "pair.pop", "pair[0] = 7", "pair[1] = 7"] {
            assert_eq!(
                answers(n, change),
                format!("[1, true, 1, nil, false, {n}, 5]"),
                "{n} pairs, {change}"
            );
        }
    }
}

#[test]
fn an_extended_pair_is_found_after_a_collection() {
    for n in SIZES {
        for change in [
            "pair.extend(M)",
            "pair.extend(M); pair.instance_variable_set(:@a, 1); pair.freeze",
        ] {
            let source = format!(
                "module M; end\n\
                 h = (0...{n}).to_h {{ |i| [\"k#{{i}}\", i] }}\n\
                 h.each {{ |pair| {change} }}\n\
                 GC.start\n\
                 [h[\"k1\"], h.key?(\"k1\"), h.fetch(\"k1\", :none), h[\"no\"],\n\
                 h.delete(\"k1\"), h.size, h[\"k1\"], h[\"k0\"]]"
            );
            assert_eq!(
                eval(&source),
                format!("[1, true, 1, nil, 1, {}, nil, 0]", n - 1),
                "{n} pairs, {change}"
            );
        }
        let source = format!(
            "module M; end\n\
             h = (0...{n}).to_h {{ |i| [\"k#{{i}}\", i] }}\n\
             h.each {{ |pair| pair.extend(M) }}\n\
             GC.start\n\
             h[\"k1\"] = 5\n\
             [h.size, h[\"k1\"], h.delete(\"k1\"), h.size]"
        );
        assert_eq!(
            eval(&source),
            format!("[{n}, 5, 5, {}]", n - 1),
            "{n} pairs"
        );
    }
}

#[test]
fn a_key_with_a_singleton_class_is_found_after_a_collection() {
    for n in SIZES {
        let source = format!(
            "module M; end\n\
             h = (0...{n}).to_h {{ |i| [\"k#{{i}}\".dup.extend(M).freeze, i] }}\n\
             key = \"k1\".dup.extend(M)\n\
             GC.start\n\
             found = [h[\"k1\"], h[key], h.key?(key), h.fetch(key, :none)]\n\
             h[key] = 5\n\
             found + [h.size, h[\"k1\"], h.delete(key), h.size]"
        );
        assert_eq!(
            eval(&source),
            format!("[1, 1, true, 1, {n}, 5, 5, {}]", n - 1),
            "{n} pairs"
        );
    }
}

#[test]
fn a_hash_is_whole_after_every_array_got_a_singleton_class() {
    for n in SIZES {
        let source = format!(
            "h = (0...{n}).to_h {{ |i| [\"k#{{i}}\", i] }}\n\
             h[\"k1\"]\n\
             ObjectSpace.each_object(Array) {{ |array| array.singleton_class unless array.frozen? }}\n\
             GC.start\n\
             h[\"new\"] = :new\n\
             [h[\"k1\"], h[\"new\"], h.key?(\"no\"), h.size]"
        );
        assert_eq!(
            eval(&source),
            format!("[1, :new, false, {}]", n + 1),
            "{n} pairs"
        );
    }
}
