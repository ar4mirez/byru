# `super` with no method above it, which a `method_missing` answers: from every
# kind of method, with every kind of argument, and as methods come and go.
def t(label)
  r = begin
    yield.inspect
  rescue NoMethodError
    "NoMethodError(#{$!.name.inspect}): #{$!.message}"
  rescue Exception
    "#{$!.class}: #{$!.message}"
  end
  puts "#{label}: #{r.gsub(/0x[0-9a-f]+/, 'XX')}"
end
class A
  def method_missing(m, *a, **k, &b) = [:mm, m, a, k, b&.call(1)]
end
class RTM < A; def respond_to_missing?(*) = (puts "ASKED"; false); def go = super; end
t("rtm") { RTM.new.go }
class B < A
  def z = super
  def z0(a, b = 2, *c, d:, e: 5, **f, &g) = super
  def z1(a) = super()
  def z2(a) = super(a, *[1, 2], k: 1)
  def z3(h) = super(**h)
  def z4(&b) = super(&b)
  def z5(&b) = super(&nil)
  def z6 = super { |x| x + 10 }
  def z7 = [1, 2].map { |x| super() }
  def z8(a) = [1].map { super(a) }
  def z9(...) = super(...)
  def za(*) = super(*)
  def zb(**) = super(**)
  def zc(&) = super(&)
  def x=(v); super; end
  def []=(a, b); super; end
  def [](a) = super
  def +(o) = super
  def !; super; end
  def -@ = super
  def pred? = super
  def inspect = "#<B>"
  private def priv = super
  def callpriv = priv
  protected def prot = super
  def callprot = prot
  alias al z
  alias_method :al2, :z0
  define_method(:dm) { super() }
  define_method(:dm1) { |a, *b| super(a, *b) }
  def self.sm = super
