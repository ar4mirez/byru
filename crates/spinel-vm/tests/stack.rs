//! What `eval.txt`'s rows cannot say of a stack that overflows (#130): that a
//! program meets the limit no sooner than on CRuby, that the core library is
//! left as it was wherever the overflow came, and that fibers resuming fibers
//! end too.

//! Skipped under miri: `spinel_parse` calls into Prism, which is C.
#![cfg(not(miri))]

use spinel_vm::Heap;
use spinel_vm::compile;
use spinel_vm::interp;

/// Run `source` against a booted heap and answer its value inspected.
fn eval(source: &str) -> String {
    let parsed = spinel_parse::parse(source.as_bytes());
    assert!(parsed.errors.is_empty(), "{source}: {:?}", parsed.errors);
    let iseq = compile::program(&parsed.program).expect("compiles");
    let mut heap = Heap::new();
    let mut frame = interp::Frame::new(iseq.locals.len());
    let mut scope = heap.scope();
    scope.bootstrap();
    spinel_core::boot(&mut scope);
    match interp::eval_in(&mut scope, &mut frame, &iseq) {
        Ok(value) => interp::inspect(&mut scope, value),
        Err(error) => panic!("{source}: {error}"),
    }
}

/// Recursions, and how many levels each goes on `ruby 4.0.9 (2026-10-23
/// revision 3e93b23afc)` with its default settings before it overflows: the
/// deepest there is, and those that take the most frames a level here, where
/// a core method is Ruby. Each calls `level` once a level.
const DEPTHS: &[(&str, &str, u32)] = &[
    ("proc", "$f = proc { level; $f.call }; $f.call", 13_101),
    (
        "format",
        "class A; def to_s = (level; format('%s', A.new)); end; A.new.to_s",
        5_234,
    ),
    (
        "to_ary",
        "class A; def to_ary = (level; a, b = A.new; a); end; A.new.to_ary",
        7_681,
    ),
    (
        "hash",
        "class A; def hash = (level; [A.new].hash); end; A.new.hash",
        5_627,
    ),
    (
        "Hash.new",
        "h = Hash.new { |t, k| level; t[k + 1] }; h[0]",
        9_358,
    ),
];

#[test]
fn a_recursion_goes_at_least_as_deep_as_on_ruby() {
    for (name, source, levels) in DEPTHS {
        let source = format!(
            "$n = 0\ndef level = ($n += 1) == {levels} && throw(:deep, $n)\n\
             begin\n  catch(:deep) {{ {source} }}\nrescue SystemStackError\n  $n\nend"
        );
        assert_eq!(eval(&source), levels.to_string(), "{name}");
    }
}

/// Each recursion starts near the limit, a frame deeper each time, so that it
/// is short and the overflow comes at each call of a level in turn: of the program's, and
/// of the core methods between them.
#[test]
fn an_overflow_leaves_no_lock_taken_and_no_recursion_guard_set() {
    let wrong = eval(
        "require 'set'
class A
  def inspect = [{ a: A.new }].inspect
  def ==(o) = [A.new] == [A.new]
  def eql?(o) = { a: A.new } == { a: A.new }
  def hash = [A.new].hash
end
class B
  S = Struct.new(:v)
  def inspect = S.new(Set[B.new]).inspect
  def ==(o) = S.new(B.new) == S.new(B.new)
  def hash = 1
end
class C; include Comparable; def <=>(o) = C.new == C.new ? 0 : 1; end
class M; def f = Thread::Mutex.new.synchronize { f }; end
def at(depth, &block) = depth == 0 ? block.call : at(depth - 1, &block)
runs = [-> { A.new.inspect }, -> { A.new == 1 }, -> { A.new.eql?(1) }, -> { A.new.hash },
        -> { B.new.inspect }, -> { B.new == 1 }, -> { C.new == 1 }, -> { M.new.f }]
wrong = []
at(99_800) do
  runs.each_with_index do |run, which|
    8.times do |phase|
      raised = begin; at(phase, &run); rescue SystemStackError; true; end
      held = [Kernel.__inspecting__, Array.__comparing__, Kernel.__hashing__,
              Set.__inspecting__, Struct.instance_variable_get(:@__open__) || [],
              Thread.current.__recursive__[:comparable] || [],
              Thread.current.__mutexes__].map(&:size)
      wrong << [which, phase, raised, held] unless raised == true && held.sum == 0
    end
  end
end
wrong.inspect",
    );
    assert_eq!(wrong, "\"[]\"");
}

/// Each fiber goes some way down before it resumes the next, so that the
/// limit is met in few fibers. CRuby raises the same when it can make no
/// more stacks, which depends on the machine.
#[test]
fn fibers_that_resume_fibers_without_end_raise() {
    assert_eq!(
        eval(
            "def f = Fiber.new { down(20_000) }.resume
def down(n) = n == 0 ? f : down(n - 1)
2.times.map { begin; f; rescue FiberError => e; e.message; end } + [Fiber.new { 5 }.resume]"
        ),
        "[\"can't allocate fiber stack: Cannot allocate memory\", \
         \"can't allocate fiber stack: Cannot allocate memory\", 5]"
    );
}
