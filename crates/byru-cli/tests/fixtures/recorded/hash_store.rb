# `hash[key] = value` and `store`, for every kind of key, Hash and caller, at
# sites that have run and at sites that have not, and with every way a program
# has to put a method of its own in the way (#131).
def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

def put(hash, key, value) = hash[key] = value

class Plain; def inspect = "plain"; end
class Own
  attr_reader :id
  def initialize(id) = @id = id
  def hash = 7
  def eql?(other) = id == other.id
  def inspect = "own#{id}"
end
class Text < String; end
module Mod; end
class Sub < Hash; end

puts "-- kinds of key"
plain, own, lambda = Plain.new, Own.new(1), -> {}
single = "single"
def single.extra = 1
marked = "marked"
marked.instance_variable_set(:@mark, 1)
keys = [:a, "b", "c".freeze, 1, 1.0, 2**70, 1e300, 0.0, -0.0, Float::NAN, nil, true, false, String, Mod, plain, own, lambda,
  [1, "x"], { a: 1 }, 1..2, 1r, 1i, /x/, Text.new("text"), Text.new("b"), single, marked, Struct.new(:a).new(1), Object.new.singleton_class, $stdout]
[{}, Sub.new, {}.compare_by_identity].each do |hash|
  2.times do |round|
    keys.each_with_index { |key, i| raise i.to_s unless put(hash, key, [round, i]) == [round, i] }
  end
  keys.each_with_index { |key, i| raise i.to_s unless hash.key?(key) && hash[key] == hash.fetch(key) }
  puts "#{hash.class} #{hash.size} #{hash.values.inspect}"
  puts hash.keys.map { |key| key.frozen? }.inspect
  puts hash.keys.map { |key| keys.any? { |given| given.equal?(key) } }.inspect
end
hash = {}
put(hash, Own.new(1), 1)
put(hash, Own.new(1), 2)
put(hash, Own.new(2), 3)
puts hash.inspect

puts "-- a String key"
text = +"key"
hash = {}
put(hash, text, 1)
text << "s"
puts [hash, hash["key"], hash["keys"], hash.keys[0].frozen?, text.frozen?].inspect
[single, marked].each do |key|
  kept = {}.tap { |h| put(h, key, 1) }.keys[0]
  puts [kept, kept.frozen?, kept.singleton_methods, kept.class, kept.encoding].inspect
end
word = Text.new("word")
kept = {}.tap { |h| put(h, word, 1) }.keys[0]
puts [kept.equal?(word), kept.frozen?, kept.class].inspect
bytes = ["\u00e9", "\u00e9".b, "\u00e9".dup.force_encoding("ISO-8859-1"), "e", "e".b, "e".encode("UTF-16LE"), "e\0", "", "".b]
hash = {}
bytes.each_with_index { |key, i| put(hash, key, i) }
puts [hash.size, hash.values, hash.keys.map { |key| key.encoding.to_s }].inspect

puts "-- cold sites"
16.times do |i|
  hash = {}
  eval("hash[:a] = 1; hash['b'] = 2; hash[3] = 3; hash[String] = 4; hash[plain] = 5; hash[own] = 6; hash[:a] = 7; hash.store('b', 8)")
  puts hash.inspect if i == 0
  raise unless hash == { :a => 7, "b" => 8, 3 => 3, String => 4, plain => 5, own => 6 }
end
puts [eval("{}[:a] = 9"), eval("{}.store(:a, 9)"), eval("{}.send(:[]=, :a, 9)"), eval("{}.[]=(:a, 9)"), eval("{}.public_send(:store, String, 9)"), eval("{}.method(:[]=).call(:a, 9)")].inspect
puts eval("h = { a: 1 }; h[:a] += 1; h[:b] ||= 5; h[:b] &&= 6; h[:c], h[String] = 1, 2; h.then { |x| x[:d] = 0 }; h").inspect

puts "-- growth"
[:to_s, :to_sym, :to_i].each do |kind|
  hash = {}
  orders = 0
  300.times do |i|
    key = kind == :to_i ? i : kind == :to_sym ? :"k#{i}" : "k#{i}"
    put(hash, key, i)
    put(hash, key, i + 1)
    orders += 1 if hash.size == i + 1 && hash[key] == i + 1
  end
  puts [kind, hash.size, orders, hash.first, hash.to_a.last, hash.sum { |_, v| v }].inspect
