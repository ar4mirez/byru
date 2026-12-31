# `include?`, `join`, `flatten`, `|` and `uniq!` answer where they are called for
# plain elements, and through `core/array.rb` for the rest (#131). Each row
# goes through one site, so that a site which has answered itself meets what it
# must not, and the other way round.

def show(name)
  answer = begin
    yield
  rescue Exception => error
    "#{error.class}: #{error.message.lines.first.to_s.chomp}"
  end
  answer = [answer, answer.encoding] if String === answer
  puts "#{name}: #{answer.inspect.gsub(/0x\h+/, "0x")}"
end

$log = []

class Loose
  def initialize(name) = @name = name
  def ==(other) = ($log << [:==, @name, other.class]; true)
  def inspect = "#<Loose #{@name}>"
end

class Textual
  def to_str = ($log << :to_str; "a")
  def ==(other) = ($log << :asked; other == "a")
end

class Listed
  def initialize(list) = @list = list
  def to_ary = ($log << :to_ary; @list)
end

class Missing
  def respond_to_missing?(name, all) = ($log << [:missing?, name]; name == :to_ary)
  def method_missing(name, *) = name == :to_ary ? [7, 8] : super
end

class Private
  private def to_ary = [:private]
end

class Unanswering
  def respond_to?(name, all = false) = ($log << [:respond_to?, name]; false)
  def to_ary = [:never]
end

class List < Array
  def [](*) = raise("[]")
  def size = raise("size")
  def length = raise("length")
  def each = raise("each")
  def ==(other) = ($log << :list; super)
end

class Text < String; end

class Alike < String
  def ==(other) = ($log << :alike; true)
  def eql?(other) = ($log << :eql; true)
  def hash = ($log << :hash; 1)
end

class Keyed
  attr_reader :key
  def initialize(key) = @key = key
  def hash = @key.hash
  def eql?(other) = @key == other.key
  def inspect = "K#{@key}"
end

class Same
  def eql?(other) = true
end

class Plain
  def initialize(at) = @at = at
  def inspect = "P#{@at}"
end

plain = Plain.new(0)
nan = Float::NAN
odd = Object.new
def odd.==(other) = ($log << :odd; true)
klass = Class.new { def self.==(other) = ($log << :klass; true) }
below = Class.new(klass)
unequal = Object.new
def unequal.==(other) = false
undefined = Class.new { undef_method :== }.new

puts "-- include?"
include_rows = {
  symbols: [%i[a b c], :c], no_symbol: [%i[a b c], :d], nothing: [[], 1], nils: [[nil, false], nil],
  false_: [[nil, true], false], strings: [%w[a b], "b"], no_string: [%w[a b], "c"], string_symbol: [["a"], :a],
  symbol_string: [[:a], "a"], integers: [[1, 2, 3], 3], no_integer: [[1, 2], 4], float_in_integers: [[1, 2], 2.0],
  integer_in_floats: [[1.0, 2.5], 1], nan_itself: [[nan], nan], other_nan: [[nan], 0.0 / 0.0], zeros: [[0.0], -0.0],
  big: [[2**70], 2**70], big_float: [[2**70], (2**70).to_f], float_big: [[(2**70).to_f], 2**70],
  close: [[2**54 + 1], (2**54).to_f], rational: [[1], 1r], complex: [[1], Complex(1, 0)],
  number_asks: [[1], Loose.new(1)], symbol_does_not: [[:a, nil, true], Loose.new(2)],
  string_asks: [["a"], Textual.new], string_does_not: [["a"], Loose.new(3)],
  object: [[plain, Plain.new(1)], plain], no_object: [[Plain.new(1)], plain], objects_int: [[plain], 1],
  own: [[Loose.new(4)], 1], own_late: [[1, :a, "x", Loose.new(5)], :b], early: [[1, :b, Loose.new(6)], :b],
  identity_first: [[unequal], unequal], singleton: [[odd], 1], undefined: [[undefined], 1],
  classes: [[String, Kernel, Array], Array], no_class: [[String, Kernel], Hash], own_class: [[String, klass], Hash],
  inherited_class: [[below], Hash], subclass: [[Text.new("a")], "a"], in_subclass: [["a"], Text.new("a")],
  alike: [[Alike.new("a")], "b"], in_alike: [["a"], Alike.new("b")], arrays: [[[1, [2]]], [1, [2]]],
  no_array: [[[1]], [2]], list: [List[1, 2], 2], lists: [[List[1]], [1]], ranges: [[1..2], 1..2],
  latin: [["é".encode("ISO-8859-1")], "é"], bytes: [["é".b], "é"], ascii: [["a".b], "a"], wide: [["a".encode("UTF-16LE")], "a"],
  empties: [["".encode("UTF-16LE")], ""], hashes: [[{a: 1}], {a: 1}], time: [[Time.at(0)], Time.at(0)]
}
2.times do
  include_rows.each do |name, (array, wanted)|
    $log.clear
    show(name) { [array.include?(wanted), $log] }
  end
