# Copying, merging, comparing and filtering a Hash: what each keeps, which
# methods of a key and of a value it calls and in what order, and what happens
# when the program changes a Hash, or puts a method of its own, in the way
# (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

class Plain; def inspect = "plain"; end
LOG = []
def asked
  LOG.clear
  answer = yield
  [LOG.join(" "), answer]
end
class Own
  attr_accessor :id
  def initialize(id) = @id = id
  def hash = (LOG << "h#{id}"; id * 7)
  def eql?(other) = other.is_a?(Own) && (LOG << "e#{id}"; id == other.id)
  def ==(other) = (LOG << "=#{id}"; other.is_a?(Own) && id == other.id)
  def inspect = "own#{id}"
end
class Sub < Hash; end
Point = Struct.new(:x)
NAN = Float::NAN

COPIES = {
  dup: ->(h) { h.dup }, clone: ->(h) { h.clone }, open: ->(h) { h.clone(freeze: false) },
  merge: ->(h) { h.merge }, merge_empty: ->(h) { h.merge({}) }, to_h: ->(h) { h.to_h }, compact: ->(h) { h.compact },
  from: ->(h) { Hash[h] }, splat: ->(h) { {**h} }, replace: ->(h) { {}.replace(h) }, into: ->(h) { {}.merge(h) },
  select: ->(h) { h.select { true } }, reject: ->(h) { h.reject { false } }, tv: ->(h) { h.transform_values { _1 } },
  tk: ->(h) { h.transform_keys { _1 } }, block: ->(h) { h.to_h { [_1, _2] } }, except: ->(h) { h.except(:zz) }
}

puts "-- what each keeps"
one = { a: 1, "b" => nil, 3 => "c" }
many = (1..40).to_h { |i| [i.even? ? "k#{i}" : :"k#{i}", i % 7 == 0 ? nil : i] }
with_default = Hash.new(7).merge!(one)
with_proc = Hash.new { |_, k| "no #{k}" }.merge!(one)
identity = {}.compare_by_identity.merge!(one)
sub = Sub.new(5).merge!(one)
sub.instance_variable_set(:@mark, [1])
single = { a: 1 }
def single.extra = 1
frozen = one.dup.freeze
{ empty: {}, one:, many:, with_default:, with_proc:, identity:, sub:, single:, frozen: }.each do |name, hash|
  before = hash.inspect
  COPIES.each do |how, copy|
    show("#{name} #{how}") do
      made = copy.(hash)
      kept = [made.class, made.default, made.default_proc.equal?(hash.default_proc), made.compare_by_identity?, made.frozen?,
        made.equal?(hash), made.instance_variables, made.singleton_methods, made.size, made.keys == hash.keys, made == hash, made.eql?(hash), made.hash == hash.hash]
      unless made.frozen? || made.equal?(hash)
        made[:new] = 1
        made[:a] = 2
        made.delete(hash.keys[1])
      end
      kept << (hash.inspect == before)
    end
  end
end
show("keys") { [one.keys, one.values, one.to_a, many.keys.size, many.values.compact.sum, many.to_a.flatten.size] }
show("keys are new") { one.keys << 1; one.values << 1; one.to_a[0] << 1; one.to_a[0][1] = 5; one }
show("String keys") do
  text = +"text"
  hash = { text => 1 }
  COPIES.map { |_, copy| copy.(hash).keys[0].then { [_1.equal?(hash.keys[0]), _1.frozen?] } }.uniq
end

puts "-- kinds of key and value"
others = [1, 1.0, 2, 2.0, 0.0, -0.0, 2**64, 2.0**64, 2**70, NAN, 1r, 1i, nil, true, false, :a, "a", "é", "é".encode("UTF-16LE"), "é".b, "a".encode("UTF-16LE"),
  "a".b, String, 1..2, /x/, Point.new(1), [1], [1.0], { a: 1 }, { a: 1.0 }, 1e300, "", [], {}, $stdout, Plain.new]
