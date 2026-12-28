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
    // More than the default, which 100,000 levels that each clean up pass.
    scope.set_budget(Some(1_000_000_000));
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

/// What each level of a recursion that overflows does on the way out, where
/// a `rescue` runs and lets the error go on. Every level's `ensure` calls
/// methods, and each of them ends: CRuby skips a few near the limit.
#[test]
fn an_ensure_has_room_until_a_rescue_takes_the_overflow() {
    for (clause, deep) in [
        ("rescue => e; one(1)", 5),
        ("rescue ArgumentError; one(1)", 50),
        ("rescue *[ArgumentError, TypeError]; one(1)", 50),
        ("rescue Exception; raise", 5),
        ("rescue Exception => e; one(1); raise e", 50),
        ("rescue SystemStackError; raise 'other'", 50),
    ] {
        let skipped = eval(&format!(
            "$in = $out = 0
def one(n) = n == 0 ? 0 : one(n - 1)
def f
  $in += 1
  begin; f; {clause}; ensure; [1].each {{ break }}; one({deep}); $out += 1; end
end
def at(depth, &block) = depth == 0 ? block.call : at(depth - 1, &block)
at(90_000) {{ begin; f; rescue Exception; end }}
[$in >= 9_000, $in - $out]"
        ));
        assert_eq!(skipped, "[true, 0]", "{clause}");
    }
}

/// However an overflow is dropped, near the limit or far from it, the next
/// one comes no deeper, and its `ensure`s have as much room.
#[test]
fn an_overflow_dropped_without_a_rescue_leaves_the_limit_where_it_was() {
    let wrong = eval(
        "def one(n) = n == 0 ? 0 : one(n - 1)
def g; $in += 1; begin; g; ensure; one(50); $out += 1; end; end
def measure
  $in = $out = 0
  begin; g; rescue SystemStackError; end
  [$in, $out]
end
def at(depth, &block) = depth == 0 ? block.call : at(depth - 1, &block)
def r = r
def a; r; ensure; return 7; end
def b; [1].each { begin; r; ensure; break; end }; end
def c; while true; begin; r; ensure; break; end; end; at(5) {}; end
def d; n = 0; while (n += 1) < 3; begin; r; ensure; next; end; end; end
def e; catch(:t) { begin; r; ensure; throw :t; end }; end
def h; [1].each { begin; r; ensure; next; end }; end
def i; lambda { begin; r; ensure; return 7; end }.call; end
def j; [1].each { begin; r; ensure; return 7; end }; end
def k; begin; r; ensure; raise 'x'; end; rescue; end
def l
  while true
    begin; r; ensure; begin; break; ensure; one(1); end; end
  end
end
def m; defined?(r.foo); end
wrong = []
first = nil
at(95_000) do
  [:a, :b, :c, :d, :e, :h, :i, :j, :k, :l, :m].each do |way|
    [0, 4_900].each do |depth|
      first ||= measure
      at(depth) { send(way) }
      again = measure
      wrong << [way, depth, first, again] unless again == first && again[0] == again[1]
    end
  end
end
wrong.inspect",
    );
    assert_eq!(wrong, "\"[]\"");
}

/// A method whose locals fill the operand stack long before its frames reach
/// their limit, which its calls do not count. Its `ensure` makes a call that
/// does. A deep recursion that returned leaves room that is not counted at all.
#[test]
fn an_ensure_has_room_however_many_values_the_stack_holds() {
    let locals: String = (0..104).map(|n| format!("v{n} = ")).collect();
    let answer = eval(&format!(
        "def clean(*rest, &block) = $out += 1
def f; {locals}nil; $in += 1; begin; f; ensure; clean(1, 2); end; end
def down(n) = n == 0 ? 0 : down(n - 1)
def measure
  $in = $out = 0
  begin; f; rescue SystemStackError; end
  $in - $out
end
fresh = measure
down(90_000)
[fresh, measure, measure]"
    ));
    assert_eq!(answer, "[0, 0, 0]");
}

/// Calls the interpreter makes between two instructions of a method whose
/// locals have passed the limit on values since they were last counted. The
/// first program is what CRuby 4.0.9 rescues.
#[test]
fn a_finalizer_or_a_signal_past_the_limit_runs_and_raises_nothing_of_its_own() {
    let locals: String = (0..104).map(|n| format!("v{n} = ")).collect();
    let finalizers = eval(&format!(
        "$got = $ens = 0
def fin = proc {{ $got += 1 }}
$a = Array.new(12_400) {{ o = Object.new; ObjectSpace.define_finalizer(o, fin); o }}
def f(n); {locals}nil; $a[n] = nil; 'y' * 20_000; f(n + 1); end
e = begin; begin; f(0); ensure; $ens += 1; end; rescue SystemStackError => e; e.message; end
[e, $ens, $got > 0]"
    ));
    assert_eq!(finalizers, "[\"stack level too deep\", 1, true]");

    let signal = eval(&format!(
        "$got = 0; $deep = false
trap(:USR1) {{ [1].each {{ |n| $got += n }} }}
def down(n) = n == 0 ? 0 : down(n - 1)
def f(n); {locals}nil; if n == 0; $deep = true; while $got == 0; end; :back; else f(n - 1); end; end
down(90_000)
t = Thread.new {{ sleep 0.001 until $deep; Process.kill(:USR1, Process.pid) }}
[f(20_000), $got, t.join.nil?]"
    ));
    assert_eq!(signal, "[:back, 1, false]");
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