end
show(:frozen) { [1, 2].freeze.include?(2) }
show(:arity) { [1].include? }
show(:arities) { [1].include?(1, 2) }
show(:splat) { [1].include?(*[1]) }
show(:block) { [1].include?(1) { raise } }
show(:send) { [[1].send(:include?, 1), [1].public_send(:include?, 2), [1].method(:include?).call(1)] }

puts "-- join"
latin = "é".encode("ISO-8859-1")
wide = "é".encode("UTF-16LE")
recursive = ["a"]
recursive << recursive
join_rows = {
  strings: [%w[a b c], "-"], one: [%w[a], "-"], none: [[], "-"], nil_: [%w[a b], nil], empty: [%w[a b], ""],
  blanks: [["", ""], ","], utf8: [["é", "b"], ","], utf8_late: [["b", "é"], ","], separator: [%w[a b], "é"],
  latin: [[latin, latin], ","], latin_late: [["a", latin], ","], latin_first: [[latin, "a"], "-"],
  clash: [["é", latin], ","], clash_separator: [[latin, "a"], "é"], blank_latin: [["", latin], ""],
  blank_first: [["".b, "é"], ""], blank_then: [["".b, "a"], ""], ascii: [["a".encode("US-ASCII"), "b"], ","],
  ascii_late: [["a".encode("US-ASCII"), "é"], ","], binary: [["\xff".b, "a"], ","], binary_clash: [["\xff".b, "é"], ","],
  broken: [["\xff", "a"], ","], wide: [[wide, wide], nil], wide_separator: [[wide, wide], ","],
  wide_blank: [[wide, "".encode("UTF-16LE")], ""], blank_wide: [["a", "".encode("UTF-16LE")], nil],
  wide_one: [[wide], ","], subclass: [[Text.new("a"), "b"], Text.new("-")], alike: [[Alike.new("a"), "b"], "-"],
  numbers: [[1, 2.5, 2**70], " "], mixed: [["a", :b, 3, nil, true], "-"], nested: [["a", ["b", ["c"]], []], "-"],
  recursive: [recursive, "-"], textual: [["x", Textual.new], "-"], listed: [["x", Listed.new(%w[y z])], "-"],
  separator_asks: [%w[a b], Textual.new], separator_wrong: [%w[a b], 1], none_wrong: [[], 1], one_wrong: [%w[a], :b],
  list: [List["a", "b"], "-"], missing: [[Missing.new], "-"], object: [[Object.new], "-"]
}
2.times do
  join_rows.each do |name, (array, separator)|
    $log.clear
    show(name) { array.join(separator).then { |s| [s.class, s.sub(/0x\h+/, "0x"), s.encoding, s.valid_encoding?, s.frozen?, $log] } }
  end
end
show(:bare) { %w[a b].join }
show(:bare_empty) { [].join }
show(:star) { %w[a b] * "," }
joined = %w[a b].join(",")
joined << "é"
show(:grown) { joined }
first = ["only"]
show(:copied) { first.join(",") << "x"; first }
$VERBOSE = nil
$, = "+"
show(:default) { [%w[a b].join, %w[a b].join(nil), %w[a b].join("-"), [].join] }
$, = nil
show(:default_gone) { %w[a b].join }

