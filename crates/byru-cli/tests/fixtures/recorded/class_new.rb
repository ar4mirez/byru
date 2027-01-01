# `new` of every kind of class, each way it is called, before and after
# `initialize`, `new` or an ancestor changed under a site that has run (#131).
# new: what a program can see. One line per case.
$n = 0
def t(label = nil)
  r = begin; yield.inspect; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end
  r = r.gsub(/0x\h+/, "0xX").gsub(/#<(Class|Module):0xX>/, '#<\1>')
  puts "#{$n += 1} #{label} #{r}"
end
class A; end
class B; def initialize(x = 1); @x = x; end; attr_reader :x; end
def mk(c, *a, **k, &b) = c.new(*a, **k, &b)
def m0(c) = c.new
def m1(c) = c.new(1)
def iv(o) = [o.class, o.instance_variables.map { |v| [v, o.instance_variable_get(v)] }]
t { iv(m0(A)) }
t { m1(A) }
t { A.new(1, 2) }
t { A.new(a: 1) }
t { A.new({a: 1}) }
t { A.new { } .class }
t { BasicObject.new(1) }
t { Object.new(1) }
t { BasicObject.new; 1 }
t { A.new(**{}).class }
t { A.new(*[]).class }
# defined, redefined, removed, undefined after use
class C1; end
t("before") { [m0(C1).class, (m1(C1) rescue $!.message)] }
class C1; def initialize(a = :d) = @a = a; end
t("def") { iv(m0(C1)) + iv(m1(C1)) }
class C1; def initialize(b = :e) = @b = b; end
t("redef") { iv(m0(C1)) + iv(m1(C1)) }
class C1; remove_method :initialize; end
t("rem") { [iv(m0(C1)), (m1(C1) rescue $!.message)] }
class C1; undef_method :initialize; end
t("undef") { m0(C1) }
t("undef1") { m1(C1) }
class C1; def initialize = @z = 1; end
t("back") { iv(m0(C1)) }
# superclass after the subclass was used
class P; end; class Q < P; end; class R < Q; end
t { iv(m0(R)) }
class P; def initialize = @p = 1; end
t { iv(m0(R)) }
class Q; def initialize; super; @q = 1; end; end
t { iv(m0(R)) }
class P; remove_method :initialize; end
t { iv(m0(R)) }
class P; undef_method :initialize; end
t { m0(R) }
# public, alias, define_method
class D; def initialize(a = 0) = @a = a; public :initialize; end
t { d = m0(D); d.initialize(5); iv(d) }
class D; alias setup initialize; private :initialize; end
t { d = m1(D); d.setup(7); iv(d) }
t { D.new.initialize }
class E1; define_method(:initialize) { |a = 3, &b| @a = a; @b = b&.call; :ignored }; end
t { iv(m0(E1)) + iv(E1.new(4) { 9 }) }
class E2; def go(a = 1) = @g = a; alias initialize go; end
t { iv(m0(E2)) + iv(m1(E2)) }
class E3; define_method(:initialize, E2.instance_method(:go).then { |m| B.instance_method(:initialize) }) rescue p $!.class; end
class E4; define_method(:initialize, &->(a = 2) { @l = a }); end
t { iv(m0(E4)) + iv(m1(E4)) }
# modules
module Mi; def initialize(*a) = (@mi = a; super()); end
class F; end
t { iv(m0(F)) }
class F; include Mi; end
t { iv(m0(F)) + iv(m1(F)) }
module Mp; def initialize(*a) = (@mp = a; super); end
class F; prepend Mp; end
t { iv(m1(F)) }
module Late; end
class G; include Late; end
t { iv(m0(G)) }
module Late; def initialize = @late = 1; end
t { iv(m0(G)) }
module Late; remove_method :initialize; end
t { iv(m0(G)) }
module Late2; end
class G; prepend Late2; end
m0(G)
module Late2; def initialize = (super; @late2 = 1); end
t { iv(m0(G)) }
# singleton class of the class does not change initialize, `new` there does
class H; def initialize(a = nil) = @a = a; end
m0(H)
class << H; def new(*a) = [:mine, super]; end
t { r = m1(H); [r[0], iv(r[1])] }
class << H; remove_method :new; end
t { iv(m1(H)) }
class << H; def allocate = raise("called"); end
t { iv(m1(H)) }
t { H.allocate }
def H.initialize = raise("no")
t { iv(m1(H)) }
# refinements
module Rf; refine(H) { def initialize(a = nil) = @refined = a }; end
using Rf
t { iv(H.new(3)) }
module Rn; refine(H.singleton_class) { def new(*a) = [:refined, a] }; end
using Rn
t { H.new(3) }
t { iv(m1(H)) }
# super
class I < B; def initialize(x, y = 2); super(x); @y = y; end; end
class J < I; def initialize(x) = super; end
class K < J; def initialize(*) = super; end
t { iv(m1(I)) + iv(m1(J)) + iv(m1(K)) }
class L; def initialize(a) = super; end
t { m1(L) }
class L2; def initialize(a) = super(); end
t { iv(m1(L2)) }
# keywords, blocks, jumps
class Kw; def initialize(a, b: 2, **r, &blk); @v = [a, b, r, blk&.call(a)]; end; end
t { iv(Kw.new(1, b: 3, c: 4) { |x| x + 1 }) }
t { iv(mk(Kw, 1, b: 3, c: 4) { |x| x + 1 }) }
t { Kw.new }
t { Kw.new(1, 2) }
t { m0(Kw) }
class Rq; def initialize(a:, b:); end; end
t { Rq.new(a: 1) }
t { Rq.new(a: 1, b: 2, c: 3) }
class Y; def initialize; @r = yield 1; end; end
t { Y.new { break 42 } }
t { iv(Y.new { next 5 }) }
t { Y.new }
t { catch(:x) { Y.new { throw :x, 8 } } }
t { Y.new { raise "in" } }
def ret(c) = (c.new { return 77 }; 0)
t { ret(Y) }
class Ret; def initialize = (@a = 1; return 5; @b = 2); end
t { iv(m0(Ret)) }
class BG; def initialize = @b = block_given?; end
t { iv(BG.new) + iv(BG.new { }) + iv(mk(BG) { }) + iv(mk(BG)) }
# other ways to call new
t { iv(B.send(:new, 2)) }
t { iv(B.public_send(:new, 2)) }
t { iv(B.method(:new).call(3)) }
t { [1, 2].map(&B.method(:new)).map(&:x) }
t { iv(Class.instance_method(:new).bind(B).call(4)) }
t { iv(Class.instance_method(:new).bind_call(B, 4)) }
t { iv(B.method(:new).to_proc.(6)) }
t { iv(B.method(:new).unbind.bind(B).call(1)) }
t { [A, B].map(&:new).map(&:class) }
t { B.method(:new).arity }
t { B.method(:new).parameters }
t { B.method(:new).owner }
t { B.method(:new).inspect }
class PN; private_class_method :new; def self.make = new; end
t { PN.new }
t { m0(PN) }
t { PN.make.class }
t { PN.send(:new).class }
t { PN.public_send(:new) }
class PN; public_class_method :new; end
t { m0(PN).class }
class UN; class << self; undef_method :new; end; end
t { m0(UN) }
t { UN.allocate.class }
# special classes
t { Class.new.class }
t { Class.new(B).new(8).x }
t { Class.new(1) }
t { Class.new(Class) }
t { Module.new.new }
t { Comparable.new }
t { Class.new(B) { def y = 1 }.new.y }
t { B.singleton_class.new }
t { Object.new.singleton_class.new }
t { A.new.singleton_class.allocate }
t { Class.allocate.new }
t { Class.allocate.allocate }
t { Class.allocate.new(1) }
t { Proc.new }
t { Class.new(Numeric).new.class.superclass }
t { Class.instance_method(:new).bind_call(Module).class }
class MyMod < Module; def initialize(a) = (@a = a; super() { def zz = 3 }); end
t { m = MyMod.new(1); o = Object.new.extend(m); [iv(m)[1], o.zz] }
class MyA < Array; def initialize(*a) = (super(3, 1); @a = a); end
class MyH < Hash; def initialize(a) = (super(); self[a] = 1); end
class MyS < String; def initialize(a) = super("x" * a); end
t { [MyA.new(2), iv(MyA.new(2))[1], MyH.new(4), MyS.new(3), MyS.new(3).class] }
t { [Array.new, Array.new(2), Array.new(2, 1), Array.new([1]), Array.new(2) { _1 }, Hash.new(4)[1], Hash.new { 5 }[1], Hash.new(capacity: 3), String.new, String.new("q"), Set.new([1]).to_a, Range.new(1, 2, true)] }
t { Array.new(-1) }
t { Array.new(1, 2, 3) }
t { Hash.new(1) { } }
t { Range.new(1) }
t { String.new(1) }
t { Hash.new(1, 2) }
t { Regexp.new("a+") }
t { Object.new.frozen? }
# copies of a class
t { d = B.dup; iv(d.new(5))[1] }
t { d = B.clone; d.new(5).x }
t { d = B.dup; d.class_eval { def initialize(z) = @z = z }; [iv(d.new(1))[1], iv(B.new(1))[1]] }
t { d = A.dup; d.class_eval { def initialize = @n = 1 }; [iv(d.new)[1], iv(A.new)[1]] }
t { x = PN2 = Class.new { private_class_method :new }; x.dup.new }
t { ArgumentError.dup.new("a").message }
t { Array.dup.new(2).size }
t { String.dup.new("ab") == "ab" }
# inherited
class Inh; def self.inherited(k) = (super; k.class_eval { def initialize = @from = :hook }); end
class Inh2 < Inh; end
t { iv(Inh2.new) }
t { iv(Class.new(Inh).new)[1] }
t { iv(Inh.new) }
# where it was called from
class W; def initialize(x = nil); @c = caller_locations(0, 4).map { |l| [l.lineno, l.label] }; @m = __method__; @n = __callee__; end; attr_reader :c, :m, :n; end
t { w = m0(W); [w.c, w.m, w.n] }
t { w = W.new(1); [w.c, w.m] }
class Wr; def initialize(x) = raise("here"); end
def bt(c, *a) = (begin; c.new(*a); rescue Exception => e; e.backtrace.first(3).map { |l| l.sub(/^.*?:/, "") }; end)
t { bt(Wr, 1) }
def so(c) = (c.new; :no)
class Deep; def initialize = Deep.new; end
t { so(Deep) }
t { iv(m0(A)) }
class Deep2; def initialize(n) = (@k = n > 0 ? Deep2.new(n - 1) : nil); def d = @k ? 1 + @k.d : 0; end
t { Deep2.new(1500).d }
class Cnt; @@n = 0; def initialize = (@@n += 1; Cnt.new); def self.n = @@n; end
t { begin; Cnt.new; rescue SystemStackError; Cnt.n.between?(3000, 100_000); end }
# trace
def tr(*ev); r = []; tp = TracePoint.new(*ev) { |x| r << [x.event, x.method_id, x.defined_class] if x.path == __FILE__ }; tp.enable { yield }; r; end
t { tr(:call, :return) { B.new(1) } }
t { tr(:call, :return) { A.new } }
t { tr(:call, :return) { E1.new } }
# redefining Object's or BasicObject's own
class Object; def initialize(*a) = (@obj = a if a == [:mark]); private :initialize; end
t { iv(A.new(:mark)) }
t { iv(m1(A)) }
t { iv(m0(A)) }
class Object; remove_method :initialize; end
t { m1(A) }
t { iv(m0(A)) }
class BasicObject; alias old_i initialize; def initialize(*a) = (@bo = a if a == [:mark]); private :initialize; end
t { iv(A.new(:mark)) }
t { iv(m0(A)) }
class BasicObject; alias initialize old_i; private :initialize; end
t { m1(A) }
t { iv(m0(A)) }
class Class; alias new0 new; def new(*a, **k, &b) = (r = new0(*a, **k, &b); $seen = self; r); end
t { iv(m1(B)) + [$seen] }
t { Struct.new(:a).new(1).a }
class Class; alias new new0; end
t { iv(m1(B)) }
# threads, fibers, ractors, GC
t { 4.times.map { |i| Thread.new { 200.times.map { B.new(i).x }.uniq } }.map(&:value) }
t { Fiber.new { Fiber.yield B.new(1).x; m1(C1) rescue $!.class }.then { |f| [f.resume, f.resume] } }
t { GC.stress = true; r = [iv(B.new("a" + "b")), ArgumentError.new("x" + "y").message, mk(Kw, "p" + "q", b: "r" + "s") { |z| z + "t" }.instance_variable_get(:@v)]; GC.stress = false; r }
class Rc; def initialize(a) = @a = a; attr_reader :a; end
Warning[:experimental] = false
t { Ractor.new { [Rc.new(4).a, A.new.class, ArgumentError.new("r").message, Struct.new(:q).new(1).q] }.value }