end
b = B.new
t("z") { b.z }
t("z blk") { b.z { |x| x + 1 } }
t("z0") { b.z0(1, d: 4) { 9 } }
t("z0 full") { b.z0(1, 3, 5, 6, d: 4) }
t("z1") { b.z1(1) }; t("z1 blk") { b.z1(1) { 5 } }
t("z2") { b.z2(0) }; t("z3") { b.z3({ a: 1 }) }; t("z3e") { b.z3({}) }
t("z4") { b.z4 { 7 } }; t("z5") { b.z5 { 7 } }; t("z6") { b.z6 }; t("z7") { b.z7 }; t("z8") { b.z8(3) }
t("z9") { b.z9(1, a: 2) { 3 } }; t("za") { b.za(1, 2) }; t("zb") { b.zb(a: 1) }; t("zc") { b.zc { 4 } }
t("x=") { b.x = 1 }; t("x= send") { b.send(:x=, 1) }; t("[]=") { b[1] = 2 }; t("[]") { b[1] }; t("+") { b + 1 }; t("!") { b.! }; t("-@") { -b }; t("pred?") { b.pred? }
t("callpriv") { b.callpriv }; t("callprot") { b.callprot }
t("al") { b.al }; t("al2") { b.al2(1, d: 2) }
t("dm") { b.dm }; t("dm1") { b.dm1(1, 2) }
t("send") { b.send(:z) }; t("method") { b.method(:z).call }; t("umethod") { B.instance_method(:z).bind_call(b) }
t("super_method") { b.method(:z).super_method }
t("sm none") { B.sm }
class << B; def method_missing(m, *a) = [:smm, m, a]; end
t("sm") { B.sm }
t("singleton") { o = A.new; def o.qq(a) = super; o.qq(1) }
t("singleton none") { o = Object.new; def o.inspect = "O"; def o.qq(a) = super; o.qq(1) }
module M; def mm1 = super; def mm2(a) = super(a + 1); end
class C < A; include M; end
t("module") { C.new.mm1 }; t("module args") { C.new.mm2(1) }
class CP < A; prepend M; end
t("prepend") { CP.new.mm1 }
t("extend") { A.new.extend(M).mm2(3) }
module MM; def method_missing(m, *a) = [:from_module, m, a]; def respond_to_missing?(*) = true; end
class D; include MM; def dd(a) = super; end
t("mm in module") { D.new.dd(1) }
class Priv; def pp1 = super; private def method_missing(m, *a) = [:priv, m, a]; end
t("private mm") { Priv.new.pp1 }
class Sup; def s1 = super; def method_missing(m, *a) = m == :s2 ? 1 : super; def inspect = "I"; end
t("mm calls super") { Sup.new.s1 }
t("mm calls super arg") { Sup.new.s9(1) }
class Only; def o1 = method_missing(:x); def inspect = "I"; end
class BO < BasicObject; def b1 = super; def b2(a) = super; def method_missing(m, *a) = [:bo, m, a]; end
t("BasicObject mm") { BO.new.b2(2) }
class BO2 < BasicObject; def b1 = super; def b2(a) = super(a); end
t("BasicObject none") { BO2.new.b2(2) }
# no method_missing of the program's
class N; def n1 = super; def n2(a, k: 1) = super; def self.n3 = super; def inspect = raise("inspect called"); define_method(:n4) { |x| super(x) }; def n5 = [1].each { super() }; alias n6 n1; private def n7 = super; def n8 = n7; end
t("none") { N.new.n1 }; t("none args") { N.new.n2(1, k: 2) }; t("none sing") { N.n3 }; t("none dm") { N.new.n4(1) }; t("none dmblk") { N.new.n5 }
t("none alias") { N.new.n6 }; t("none priv") { N.new.n8 }
t("none recv") { begin; N.new.n1; rescue NoMethodError => e; [e.receiver.class, e.name, e.args]; end }
t("none anon") { Class.new { def q = super }.new.q }
t("none nil") { def nil.foo = super; nil.foo }
t("none true") { def true.foo = super; true.foo }
module Mo; def self.zz = super; end
t("none module") { Mo.zz }
t("none main") { def self.mainm = super; mainm }
t("none struct") { S = Struct.new(:a) { def q = super }; S.new(1).q }
# refinements
module R; refine A do; def rr(a) = super; def r2 = super(); end; refine String do; def srr = super; end; end
module RT; using R; def self.go = A.new.rr(1); def self.go2 = A.new.r2; def self.str = "x".srr; end
t("refined") { RT.go }; t("refined()") { RT.go2 }; t("refined str") { RT.str }
module R3; refine A do; def method_missing(m, *a) = [:refined_mm, m]; end; end
module RT3; using R3; class E3 < A; def e = super; end; def self.go = E3.new.e; def self.go2 = A.new.nope; end
t("refined mm") { RT3.go }; t("refined mm call") { RT3.go2 }
# undefined method_missing / undef parent
class U < A; undef_method :method_missing; def u = super; def inspect = "U"; end
t("undef mm") { U.new.u }
class P0 < A; def pu = 1; end; class P1 < P0; undef_method :pu; end; class P2 < P1; def pu = super; end
t("undef parent") { P2.new.pu }
# appearing later
class L0; def inspect = "L"; end; class L1 < L0; def l = super; def l2(a) = super(a); end
l = L1.new
f = -> { [begin l.l rescue $!.class end, begin l.l2(3) rescue $!.class end] }
t("later 0") { 3.times.map { f.() } }
class L0; def method_missing(m, *a) = [:late, m, a]; end
t("later mm") { 3.times.map { f.() } }
class L0; def l = :parent; def l2(a) = [:parent, a]; end
t("later parent") { 3.times.map { f.() } }
class L0; remove_method :l; end
t("parent gone") { 3.times.map { f.() } }
class L1; def method_missing(m, *a) = [:nearer, m]; end
t("nearer mm") { 3.times.map { f.() } }
class L1; remove_method :method_missing; end; class L0; remove_method :method_missing; end
t("mm gone") { 3.times.map { f.() } }
module LM; def l = :in_module; end; L1.include(LM)
t("module later") { 3.times.map { f.() } }
def l.method_missing(m, *a) = [:single, m]
t("singleton mm") { L0.class_eval { remove_method :l2 }; LM.remove_method(:l); 3.times.map { f.() } }
# control flow and frames
class BR < A; def br = super { |x| break x + 100 }; def rt; super { |x| return x + 200 }; 1; end; def ens; super; ensure; $e = 1; end; end
t("break") { BR.new.br }; t("return") { BR.new.rt }; t("ensure") { [BR.new.ens, $e] }
class Loc; def lo = super; def method_missing(m, *a) = [caller(0).map { |l| l[/\d+:in .*/] }.first(3), __method__, __callee__]; end
t("caller") { Loc.new.lo }
class Loc2; def lo(*) = super; def method_missing(m, *a) = raise("boom"); end
t("bt") { begin Loc2.new.lo rescue $!.backtrace.first(2).map { |l| l[/\d+:in .*/] } end }
class NBT; def lo = super; end
t("bt none") { begin NBT.new.lo rescue $!.backtrace.first(3).map { |l| l[/\d+:in .*/] } end }
class Ar < A; def a1 = super; end
class Strict; def s(a) = super; def method_missing(m) = m; end
t("mm arity") { Strict.new.s(1) }
class Mut < A; def m(a, *r); a += 1; r << 9; super; end; end
t("mutated") { Mut.new.m(1, 2) }
class KwH; def k(**o) = super; def m2(o) = super(o); def k2(*a) = super(*a); ruby2_keywords def k3(*a) = super(*a); def method_missing(m, *a, **k) = [a, k]; end
t("kw") { KwH.new.k(a: 1) }; t("hash") { KwH.new.m2({ a: 1 }) }; t("splat hash") { KwH.new.k2({ a: 1 }) }; t("r2k") { KwH.new.k3(1, a: 1) }
class H2; def k(**o) = super; def method_missing(m, *a) = a; end
t("kw to rest") { H2.new.k(a: 1) }; t("no kw to rest") { H2.new.k }
t("respond_to") { b.respond_to?(:nope) }
t("defined") { Class.new(A) { def d = defined?(super) }.new.d }
t("defined parent") { Class.new(Class.new(A) { def d = 1 }) { def d = defined?(super) }.new.d }
t("init") { Class.new { def initialize(a) = super(a) }.new(1) }
t("method_missing super none") { Class.new { def inspect = "Q"; def method_missing(m, *a) = super(m, *a) }.new.foo(1) }
t("mm super renamed") { Class.new { def inspect = "Q"; def self.name = "Q"; def method_missing(m, *a) = super(:other) }.new.foo(1) }
t("many") { b2 = Class.new(A) { def z(a) = super }.new; 5000.times.map { |i| b2.z(i)[2] == [i] }.all? }
t("prepend chain") { m = Module.new { def w = [:pre, super] }; Class.new(A) { prepend m; def w = [:own, super] }.new.w }
t("Comparable") { Class.new { def <=>(o) = super; def inspect = "J" }.new <=> 1 }
t("to_s") { Class.new(A) { def to_str = super }.new.to_str }
t("freeze") { b.dup.freeze.z }
t("instance_exec") { Class.new(A) { def z(&k) = instance_exec(&k); def y = instance_exec { super() } }.new.y }
t("class_eval def") { Class.new(A) { class_eval("def ce(a) = super", "f.rb", 1) }.new.ce(4) }
t("eval super") { Class.new(A) { def ev(a) = eval("super(a)"); def ez(a) = eval("super") }.new.then { [_1.ev(1), _1.ez(2)] } }
t("fiber") { Fiber.new { b.z }.resume }; t("thread") { Thread.new { b.z }.value }
t("ractor") { Ractor.new { Class.new { def q = super; def method_missing(m, *) = m }.new.q }.value }
t("lambda method") { Class.new(A) { l = lambda { |x| super(x) }; define_method(:lm, &l) }.new.lm(1) }
t("dm zsuper block args") { Class.new(A) { define_method(:q) { |a, &b| super(a, &b) } }.new.q(1) { 8 } }
t("dm from method") { Class.new(A) { define_method(:nn, B.instance_method(:z)) rescue define_method(:nn) { 0 } }.new.nn }
# `super` in a `method_missing`, which says what the call that reached it was
class Q; def inspect = "Q"; def go = super; end
t("mm super in a block") { Class.new(Q) { def method_missing(n, *a) = [1].each { super } }.new.go }
t("mm super in blocks") { Class.new(Q) { def method_missing(n, *a) = [1].each { [1].map { super } } }.new.go }
t("mm super in a lambda") { Class.new(Q) { def method_missing(n, *a) = [1].each { -> { super }.call } }.new.go }
t("mm super in a string") { Class.new(Q) { def method_missing(n, *a) = [1].each { eval("super") } }.new.go }
t("mm super in a block, call") { Class.new(Q) { def method_missing(n, *a) = [1].each { super } }.new.nope }
t("mm calls other") { Class.new(Q) { def method_missing(n, *a) = n == :go ? other() : super }.new.go }
t("mm calls other in a block") { Class.new(Q) { def method_missing(n, *a) = n == :go ? [1].each { other() } : [1].each { super } }.new.go }
t("mm super to mm") { Class.new(Class.new(Q) { def method_missing(n, *a) = [1].each { super } }) { def method_missing(n, *a) = [1].each { super } }.new.go }
t("mm super to mm, call") { Class.new(Class.new(Q) { def method_missing(n, *a) = super }) { def method_missing(n, *a) = super }.new.nope }
t("mm by define_method") { Class.new(Q) { define_method(:method_missing) { |n, *a| [1].each { super(n, *a) } } }.new.go }