kinds = {}
others.each_with_index { |key, i| kinds[key] = i }
COPIES.each { |how, copy| show(how) { made = copy.(kinds); [made.size, others.map { |key| made[key] }.hash == others.map { |key| kinds[key] }.hash, made == kinds] } }
show("==") { others.map { |a| others.each_index.select { |i| { k: a } == { k: others[i] } } } }
show("eql?") { others.map { |a| others.each_index.select { |i| { k: a }.eql?({ k: others[i] }) } } }
show("keys ==") { others.map { |a| others.each_index.select { |i| { a => 1 } == { others[i] => 1 } } } }
show("other") { [{} == nil, {} == [], { a: 1 } == [[:a, 1]], {}.eql?(Sub.new), Sub[a: 1] == { a: 1 }, { a: 1, b: 2 } == { b: 2, a: 1 }, { a: 1 } == { a: 1, b: 1 }, { a: nil } == { b: nil }] }
show("identity ==") do
  x, y = +"k", +"k"
  i, j = {}.compare_by_identity, {}.compare_by_identity
  i[x] = 1
  j[y] = 1
  [i == j, i == i.dup, i == { "k" => 1 }, {}.compare_by_identity == {}, i.eql?(i.dup)]
end
show("to_hash ==") { o = Object.new; def o.to_hash = {}; def o.==(other) = :yes; [{} == o, {}.eql?(o)] }
show("nan") { h = { a: NAN }; [h == h.dup, h.eql?(h.dup), h == { a: 0.0 / 0.0 }, { NAN => 1 } == { NAN => 1 }] }

puts "-- what is asked of a key and a value"
# Past eight pairs CRuby hashes the keys again as the table it stores them in
# grows, which Byru does not.
REHASHED = %i[splat into tk block]
[1, 2, 8, 20].each do |count|
  owns = (1..count).map { Own.new(_1) }
  hash = {}
  owns.each { |own| hash[own] = own }
  COPIES.each { |how, copy| next if count > 1 && REHASHED.include?(how); show("#{count} #{how}") { asked { copy.(hash).size } } }
  same = {}
  owns.each { |own| same[Own.new(own.id)] = Own.new(own.id) }
  show("#{count} ==") { asked { hash == same } }
  show("#{count} eql?") { asked { hash.eql?(same) } }
  show("#{count} == dup") { asked { hash == hash.dup } }
  show("#{count} merge") { asked { hash.merge(same).size } }
  show("#{count} merge block") { asked { hash.merge(same) { |_, a, _| a }.size } }
  show("#{count} merge self") { asked { hash.merge!(hash).size } }
  given = { a: 1, Own.new(1) => 2, b: 3, Own.new(99) => 4, c: 5 }
  show("#{count} mixed") { asked { hash.merge(given).size } } unless count == 8
  show("#{count} delete_if") { asked { hash.dup.delete_if { |k, _| k.id.odd? }.size } }
  show("#{count} reject!") { asked { hash.dup.reject! { |k, _| k.id == 1 }&.size } }
  show("#{count} keep_if") { asked { hash.dup.keep_if { |k, _| k.id == 1 }.size } }
  show("#{count} compact!") { asked { hash.dup.compact! } }
end
class Raises; def initialize(w) = @w = w; def hash = @w == :hash ? raise("hash") : 1; def eql?(o) = raise("eql?"); def ==(o) = raise("=="); def inspect = "raises"; end
show("raising hash") { h = { a: 1 }; o = { b: 2 }.compare_by_identity; o[Raises.new(:hash)] = 1; o[:c] = 3; begin; h.merge!(o); rescue => e; [e.message, h]; end }
show("raising eql?") { h = { Raises.new(1) => 1, a: 1 }; begin; h.merge!({ b: 2, Raises.new(1) => 2, c: 3 }); rescue => e; [e.message, h.size]; end }
show("raising copies") { h = { Raises.new(1) => 1 }; [h.dup.size, h.select { true }.size, h.merge({}).size, h == h.dup] }
show("raising ==") { { a: Raises.new(1) } == { a: Raises.new(1) } }