puts "-- flatten"
deep = [1]
40.times { deep = [deep, :x] }
shared = [1, 2]
flatten_rows = {
  flat: %w[a b], none: [], nested: [1, [2, [3, [4]]], [], [[]]], twice: [shared, shared, [shared]], recursive: recursive,
  inner: [1, [2, recursive]], listed: [1, Listed.new([2, [3]])], listed_nil: [Listed.new(nil)],
  missing: [Missing.new], private: [Private.new], unanswering: [Unanswering.new, 1], list: List[1, List[2]], in_list: [List[1, [2]], 3],
  classes: [String, [Kernel]], hashes: [{a: [1]}, [nil, true, 2.5]], deep: deep, objects: [plain, [plain]], strings: ["a", ["b"]]
}
2.times do
  flatten_rows.each do |name, array|
    $log.clear
    show(name) { array.flatten.then { |a| [a.class, a.map { |e| Unanswering === e ? :unanswering : e }, a.equal?(array), $log] } }
  end
end
show(:levels) { [[1, [2, [3]]].flatten(1), [1, [2]].flatten(0), [1, [2, [3]]].flatten(-1), [1, [[2]]].flatten(nil)] }
show(:wrong_level) { [1].flatten("a") }
show(:late_to_ary) do
  late = Plain.new(9)
  answers = 2.times.map do |turn|
    def late.to_ary = [:late] if turn == 1
    [late, 1].flatten
  end
  answers
end

puts "-- |"
union_rows = {
  strings: [%w[a b a], %w[b c]], symbols: [%i[a b], %i[b c]], integers: [[1, 2, 1], [2, 3]], none: [[], []], left: [[1, 1], []],
  mixed: [[1, "1", :"1", nil], [nil, true, false, 1]], floats: [[1, 1.0], [1.0, nan, nan]], zeros: [[0.0], [-0.0]],
  many: [(1..40).map(&:to_s), (20..50).map(&:to_s)], many_integers: [(1..40).to_a, (20..50).to_a],
  subclass: [[Text.new("a")], ["a"]], alike: [[Alike.new("a")], ["b"]], in_alike: [["b"], [Alike.new("a")]],
  many_alike: [["b"] * 20, [Alike.new("a"), Alike.new("b")]], keyed: [[Keyed.new(1), Keyed.new(2)], [Keyed.new(1)]],
  same: [[Same.new], [Same.new]].map { |a| a.each { |o| def o.inspect = "S" } }, objects: [[plain, plain], [Plain.new(1), plain]],
  latin: [["é", latin], ["é".b]], ascii: [["a"], ["a".b]], big: [[2**70], [2**70]],
  arrays: [[[1]], [[1]]], listed: [[1], Listed.new([1, 2])], wrong: [[1], 1], missing: [[1], Missing.new], list: [List[1], List[1, 2]]
}
2.times do
  union_rows.each do |name, (left, right)|
    $log.clear
    show(name) { (left | right).then { |a| [a.class, a, $log.uniq] } }
  end
end
first = +"a"
show(:first_kept) { ([first] | ["a"])[0].equal?(first) }

puts "-- uniq!"
uniq_rows = {
  strings: %w[a b a c b], distinct: %w[a b c], one: %w[a], none: [], integers: [1, 2, 1, 1], symbols: %i[a a], mixed: [1, 1.0, "1", :"1", nil, nil],
  many: (1..60).map { |i| (i % 7).to_s }, objects: [plain, Plain.new(1), plain], keyed: [Keyed.new(1), Keyed.new(1)], own_one: [Alike.new("a")],
  alike: [Alike.new("a"), Alike.new("b")], text: [Text.new("a"), "a"], latin: ["é", latin, "é".b, "é"], arrays: [[1], [1]], hashes: [{a: 1}, {a: 1}],
  classes: [String, String, Kernel], list: List["a", "a", "b"]
}
2.times do
  uniq_rows.each do |name, array|
    $log.clear
    copy = array.dup
    show(name) { copy.uniq!.then { |a| [a.nil? ? nil : a.equal?(copy), copy, $log.size > 0] } }
    show(:after) { copy.push(0).last(2) }
  end
end
show(:frozen) { %w[a a].freeze.uniq! }
show(:frozen_one) { %w[a].freeze.uniq! }
show(:block) { [1, 2, 3, 4].uniq!(&:odd?) }
show(:shifted) { a = %w[x a b a b]; a.shift; [a.uniq!, a.unshift("z")] }
show(:emptied) { a = %w[a a a]; a.uniq!; a << "b"; a }