end
classes = Array.new(40) { Class.new }
hash = {}
classes.each_with_index { |key, i| put(hash, key, i) }
classes.each_with_index { |key, i| put(hash, key, hash[key] + i) }
puts [hash.size, hash.values == (0...40).map { |i| i * 2 }, hash.keys == classes].inspect
hash = { a: 1, b: 2, c: 3 }
hash.delete(:a)
put(hash, :a, 4)
put(hash, :b, 5)
puts hash.inspect
hash.delete(:b)
put(hash, :z, 1)
hash.clear
put(hash, String, 1)
puts hash.inspect
hash.shift
put(hash, String, 2)
puts hash.inspect

puts "-- refusals"
[{}, { a: 1, String => 2, "s" => 3, own => 4, plain => 5 }].each do |given|
  hash = given.dup.freeze
  [:a, :new, String, Mod, "s", "t", own, plain].each do |key|
    show("frozen #{given.size} #{key.inspect}") { put(hash, key, 1) }
  end
  show("frozen store") { hash.store(:a, 1) }
  show("frozen cold") { eval("hash[String] = 1") }
end
show("frozen sub") { put(Sub.new.freeze, :a, 1) }
show("shareable") { put(Ractor.make_shareable({ a: 1 }), :a, 2) }
hash = { :a => 1, String => 2, "s" => 3, own => 4, plain => 5 }
[:a, String, "s", own, plain].each do |key|
  hash.each { put(hash, key, 0) }
end
puts hash.values.inspect
[:new, Mod, "t", Own.new(9), Plain.new, 1].each do |key|
  show("while walked #{key.inspect}") { hash.each { put(hash, key, 0) } }
  show("while walked, cold") { hash.each { eval("hash[key] = 1") } }
end
puts hash.size
put(hash, Mod, 1)
puts hash.size
show(:none) { {}.[]=() }
show(:one) { {}.[]=(1) }
show(:three) { {}.[]=(1, 2, 3) }
show(:store_one) { {}.store(1) }
show(:splat) { h = {}; h.store(*[1, 2]); h }
show(:splat_one) { {}.store(*[1]) }
show(:index_splat) { h = {}; h[*[1]] = 2; h }
show(:index_two) { h = {}; h[1, 2] = 3; h }
show(:with_block) { h = {}; [h.store(1, 2) { raise "never" }, h] }
show(:block_argument) { h = {}; [h.store(1, 2, &:never), h] }
show(:braces) { h = {}; h.store(1, a: 2); h }
show(:safe) { h = nil; h&.[]=(1, 2) }
def deep(hash, key) = hash[key] = 1
begin
  deep({}.freeze, :a)
rescue FrozenError => error
  puts error.receiver.inspect
end

puts "-- a key's own methods"
class Loud
  attr_reader :id
  def initialize(id, code = 1, &during) = (@id, @code, @during = id, code, during)
  def hash = ($calls << "hash #{@id}"; @during&.call(:hash); @code)
  def eql?(other) = ($calls << "#{@id} eql? #{other.id}"; @during&.call(:eql?); @id == other.id)
  def inspect = "loud#{@id}"
end
$calls = []
[1, 20].each do |beside|
  hash = (1..beside).to_h { |i| [i, i] }
  [Loud.new(1), Loud.new(1), Loud.new(2), Loud.new(1)].each { |key| put(hash, key, key) }
  puts [hash.size, $calls].inspect
  $calls = []
  show(:raising_hash) { put(hash, Loud.new(3) { |at| raise "no #{at}" if at == :hash }, 1) }
  show(:raising_eql) { put(hash, Loud.new(3) { |at| raise "no #{at}" if at == :eql? }, 1) }
  show(:throwing) { catch(:out) { put(hash, Loud.new(3) { throw :out, :thrown }, 1) } }
  show(:storing) { put(hash, Loud.new(3, 9) { |at| hash[:during] = at }, 1); [hash.size, hash[:during]] }
  $calls = []
end
list = [1]
hash = { list => 1 }
list << 2
put(hash, list, 2)
puts [hash.size, hash.rehash.size, hash].inspect

puts "-- defaults that store"
hash = Hash.new { |h, k| h[k] = k.to_s * 2 }
puts [hash[:a], hash["b"], hash[String], hash[1], hash].inspect
hash = Hash.new { |h, k| h.store(k, h.size) }
puts [(1..20).map { |i| hash[i] }, hash.size].inspect

puts "-- a program's own methods"
class Counting < Hash
  def []=(key, value); super(key, [value]); end
end
class Storing < Hash
  def store(key, value) = super(key.to_s, value)
end
class Hashing < Hash
  def hash = 1
  def key?(key) = raise
  def [](key) = raise