puts "-- a key changed since it was stored"
[1, 20].each do |count|
  key = [1]
  hash = (1...count).to_h { |i| [i, i] }
  hash[key] = :here
  key << 2
  COPIES.each { |how, copy| show("#{count} #{how}") { made = copy.(hash); [made[key], made[[1]], made.size] } }
  show("#{count} ==") { [hash == hash.dup, hash == hash] }
  show("#{count} rehash") { [hash.dup.rehash[key], hash.rehash[key]] }
end

class Text < String; end
[1, 20].each do |count|
  key = Text.new("a")
  hash = (1...count).to_h { |i| [i, i] }
  hash[key] = :here
  key << "b"
  key.freeze
  { into: {}.merge(hash), splat: { **hash }, update: {}.update(hash), block: {}.merge(hash) { raise }, over: { "ab" => 0 }.merge(hash), over_block: { "ab" => 0 }.merge(hash) { |*a| a } }.each do |how, made|
    show("#{count} subclass #{how}") { [made["ab"], made["a"], made.size] }
  end
  show("#{count} subclass ==") { same = hash.to_a.to_h { |k, v| [k.is_a?(String) ? "ab" : k, v] }; [hash == same, hash.eql?(same), same == hash] }
  changed = [1]
  hash = { changed => :first }.merge!((1...count).to_h { |i| [i, i] })
  changed << 2
  COPIES.each { |how, copy| show("#{count} shift #{how}") { made = copy.(hash.dup); [made.shift, made.size, made.shift, made.size, made[19]] } }
  show("#{count} shift") { [hash.shift, hash.size, hash.shift, hash.size] }
end
show("shift asks nothing") { h = { Own.new(1) => 1, Own.new(2) => 2 }; asked { [h.shift, h.size] } }
show("shift frozen") { { a: 1 }.freeze.shift }
show("shift empty") { [{}.shift, Hash.new(5).shift, ({}.freeze.shift rescue $!.class)] }
show("shift while iterated") { h = { a: 1, b: 2, c: 3 }; seen = []; h.each { |k, _| seen << k; h.shift }; [seen, h, h.store(:z, 1)] }

puts "-- hooks"
class NoSuper < Hash; def initialize_copy(other); end; end
class Hooks < Hash
  def initialize_dup(other) = (puts "initialize_dup"; super)
  def initialize_clone(other, **options) = (puts "initialize_clone #{options}"; super)
  def initialize_copy(other) = (puts "initialize_copy #{other.size} #{size}"; super)
end
show("no super") { h = NoSuper.new(7).compare_by_identity; h[:a] = 1; [h.dup, h.dup.default, h.dup.compare_by_identity?, h.clone, h.merge(b: 1), h.select { true }, h.compact, h] }
show("hooks") { h = Hooks.new(3); h[:a] = 1; [h.dup, h.clone, h.clone(freeze: true), h.merge({}), h.compact, h.dup.default] }
show("copy by hand") { h = { a: 1 }; h.send(:initialize_copy, { b: 2 }); h }
show("copy of itself") { h = { a: 1 }; h.send(:initialize_copy, h); h }
show("frozen copy") { {}.freeze.send(:initialize_copy, { b: 2 }) }
show("bad copy") { {}.send(:initialize_copy, 1) }
class Loud < Hash
  %i[[] []= each each_pair keys values to_a to_h dup default key? fetch store size length select delete merge update].each { |m| define_method(m) { |*a, **k, &b| puts "called #{m}"; super(*a, **k, &b) } }
end
loud = Loud.new.replace({ a: 1, "b" => nil })
COPIES.each { |how, copy| next if %i[dup merge merge_empty to_h select].include?(how); show("loud #{how}") { copy.(loud).class } }
show("loud ==") { [{ a: 1, "b" => nil } == loud, loud == { a: 1, "b" => nil }, loud.eql?(loud.reject { false })] }
show("loud merge") { [{ c: 1 }.merge(loud).size, { c: 1 }.update(loud) { 1 }.size, loud.reject! { true }.class] }

