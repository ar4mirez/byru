# `new` of Struct classes and their subclasses: every form of arguments, and
# what a subclass or a later definition does to `initialize` (#131).
$n = 0
def t; r = begin; yield.inspect; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end; puts "#{$n += 1} #{r.gsub(/0x\h+/, "0xX")}"; end
S0 = (Struct.new() rescue nil); S1 = Struct.new(:a); S2 = Struct.new(:a, :b); S3 = Struct.new(:a, :b, :c)
KT = Struct.new(:a, :b, keyword_init: true); KF = Struct.new(:a, :b, keyword_init: false); KN = Struct.new(:a, :b, keyword_init: nil)
ARGS = [[[], {}], [[1], {}], [[1, 2], {}], [[1, 2, 3], {}], [[nil, 2], {}], [[], {a: 1}], [[], {b: 2, a: 1}], [[], {z: 1}], [[], {a: 1, z: 2, y: 3}], [[1], {b: 2}], [[1, 2], {b: 2}], [[{a: 1}], {}], [[{a: 1}, 2], {}], [[{z: 1}], {}], [[[1, 2]], {}], [[{}], {}]]
[S0, S1, S2, S3, KT, KF, KN].compact.each { |k| ARGS.each { |a, h| t { k.new(*a, **h) }; t { k[*a, **h] } } }
t { S2.new(1, 2).to_a.tap { |a| a << 3 } }
t { a = [1, 2]; s = S2.new(*a); a << 3; s.a = 9; [a, s.to_a, s.size] }
t { s = S2.new(1); s.b = 4; [s, s.to_a.size, s.b] }
t { S2.new(1, 2).then { |s| [s.a, s.b, s[0], s["b"], s[:a], s.to_h, s.members, s.each.to_a, s.values, s.dig(:a), s.size] } }
t { S2.new(1, 2) { raise } }
t { S2.new.instance_variables }
t { S2.members }
t { S2.keyword_init? }
t { KT.keyword_init? }
t { KT.inspect }
t { S2.instance_methods(false).sort }
t { [S2.method(:new).arity, S2.method(:new).parameters, S2.method(:[]).arity, S2.method(:new).owner.inspect, S2.method(:new).name, S2.method(:[]).name] }
t { S2.singleton_methods.sort }
t { S2.instance_method(:initialize).owner }
t { S2.instance_method(:initialize).arity }
t { Struct.instance_method(:initialize).parameters }
t { S2.private_instance_methods(false) }
class A1 < S2; end
class A2 < S2; def initialize(a) = (super(a, a * 2); @x = 1); attr_reader :x; end
class A3 < S2; def initialize(*) = (self.a = 5; @seen = [a, b]; super); attr_reader :seen; end
class A4 < S2; def initialize(a) = (self.a = a); end
class A5 < S2; def initialize(a, b) = super; end
class A6 < S2; def initialize(a:, b: 3) = super(a, b); end
class A7 < A2; def initialize(z) = super(z + 1); end
class A8 < S2; def initialize(*a) = (self.a = 7; begin; super(1, 2, 3); rescue => e; @e = e.message; end); end
class A9 < S2; def initialize(*a) = (self.a = 7; begin; super(a: 1, zz: 3); rescue => e; @e = e.message; end); end
class A10 < S2; def initialize(a) = super(a:, b: 1); end
class A11 < KT; def initialize(a) = super(a:, b: 1); end
t { [A1.new(1), A1[1, 2], A1.members, A1.new(a: 3)] }
t { [A2.new(2), A2.new(2).x, A2[3]] }
t { [A3.new(1, 2), A3.new(1, 2).seen, A3.new] }
t { A4.new(3) }
t { A5.new(3, 4) }
t { A5.new(3) }
t { A6.new(a: 1) }
t { A7.new(1) }
t { s = A8.new; [s, s.instance_variable_get(:@e)] }
t { s = A9.new; [s, s.instance_variable_get(:@e)] }
t { A10.new(1) }
t { A11.new(1) }
t { A1.new(1, 2, 3) }
t { A2.new }
t { A2.new(1, 2) }
M = Struct.new(:class, :size, :hash, :new, :members, :initialize, :method, :send, :freeze, :allocate, :object_id, :superclass, :hash_code)
t { M.new(1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13).each.to_a }
t { M.new(1).each.to_a.size }
t { M.new(class: 1, size: 2).each.to_a }
t { s = M.new(1, 2); [s.class, s.size, s[:class]] }
CS = Struct.new(:class, :x); t { CS.new(1, 2).to_a }; t { CS.new(x: 2).to_a }; t { CS.new(1, 2, 3) }
class CN < S2; def class = Integer; end
t { CN.new(1, 2).to_a }
t { CN.new(1, 2, 3) }
t { CN.new(b: 2).to_a }
B1 = Struct.new(:a) { def initialize(x) = super(x + 1); def dbl = a * 2; def self.make = new(1) }
t { [B1.new(1), B1.make, B1.new(1).dbl] }
B2 = Struct.new(:a) { def self.new(*a) = [:own, super] }
class B3 < S2; class << self; def new(a) = super(a, :n); end; end
t { [B3.new(1), (B3[1, 2] rescue $!.message)] }
class B4 < S2; private_class_method :new; end
t { B4.new(1) }
t { B4[1] }
class B5 < S2; def self.allocate = raise("alloc"); end
t { B5.new(1, 2) }
t { S2.allocate }
t { s = S2.allocate; s.b = 1; s }
t { S2.allocate.a }
t { S2.allocate.to_a }
t { Struct.new }
t { Struct.new("lower") }
t { Struct.new(:a, :a) }
t { Struct.new("Abc1", :a).new(1) }
t { Class.new(Struct).new(:q).new(3) }
# redefined after use
R1 = Struct.new(:a); def r1 = R1.new(1)
t { r1 }
class R1; def initialize(x) = super(x * 10); end
t { [r1, R1[2]] }
class R1; remove_method :initialize; end
t { r1 }
module RM; def initialize(*a) = (super; self.a = [a]); end
class R1; include RM; end
t { r1 }
R1.prepend(RM); t { r1 }
class R1; undef_method :initialize; end
t { S1.new(4) }
# equality, freezing, copies, Marshal
t { a = S2.new(1, [2]); b = S2.new(1, [2]); [a == b, a.eql?(b), a.hash == b.hash, a != S2.new(1, 2), {a => 1}[b], S2.new(1, 2) == A1.new(1, 2), S2.new(1) == S2.new(1.0), S2.new(1).eql?(S2.new(1.0))] }
t { s = S2.new(1, 2).freeze; s.a = 3 }
t { s = S2.new(1, 2).freeze; s.send(:initialize, 3, 4) }
t { s = S2.new(1, 2).freeze; s.send(:initialize) }
t { s = S2.new(1, 2).freeze; s.send(:initialize, 1, 2, 3) }
t { s = S2.new(1, 2); s.send(:initialize, 3); s }
t { s = S2.new(1, 2); [s.send(:initialize, 3), (s.initialize rescue $!.class)] }
t { a = S2.new([1], 2); b = a.dup; b.a << 5; b.b = 3; [a, b] }
t { A2.new(1).dup.x }
t { S2.new(1, 2).clone(freeze: true).frozen? }
t { [S2.new(1, "a"), A2.new(4), KT.new(a: 1)].map { |s| Marshal.load(Marshal.dump(s)) } }
t { Marshal.dump(S2.new(1, 2)) }
t { d = S2.dup; [d.new(1, 2).to_a, d.members, d.new(1, 2) == S2.new(1, 2)] }
t { d = S2.clone; d.new(1, 2, 3) }
t { d = A2.dup; d.new(3).to_a }
t { KT.dup.new(a: 4).to_a }
t { [S2].map { |k| k.method(:new).to_proc.(1, 2) } }
t { S2.public_send(:new, 1) }
t { [[1, 2], [3, 4]].map { |x| S2.new(*x) } }
t { S2.instance_method(:initialize).bind_call(S2.allocate, 1, 2) }
t { Class.instance_method(:new).bind_call(S2, 1, 2) }
t { Struct.method(:new).unbind.bind(S2).call(:x).new(1) }
t { s = S2.new(1); s.a = s; s }
t { case S2.new(1, 2); in [a, b] then [a, b]; end }
t { case S2.new(1, 2); in {a:} then a; end }
def bt(c, *a, **k) = (begin; c.new(*a, **k); rescue Exception => e; e.backtrace.first(2).map { |l| l.sub(/^.*?:/, "") }; end)
t { bt(S2, 1, 2, 3) }
t { bt(KT, 1) }
t { bt(KT, z: 1) }
class Cl < S2; def initialize(*) = (super; $cl = caller_locations(0, 3).map(&:label)); end
t { Cl.new(1); $cl }
def tr(*ev); r = []; tp = TracePoint.new(*ev) { |x| r << [x.event, x.method_id, x.defined_class] if x.path == __FILE__ }; tp.enable { yield }; r; end
t { tr(:call, :return) { S2.new(1) } }
t { tr(:call, :return) { A2.new(1) } }
t { GC.stress = true; r = [S2.new("a" + "b", "c" + "d"), S2.new("x" + "y"), KT.new(a: "p" + "q"), A2.new("r" + "s")]; GC.stress = false; r }
t { Warning[:experimental] = false; Ractor.new(S2) { |k| [k.new(1, 2).b, Struct.new(:z).new(4).z] }.value }
t { 3.times.map { |i| Thread.new { 99.times.map { S2.new(i, _1).a }.uniq } }.flat_map(&:value) }
t { f = S2.new(1, 2).freeze; [f.frozen?, f.dup.frozen?, f.a] }
t { S2.new(1).tap { |s| s.instance_variable_set(:@q, 1) }.instance_variables }
D2 = Data.define(:x, :y); D0 = Data.define
class D3 < D2; def initialize(x:, y: 5) = super(x: x * 2, y:); end
[D2, D3].each { |k| [[[], {}], [[1], {}], [[1, 2], {}], [[1, 2, 3], {}], [[], {x: 1, y: 2}], [[], {x: 1}], [[], {x: 1, y: 2, z: 3}], [[1], {y: 2}], [[], {"x" => 1, "y" => 2}]].each { |a, h| t { k.new(*a, **h) }; t { k[*a, **h] } } }
t { D2.new(1, 2).then { |d| [d.frozen?, d.with(y: 9), d.to_h, d == D2.new(1, 2), d.hash == D2.new(1, 2).hash, d.inspect] } }
t { Data.new }
def kw(*a, **k) = [a, k]
t { s = KF.new(1, b: 2); [kw(*s.to_a), kw(*[s.b]), Hash.ruby2_keywords_hash?(s.b)] }
t { s = KF.new(b: 2); [s, kw(*[s.a])] }
t { s = S2.new(1, b: 2); [s, Hash.ruby2_keywords_hash?(s.b), kw(s.b), kw(*s)] }
t { h = {a: 1}; s = S2.new(h); [s.a.equal?(h), s] }
t { h = {a: 1}; s = S2.new(1, h); s.b.equal?(h) }
t { S2.new(BasicObject.new, 1).b }
t { S2.new(1, BasicObject.new).a }
t { KT.new(BasicObject.new) }
t { KT.new(1, b: 2) }
t { KT.new(1, 2, b: 2) }
t { h = {a: 1}; KT.new(h, **{}) }
t { KT.new(**{}) }
t { S2.new(**{}) }
t { S2.new({}) }
t { S2.new({}, **{}) }
t { Struct.instance_method(:initialize).arity }
t { h = Hash.new(7); h[:a] = 1; KT.new(h) }
t { KT.new(Class.new(Hash).new.merge!(a: 1)) }
t { S2.new(a: 1, b: 2) { raise } }
t { o = Object.new; def o.to_hash = {a: 3}; S2.new(**o) }
t { Struct.new(:a, :b).new(*[1], **{b: 3}) }
