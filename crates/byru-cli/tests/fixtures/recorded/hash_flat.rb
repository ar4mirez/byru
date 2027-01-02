# Pairs taken out of a Hash and stored again, alone, while it is iterated and by
# the methods of its own keys; and what the pairs it hands out are.
def answer
  yield
rescue StandardError => e
  "#{e.class}: #{e.message}"
end

def show(name, *what) = puts("#{name}: #{what.map(&:inspect).join(' | ')}")

# A Hash against a plain list of pairs, over sizes that are scanned and sizes
# that have a table, and keys of each kind.
KINDS = {integer: ->(i) { i }, symbol: ->(i) { :"s#{i}" }, string: ->(i) { "k#{i}" }, float: ->(i) { i + 0.5 },
         array: ->(i) { [i, "x"] }, mixed: ->(i) { [i, "m#{i}", :"m#{i}", i * 1.5, nil][i % 5] }}
class Dice
  def initialize(seed) = @at = seed
  def roll(n) = (@at = (@at * 1_103_515_245 + 12_345) % 2_147_483_648) / 65_536 % n
end

def same?(hash, list)
  hash.to_a == list && hash.keys == list.map(&:first) && hash.values == list.map(&:last) &&
    hash.size == list.size && hash.first == list.first && list.all? { |k, v| hash.key?(k) && hash[k] == v }
end

KINDS.each do |name, key|
  [3, 9, 17, 40, 200].each do |room|
    dice = Dice.new(room)
    hash = {}
    list = []
    wrong = 0
    taken = []
    400.times do |n|
      k = key.(dice.roll(room))
      at = list.index { |held, _| held.eql?(k) }
      case dice.roll(8)
      when 0, 1, 2, 3
        hash[k] = n
        at ? list[at][1] = n : list << [k, n]
      when 4, 5
        taken << hash.delete(k)
        wrong += 1 unless taken.last == (at && list.delete_at(at).last)
      when 6
        taken << hash.shift
        wrong += 1 unless taken.last == list.shift
      else
        bound = dice.roll(400)
        hash.delete_if { |_, v| v < bound && v.odd? }
        list.reject! { |_, v| v < bound && v.odd? }
      end
      wrong += 1 if n % 7 == 0 && !same?(hash, list)
    end
    show("#{name} #{room}", wrong, same?(hash, list), hash.dup == hash, hash.size, taken.compact.size)
  end
end

# A queue and a cache kept for long.
queue = {}
50.times { |i| queue[i] = i }
sum = 0
3000.times { |i| sum += queue.shift.last; queue[i + 50] = i }
show("queue", sum, queue.size, queue.first, queue.keys.last, queue.key?(2999), queue.key?(3000))
cache = {}
hits = 0
dice = Dice.new(7)
3000.times do |i|
  k = "page#{dice.roll(60)}"
  if (held = cache.delete(k))
    hits += 1
    cache[k] = held
  else
    cache.shift if cache.size == 30
    cache[k] = i
  end
end
show("cache", hits, cache.size, cache.keys.first(4), cache.values.last(3))
one = {a: 1, b: 2, c: 3}
1000.times { one.delete(:b); one[:b] = 2 }
show("the same key", one)
big = (0...5000).to_h { |i| [i, i] }
4999.times { |i| big.delete(i) }
show("nearly emptied", big, big.each { |k, v| break [k, v] }, big.shift, big.shift, big.size)

# Changes while it is iterated.
[3, 12, 40].each do |n|
  fresh = -> { (0...n).to_h { |i| [i, i.to_s] } }
  h = fresh.()
  seen = []
  h.each { |k, _| seen << k; h.delete(k + 1); h.delete(k) if k % 4 == 0 }
  show("#{n} deletes ahead", seen, h.keys)
  h = fresh.()
  seen = []
  h.each { |k, v| seen << k; h.shift; h[n - 1] = v if h.key?(n - 1) }
  show("#{n} shifts", seen, h)
  h = fresh.()
  show("#{n} stores", answer { h.each { |k, _| h.delete(k); h[k] = 1 } }, h.size, (h[:after] = 1))
  h = fresh.()
  seen = []
  h.each { |a, _| h.each_key { |b| seen << [a, b] if b == a + 1; h.delete(b) if b == a + 2 } }
  show("#{n} nested", seen, h.keys, (h[:after] = 1))
  h = fresh.()
  show("#{n} clear", answer { h.each { h.clear } }, h, h.size)
  h = fresh.()
  show("#{n} break", h.each { |k, _| h.delete(k); break k if k == 1 }, h.size, (h[:after] = 1))
  h = fresh.()
  show("#{n} raise", answer { h.each_value { |v| h.delete(0); raise v } }, h.size, (h[:after] = 1))
  steps = (h = fresh.()).each
  show("#{n} enumerator", steps.next, h.delete(1), steps.next, h.size)