puts "-- merging"
converts = Object.new
def converts.to_hash = { z: 1 }
show("to_hash") { [{ a: 1 }.merge(converts), { a: 1 }.update(converts, { z: 2 }), { z: 0 }.merge(converts) { |*a| a }] }
show("not a Hash") { { a: 1 }.merge(5) }
show("nil") { { a: 1 }.merge(nil) }
show("some then bad") { h = { a: 1 }; begin; h.merge!({ b: 1 }, 5); rescue TypeError => e; [e.message, h]; end }
show("itself") { h = { a: 1, b: 2 }; [h.merge(h), h.merge!(h), h.merge(h) { |_, a, b| a + b }, h.merge!(h, h) { |_, a, b| a + b }] }
show("itself, a key changed") { k = [1]; h = { a: 1, k => 2 }; k << 2; begin; h.merge!(h); rescue => e; [e.message, h]; end }
show("many") { { a: 1 }.merge({ b: 2 }, { a: 3 }, { c: 4 }) }
show("block") { { a: 1, b: 2 }.merge({ b: 3, c: 4 }) { |*a| a } }
show("lambda") { { a: 1 }.merge({ a: 2 }, &->(k, a, b) { [k, a, b] }) }
show("bad lambda") { { a: 1 }.merge({ a: 2 }, &->(a) { a }) }
show("block adds") { h = { a: 1, b: 2 }; h.merge!({ a: 5 }) { h[:z] = 1 } }
show("block stores") { h = { a: 1, b: 2 }; h.merge!({ a: 5, b: 6 }) { |_, a, _| h[:b] = 70; a } }
show("block deletes") { h = { a: 1, b: 2 }; h.merge!({ b: 6 }) { |_, _, b| h.delete(:a); b } }
show("block freezes") { h = { a: 1, b: 2 }; begin; h.merge!({ a: 5, b: 6 }) { |_, _, b| h.freeze; b }; rescue => e; [e.class, h]; end }
show("block breaks") { h = { a: 1, b: 2 }; [h.merge!({ a: 5, b: 6 }) { |k, _, b| break 0 if k == :b; b }, h, h.store(:new, 1)] }
show("default_proc") { h = Hash.new { |x, k| x[k] = 0 }; h.merge!({ a: 1 }) { raise }; [h.merge({ a: 2 })[:q], h] }

show("block, absent key") do
  present, absent, more = Own.new(1), Own.new(2), Own.new(3)
  one_more, two_more = { absent => 1 }, { absent => 1, more => 2, Own.new(1) => 3 }
  [{}, { present => 0 }].flat_map { |h| [asked { h.merge(one_more) { 9 }.size }, asked { h.dup.update(two_more, one_more) { 9 }.size }] }
end
class Same < Own; def hash = (LOG << "h#{id}"; 7); end
show("block, absent key, same code") { a, b = { Same.new(1) => 1 }, { Same.new(2) => 2 }; asked { a.merge(b) { 9 }.size } }
show("block, absent String") do
  text = +"text"
  other = {}.compare_by_identity
  other[text] = 1
  other[+"text"] = 2
  sub = Text.new("sub")
  other[sub] = 3
  made = {}.merge(other) { |*a| a }
  same = {}.compare_by_identity.merge!(other) { raise }
  [made, made.keys.map(&:frozen?), made.keys[0].equal?(text), made.keys[1].equal?(sub), text.frozen?, same.size, same.keys[0].equal?(text)]
end
show("block, absent, iterated") { h = { a: 1 }; seen = []; h.each { seen << (h.merge!({ a: 2, b: 3 }) { |_, _, b| b } rescue $!.message) }; [seen, h, h.merge!({ b: 3 }) { raise }] }
show("block, absent, frozen") { h = { a: 1 }; begin; h.merge!({ a: 2, b: 3 }) { h.freeze; 5 }; rescue => e; [e.class, h.size]; end }