end
counting, storing, hashing = Counting.new, Storing.new, Hashing.new
[counting, storing, hashing].each do |h|
  2.times { put(h, :a, 1); put(h, String, 2); h.store(:b, 3); put(h, "s", 4) }
  puts [h.class, h.to_a].inspect
end
module Before
  def []=(key, value); super(key, "before #{value}"); end
end
class Prepended < Hash; prepend Before; end
hash = Prepended.new
2.times { put(hash, String, 1); hash.store(Mod, 2) }
puts hash.inspect
hash = {}
put(hash, String, 1)
def hash.[]=(key, value)
  super(key, [:single, value])
end
put(hash, String, 1)
hash.store(Mod, 2)
puts hash.inspect
module Refined
  refine(Hash) { def []=(key, value); super(key, [:refined, value]); end }
end
module Refining
  using Refined
  2.times { h = {}; h[String] = 1; h.store(Mod, 2); puts h.inspect }
end
2.times { h = {}; h[String] = 1; puts h.inspect if h.values != [1] }

def late(key) = {}.tap { |h| 2.times { h[key] = 1 } }.size
spot = Class.new { def inspect = "spot" }
other = spot.new
puts [late(spot), late(other), late(spot)].inspect
spot.define_method(:hash) { $calls << :hash; 5 }
late(other)
spot.define_method(:eql?) { |_| $calls << :eql?; true }
hash = {}
put(hash, other, 1)
put(hash, spot.new, 2)
puts [hash.size, $calls].inspect
$calls = []
third = Plain.new
put(hash, third, 1)
def third.hash = ($calls << :single; 5)
put(hash, third, 2)
puts [hash.size, $calls].inspect
$calls = []
klass = Class.new
put(hash, klass, 1)
def klass.hash = ($calls << :of_class; super)
put(hash, klass, 2)
puts [hash.size, $calls].inspect
$calls = []
fourth = Class.new { prepend(Module.new { def hash = ($calls << :prepended; 6) }) }.new
2.times { put(hash, fourth, 1) }
fifth = Plain.new
fifth.extend(Module.new { def eql?(other) = ($calls << :extended; super) })
2.times { put(hash, fifth, 1) }
puts [hash.size, $calls].inspect
$calls = []
class Bare < BasicObject; end
class Unhashed; undef_method :hash; end
show(:bare) { put({}, Bare.new, 1) }
show(:bare_hash) { b = Class.new(BasicObject) { def hash = 1; def eql?(o) = true }; h = {}; put(h, b.new, 1); put(h, b.new, 2); [h.size, h.values] }
show(:big_code) { b = Class.new { def hash = 2**80 }.new; h = {}; 2.times { put(h, b, 1) }; h.size }
show(:undefined) { put({}, Unhashed.new, 1) }

puts "-- others"
ENV["BYRU_HASH_STORE"] = "1"
puts [ENV["BYRU_HASH_STORE"], ENV.store("BYRU_HASH_STORE", "2"), ENV["BYRU_HASH_STORE"]].inspect
show(:env) { put(ENV, :a, 1) }
weak = ObjectSpace::WeakMap.new
2.times { put(weak, String, Mod) }
puts [weak.size, weak[String]].inspect
puts Ractor.new { h = {}; 30.times { |i| h[i] = i; h[String] = i; h["k"] = i; h[Plain] = i }; [h.size, h[String]] }.value.inspect
shared = {}
4.times.map { |t| Thread.new { 200.times { |i| shared[[t, i].hash] = i; shared[t] = String; Thread.pass if i % 50 == 0 } } }.each(&:join)
puts [shared.size, shared.values_at(0, 1, 2, 3)].inspect
fiber = Fiber.new { h = {}; 3.times { |i| h[String] = i; Fiber.yield h[String] }; h }
puts 4.times.map { fiber.resume }.inspect

puts "-- reopened"
class Symbol; def hash = raise; end
class Integer; def hash = raise; end
class String; def hash = raise; end
hash = {}
2.times { [:a, 1, "s", String, 1.5].each { |key| put(hash, key, 1) } }
puts hash.inspect
class Module; def hash = ($calls << :module; super); end
2.times { put(hash, String, 1); put(hash, Comparable, 2) }
puts [hash.size, $calls].inspect
$calls = []
module Kernel
  alias_method :first_hash, :hash
  def hash = ($calls << :kernel; first_hash)
end
fresh = Plain.new
2.times { put(hash, fresh, 1) }
puts [hash.size, $calls].inspect