end

# Each pair handed out is an Array of its own, unless the block takes it apart.
[2, 20].each do |n|
  h = (0...n).to_h { |i| [i, i] }
  pairs = []
  h.each { |pair| pair[1] = 5; pairs << pair }
  show("#{n} pairs written to", h[1], pairs.size, pairs.map(&:object_id).uniq.size == n, pairs[1])
  show("#{n} by each", h.each { |pair| pair.clear }.size, h[0], h.key?(nil))
  kept = []
  h.each { |*rest| kept << rest }
  h.each_pair { |k, v| kept << [k, v] }
  h.each(&->(pair) { kept << pair })
  h.map { |pair| kept << pair }
  h.any? { |pair| kept << pair; false }
  show("#{n} kept", kept.uniq.size, kept.first, kept.last)
  show("#{n} shift", (pair = h.shift), pair << 1, h.size)
  show("#{n} to_a", (rows = h.to_a).first, rows.first.push(9), h.first)
end

# A Hash frozen midway.
%i[delete_if reject! select! keep_if filter! transform_values!].each do |name|
  [4, 20].each do |n|
    h = (0...n).to_h { |i| [i, i] }
    said = answer { h.send(name) { |*a| h.freeze if a.last == 2; a.last.even? } }
    show("#{name} #{n}", said.class, h.size, h.frozen?, h.first(3))
    h = (0...n).to_h { |i| [i, i] }
    sizes = []
    h.send(name) { |*a| sizes << h.size; a.last.even? }
    show("#{name} #{n} sees", sizes)
  end
end

# A key whose methods change the Hash it is looked up in.
class Key
  attr_reader :at
  def initialize(at, log = nil, &block) = (@at, @log, @block = at, log, block)
  def hash = (@log&.push("h#{at}"); act(:hash); 7)
  def eql?(other) = (@log&.push("e#{at}-#{other.at}"); act(:eql?); other.at == at)
  def act(name) = (block, @block = @block, nil; block&.call(name) == :again and @block = block)
  def inspect = "K#{at}"
  alias to_s inspect
end
[3, 12].each do |n|
  %i[hash eql?].each do |where|
    {freeze: ->(h) { h.freeze }, clear: ->(h) { h.clear }, shift: ->(h) { h.shift }}.each do |does, change|
      [1, 99].each do |at|
        {"[]=": ->(h, k) { h[k] = :new }, delete: ->(h, k) { h.delete(k) }, key?: ->(h, k) { h.key?(k) },
         update: ->(h, k) { h.update({k => :new}).size }, merge: ->(h, k) { h.merge({k => :new}).size }}.each do |name, call|
          h = (0...n).to_h { |i| [Key.new(i), i] }
          k = Key.new(at) { |now| now == where ? change.(h) : :again }
          show("#{n} #{name} #{at} #{does} in #{where}", answer { call.(h, k) }.to_s[0, 60], h.size, h.values.first(2))
        end
      end
    end
  end
end
log = []
h = (0...4).to_h { |i| [Key.new(i, log), i] }
h.delete(Key.new(1, log))
h[Key.new(1, log)] = 1
h.key?(Key.new(5, log))
show("asked", log.join(" "))