puts "-- a block that changes the Hash"
%i[select filter reject transform_values transform_keys to_h delete_if reject! select! filter! keep_if].each do |name|
  { adds: ->(h) { h[:z] = 1 }, stores: ->(h) { h[:c] = 9 }, deletes: ->(h) { h.delete(:c) }, clears: ->(h) { h.clear }, replaces: ->(h) { h.replace({ q: 1 }) } }.each do |what, change|
    next if what == :replaces && name.match?(/!|_if/)
    show("#{name} #{what}") do
      h = { a: 1, b: 2, c: 3 }
      made = h.send(name) { |*a| change.(h); name == :to_h ? a : a[0] }
      [made.equal?(h) ? :self : made, h]
    end
  end
  { break: ->(k) { k == :b ? throw(:out) : true }, raise: ->(k) { k == :b ? raise("b") : true }, all: ->(_) { true }, none: ->(_) { false } }.each do |what, answer|
    next if name == :to_h
    show("#{name} #{what}") do
      h = { a: 1, b: 2, c: 3 }
      made = begin
        catch(:out) { h.send(name) { |k, _| answer.(k) } }
      rescue => error
        error.message
      end
      h[:more] = 1
      [made.equal?(h) ? :self : made, h]
    end
  end
  show("#{name} frozen") { { a: 1 }.freeze.send(name) { [1, 2] } }
  show("#{name} enumerator") { e = { a: 1, b: 2 }.send(name); e.is_a?(Hash) ? e : [e.size, e.inspect, e.next] }
end
show("delete_if freezes") { h = { a: 1, b: 2 }; begin; h.delete_if { h.freeze; true }; rescue => e; [e.class, h]; end }
show("to_h rows") { [{ a: 1 }.to_h { Point.new(1).then { |_| [2, 3] } }, ({ a: 1 }.to_h { 1 } rescue $!.message), ({ a: 1 }.to_h { [1] } rescue $!.message)] }
show("arities") { [{ a: 1 }.select { |x| p x }, { a: 1 }.reject { |x| p x }, { a: 1 }.delete_if { |x| p x }, { a: 1 }.to_h { |x| p x; [1, 2] }, { a: 1 }.select(&->(k, v) { v })] }
show("bad lambdas") { %i[select reject delete_if keep_if].map { |m| { a: 1 }.send(m, &->(_) { true }) rescue $!.message } }
show("transform_keys") { [{ a: 1, b: 2 }.transform_keys({ a: :x }), { a: 1, b: 2 }.transform_keys({ a: :x }, &:to_s), { a: 1, b: 2 }.transform_keys { :same }, { a: 1 }.transform_keys(&:to_s).keys[0].frozen?] }

puts "-- while iterated"
{ "merge itself" => ->(h) { h.merge!(h) }, "merge present" => ->(h) { h.merge!({ a: 5 }) }, "merge new" => ->(h) { h.merge!({ a: 6, z: 1 }) }, "copy" => ->(h) { h.send(:initialize_copy, { q: 1 }) },
  "replace" => ->(h) { h.replace({ q: 1 }) }, "dup" => ->(h) { h.dup.store(:z, 1) }, "clone" => ->(h) { h.clone.store(:z, 1) }, "merge" => ->(h) { h.merge({ z: 1 }).size },
  "select" => ->(h) { h.select { true }.store(:z, 1) }, "==" => ->(h) { h == h.dup }, "compact!" => ->(h) { h.compact! }, "delete_if" => ->(h) { h.delete_if { |k, _| k == :b }.size } }.each do |name, change|
  show(name) { h = { a: 1, b: nil, c: 3 }; seen = []; h.each { |k, _| seen << k; change.(h) } rescue seen << $!.message; [seen, h, h.store(:after, 1)] }