puts "-- a walk"
show(:grown) { a = [1, 2]; seen = []; a.each { |x| seen << x; a << x + 2 if a.size < 6 }; seen }
show(:cut) { a = [1, 2, 3, 4]; seen = []; a.each { |x| seen << x; a.pop }; seen }
show(:cleared) { a = [1, 2, 3]; a.map { |x| a.clear; x } }
show(:replaced) { a = [1, 2, 3]; a.select { |x| a.replace([9, 9, 9, 9]) if x == 1; x == 9 } }
show(:frozen_part_way) { a = [1, 2]; a.each { |x| a.freeze; a << x } }
show(:push_frozen) { [1].freeze << 2 }
show(:push_chain) { a = []; a << 1 << 2; a.push(3).push(4).append(5) }
show(:push_itself) { a = []; a << a; a }
show(:push_list) { a = List.new; a << 1; a.push(2); a.to_a.inspect }
show(:next_break) { [[1, 2, 3].each { |x| next if x == 1; break x * 10 }, [1, 2].map { |x| next 5 if x == 1; x }] }
show(:throw) { catch(:out) { [1, 2].select { |x| throw :out, x } } }
show(:raise) { [1, 2].each { |x| raise IndexError, "at #{x}" } }
show(:fiber) { f = Fiber.new { [1, 2, 3].map { |x| Fiber.yield(x) } }; [f.resume, f.resume(:a), f.resume(:b), f.resume(:c)] }
show(:external) { e = [1, 2].each; [e.next, e.next, (e.next rescue "stop"), e.size] }
show(:enumerators) { %i[each map select each_with_index].map { |m| e = [1, 2, 3].public_send(m); [e.size, e.inspect] } }

def given = block_given?
def given_in_block = [1].map { block_given? }
define_method(:defined) { block_given? }
def given_by_eval = eval("block_given?")
def given_to_lambda = -> { block_given? }.call
show(:given) { [given, given {}, given(&nil), given(&:x), given_in_block, given_in_block {}, given_by_eval {}, given_to_lambda {}, defined {}] }

puts "-- what a program sees"
class Teller
  def ==(other) = raise("told")
  def to_ary = raise("asked")
  def to_s = raise("spoken")
end
%i[include? join flatten | uniq!].each do |name|
  args = { include?: [1], "|": [[1]] }.fetch(name, [])
  begin
    [Teller.new].public_send(name, *args)
  rescue => error
    puts "#{name} #{error.message} #{error.backtrace_locations.map(&:lineno).then { |l| l[0] - __LINE__ }}"
  end
end
module Refining
  refine(Array) do
    def include?(other) = :refined
    def join(*) = :refined
    def |(other) = :refined
  end
  refine(String) { def ==(other) = true }
end
module Refined
  using Refining
  p [[1].include?(1), [1].join, [1] | [2], [1].flatten, %w[a a].uniq!]
end
show(:unrefined) { [[1].include?(1), ["a"].include?("b"), [1] | [2]] }
one = %w[a b]
def one.join(*) = "mine"
def one.include?(*) = super && "mine"
show(:singleton) { [one.join("-"), one.include?("a"), one.include?("c"), %w[a b].join("-")] }
class Mine < Array
  def include?(x) = "#{super} mine"
  alias has? include?
  alias joined join
end
show(:subclass) { [Mine["a"].include?("a"), Mine["a"].has?("b"), Mine["a", "b"].joined("+")] }
events = []
trace = TracePoint.new(:call, :return) { |t| events << t.method_id }
2.times { trace.enable { %w[a a].include?("a"); %w[a].join; [1].flatten; %w[a a].uniq!; [1].each { given } } }
p events
ready = Queue.new
walkers = 4.times.map { |i| Thread.new { ready.pop; (1..2000).map { |x| [x, [i]].flatten.join(",").size }.sum } }
walkers.size.times { ready << 1 }
p walkers.map(&:value)
p 2.times.map { |i| Ractor.new(i) { |n| [%w[a b].include?("b"), [n, [n]].flatten, %w[a b].join("-"), [n] | [1], [n, n].uniq!, (1..5).map { |x| x * n }] } }.map(&:value)
def dive(n) = [n].each { |x| dive(x + 1) }
show(:deep_walk) { begin; dive(0); rescue SystemStackError => e; e.class; end }
show(:after) { [%w[a b].include?("a"), [1, [2]].flatten] }