# Literals.
log = []
key = ->(i) { log << "k#{i}"; Key.new(i, log) }
value = ->(i) { log << "v#{i}"; i }
literal = {key.(1) => value.(1), key.(2) => value.(2), key.(1) => value.(3)}
show("literal", literal, log.join(" "))
rest = {b: 2, a: 1}
show("splats", {a: 0, **rest, c: 3}, {**rest, a: 5}, {**rest}.equal?(rest), {"s" => 1, **{}}, {**nil})
text = +"text"
held = {text => 1}
text << "!"
show("string key", held, held.keys[0].frozen?, held["text"])
def keywords(a:, b: 2, **rest) = [a, b, rest]
show("keywords", keywords(a: 1, z: 3, y: 4), keywords(**{a: 1, b: 5}), keywords(a: 1, **rest.slice(:b), x: 9))
case {name: "n", size: 3, left: [1]}
in {name: String => name, **others} then show("pattern", name, others)
end
show("a large literal", eval("{#{(0...300).map { |i| "#{i} => #{i * 2}" }.join(', ')}}").sum { |k, v| k + v })

# Compared by identity, rehashed, defaults, a subclass, a Set, Marshal.
same = {}.compare_by_identity
first, second = +"a", +"a"
same[first] = 1
same[second] = 2
show("identity", same, same.delete(+"a"), same.delete(first), same, same.size)
moved = [1]
h = {moved => :a, [2] => :b, 3 => :c}
moved << 2
show("changed key", h[moved], h.delete(moved), h.rehash[moved], h.delete([1, 2]), h)
h = Hash.new { |hash, k| hash[k] = k * 2 }
h[1]
h.delete(1)
show("default", h[2], h, h.shift, h.shift, h.delete(5) { :none })
class Kept < Hash; end
kept = Kept[1, 2, 3, 4]
kept.delete(1)
show("subclass", kept.class, kept.select { true }.class, kept.merge({5 => 6}), kept.reject { true }.class)
require "set"
set = Set.new(1..20)
15.times { |i| set.delete(i) }
set << 3 << 30
show("set", set.to_a, set.include?(3), set.include?(4), set.size, set == Set[30, 3, 15, 16, 17, 18, 19, 20])
h = (0...20).to_h { |i| [i, i.to_s] }
10.times { h.shift }
h.delete(15)
show("marshal", Marshal.dump(h).sum, Marshal.load(Marshal.dump(h)) == h, h.hash == h.dup.hash, h.inspect)

# Methods that take no argument, given one, however they are called.
class Passing < Hash
  def size(...) = super
  def length(...) = super
  def empty?(...) = super
  def compare_by_identity?(...) = super
  def keys(...) = super
  def values(...) = super
  def to_a(...) = super
  def shift(...) = super
end
%i[size length empty? compare_by_identity? keys values to_a shift].each do |name|
  fresh = -> { {a: 1, b: 2} }
  held = fresh.().method(name)
  show("#{name} takes", held.arity, held.parameters, Hash.instance_method(name).arity)
  2.times do
    show("#{name} right", fresh.().send(name), fresh.().method(name).call, name.to_proc.call(fresh.()),
         Passing[a: 1, b: 2].send(name), fresh.().send(name, *[], **{}), fresh.().send(name) { 5 })
    show("#{name} wrong", *[answer { fresh.().send(name, 1) }, answer { fresh.().send(name, a: 1) },
         answer { fresh.().public_send(name, 1, 2) }, answer { fresh.().send(name, *[1, 2, 3]) },
         answer { fresh.().method(name).call(1) }, answer { fresh.().method(name).call(a: 1) },
         answer { name.to_proc.call(fresh.(), 1) }, answer { name.to_proc.call(fresh.(), a: 1) },
         answer { Passing[a: 1].send(name, 1) }, answer { Passing[a: 1].send(name, a: 1) },
         answer { fresh.().send(name, 1, &:itself) }].tally)
  end
end
2.times do
  h = {a: 1}
  show("written out", answer { h.size(1) }, answer { h.size(a: 1) }, answer { h.length(1) }, answer { h.length(a: 1) },
       answer { h.empty?(1) }, answer { h.empty?(a: 1) }, answer { h.compare_by_identity?(1) },
       answer { h.compare_by_identity?(a: 1) }, answer { h.size(*[1]) }, answer { h.size(**{a: 1}) },
       h.size, h.length, h.empty?, h.compare_by_identity?, h.size(&:x), h.empty? { 1 }, {}.empty?)
end
show("two at a time", answer { [{a: 1}, 1].inject(&:size) }, answer { [{}, 1].inject(&:empty?) })

# What takes all the pairs, of a few and of more than one pass goes over,
# whole and with pairs gone from the front, the middle and the end.
class Whole < Hash
  def keys = super
  def values = super
  def to_a = super
  def flatten(*) = super
end
[0, 3, 10_000, 10_001, 25_000].each do |size|
  gone = {none: [], front: 0...size / 3, middle: size / 3...size / 2, end: size - size / 4...size, thirds: (0...size).step(3)}
  gone.each do |where, positions|
    h = (0...size).to_h { |i| [i, i.to_s] }
    positions.each { |i| h.delete(i) }
    whole = Whole[h]
    left = (0...size).to_a - positions.to_a
    want = {keys: left, values: left.map(&:to_s), to_a: left.map { |i| [i, i.to_s] }, flatten: left.flat_map { |i| [i, i.to_s] }}
    got = want.map do |name, answer|
      [h.public_send(name), h.method(name).call, name.to_proc.call(h), whole.public_send(name)].map { |list| list == answer }
    end
    got << [h.keys == left, h.values == want[:values], h.to_a == want[:to_a], h.flatten == want[:flatten]]
    got << [h.keys.push(:more).size, h.to_a.unshift(1).size, h.values.pop, h.flatten.shift, h.to_a.first&.frozen?]
    show("#{where} of #{size}", h.size, *got.map(&:tally))
  end
end