end
show("== adds") { h = nil; v = Object.new; v.define_singleton_method(:==) { |_| h[:z] = 1; true }; h = { a: v, b: 1 }; h == { a: Object.new, b: 1 } }
show("== deletes") { h = nil; v = Object.new; v.define_singleton_method(:==) { |_| h.delete(:b); true }; h = { a: v, b: 1 }; [h == { a: Object.new, b: 1 }, h.size] }

puts "-- recursive"
ring = { a: 1 }
ring[:self] = ring
twin = { a: 1 }
twin[:self] = twin
show("recursive") { [ring == ring.dup, ring == twin, ring.eql?(twin), ring.hash == twin.hash, ring.dup.inspect, ring.merge(ring).inspect, ring.to_a.inspect] }
deep, deeper = { a: [{}] }, { a: [{}] }
deep[:a][0][:b] = deep
deeper[:a][0][:b] = deeper
show("through an Array") { [deep == deeper, deep.eql?(deeper), deep == deep.dup] }
show("nested") { [{ a: { b: { c: 1 } } } == { a: { b: { c: 1.0 } } }, { a: { b: { c: 1 } } }.eql?({ a: { b: { c: 1.0 } } }), { a: [1, { b: 2 }] } == { a: [1, { b: 2 }] }] }

puts "-- past one pass"
big = {}
25_003.times { |i| big[i % 2 == 0 ? i : "k#{i}"] = i % 5 == 0 ? nil : i }
big[Own.new(1)] = 1
COPIES.each { |how, copy| next if how == :splat; show(how) { made = copy.(big); [made.size, made.keys == big.keys, made == big, made.eql?(big), made[24_996], made["k24999"], made.to_a.last(2)] } }
show("columns") { [big.keys.size, big.values.last, big.to_a[12_345], big.keys.hash == big.to_a.map(&:first).hash, big.values.hash == big.to_a.map(&:last).hash] }
show("compact") { [big.compact.size, big.dup.compact!.size, big.compact["k24999"], big.size] }
show("differs at the end") { a, b = big.dup, big.dup; a["k25001"] = :x; [a == b, b == a, a.eql?(b), a.delete("k25001"), a == b] }
show("merge") { a = big.merge({ a: 1, 2 => :two }); a.merge!(big) { |_, x, _| x }; [a.size, a[2], a[:a], ({ a: 1 }).merge(big).size, big.merge(big).size] }
show("filter") { [big.select { |_, v| v }.size, big.reject { |_, v| v }.size, big.dup.delete_if { |_, v| v }.size, big.dup.keep_if { |_, v| v }["k24999"], big.transform_values { 1 }.values.sum] }
show("default") { d = Hash.new(9).merge!(big); [d.dup.default, d.select { false }.default, d.dup[:none]] }
# Nothing here but work over the Hash gives another thread its turn.
counted = 0
thread = Thread.new { loop { counted += 1; Thread.pass } }
show("other threads run") { 5_000.times.any? { |i| big.dup == big; big.keys; big.merge(big) if i % 3 == 0; counted > 0 } }

# Hashes of more than 10,000 pairs, which take more than one pass.
[10_000, 10_001, 20_001].each do |size|
  large = (0...size).to_h { |i| [i, i * 2] }
  show("select of #{size}") { a = large.select { |k, _| k.odd? }; [a.size, a[9_999], a[size - 2], a[size - 1], a.keys == a.keys.sort] }
  show("reject of #{size}") { a = large.reject { |k, _| k.between?(9_990, 10_010) }; [a.size, a[9_989], a[9_990], a[size - 1]] }
  show("transform_values of #{size}") { a = large.transform_values { |v| v + 1 }; [a.size, a[0], a[9_999], a[size - 1], a.keys == large.keys] }
  show("all or none of #{size}") { [large.select { false }, large.reject { true }, large.select { true } == large] }
end
show("by identity, large") { h = {}.compare_by_identity; 10_500.times { |i| h["k#{i % 3}"] = i }; a = h.reject { |_, v| v < 100 }; [h.size, a.size, a.compare_by_identity?] }
show("changed by another thread") do
  large = (0...10_500).to_h { |i| [i, i * 2] }
  stop = false
  writer = Thread.new { i = 10_500; until stop; large[i] = i * 2; large.delete(i); i += 1; Thread.pass; end }
  whole = 5.times.all? do
    a = large.select { |k, v| v == k * 2 }
    b = large.transform_values { |v| v }
    a.size >= 10_500 && a.all? { |k, v| v == k * 2 } && b.all? { |k, v| v == k * 2 }
  end
  stop = true
  writer.join
  whole
end
thread.kill
show("interrupted") { require "timeout"; begin; Timeout.timeout(0.05) { loop { big.dup.merge(big) } }; rescue Timeout::Error; :timeout; end }

puts "-- where else they run"
show("fiber") { Fiber.new { Fiber.yield one.select { |k, _| Fiber.yield(k); true } }.then { |f| 4.times.map { f.resume } } }
show("each_entry") { [one.each_entry.to_a, one.each_slice(2).to_a, one.lazy.select { true }.to_a, one.select.with_index { |_, i| i > 0 }, one.transform_values.with_index { |v, i| [v, i] }] }
show("ractor") { Ractor.new { h = { a: 1, "b" => 2 }; [h.dup, h.merge({ c: 1 }), h.keys, h.select { |_, v| v > 1 }, h == h.dup, h.transform_values(&:to_s)] }.value }
show("shareable") { h = Ractor.make_shareable({ a: [1] }); [h.dup.store(:b, 1), h.merge({ b: 1 }).size, h.select { true }.frozen?] }
show("marshal") { [Marshal.load(Marshal.dump(with_default.dup)).default, Marshal.load(Marshal.dump(many.merge({ z: 1 }))) == many.merge({ z: 1 })] }
show("finalizer") { h = { a: 1 }; ObjectSpace.define_finalizer(h, proc {}); [h.dup, h.merge({ b: 1 })] }
show("unpacked") { def opts(**k) = k; h = { a: 1 }; o = opts(**h); o[:b] = 1; [h, o] }
show("trace") do
  seen = []
  hooks = Hooks.new.merge!(one)
  TracePoint.new(:call) { |t| seen << t.method_id }.enable { one.dup; one.keys; one.merge({}); one == one.dup; one.select { true }; hooks.dup }
  seen
end
def line_of(&) = { a: 1 }.select(&)
show("backtrace") { line_of { raise "x" } rescue $!.backtrace.map { _1[/in .*/] }.first(4) }

puts "-- methods redefined"
X, Y = { a: "x" }, { a: "y" }
def answers(h, o) = [h.dup, h.keys, h.values, h.to_a, h.merge(o), h == o, h.eql?(o), h.select { true }, h.transform_values { 2 }]
2.times { show("before") { answers(X, Y) } }
class String; alias old_equal ==; def ==(other) = (print "S= "; true); end
show("String#==") { answers(X, Y) }
class String; alias == old_equal; alias old_eql eql?; def eql?(other) = (print "Seql "; true); end
show("String#eql?") { X.eql?(Y) }
class String; alias eql? old_eql; end
class Array; alias old_store []=; def []=(*a); print "A[]= "; old_store(*a); end; end
show("Array#[]=") { answers(X, Y) }
class Array; alias []= old_store; end
class Hash
  alias old_store []=
  def []=(k, v); print "H[]= "; old_store(k, v); end
  alias old_copy initialize_copy
  def initialize_copy(o) = (print "copy "; old_copy(o))
end
show("Hash#[]=") { answers(X, Y) }
class Hash; alias []= old_store; alias initialize_copy old_copy; def keys = [:mine]; def merge(*) = :mine; def dup = :mine; def ==(o) = :mine; end
show("Hash#keys") { answers(X, Y) }
