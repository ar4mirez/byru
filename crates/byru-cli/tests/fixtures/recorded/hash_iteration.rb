# A Hash that is being iterated takes no new key: which methods iterate, what
# else they refuse meanwhile, and that every way out of the block ends it.
def answer
  value = yield
  value.equal?($hash) ? "itself" : value.inspect
rescue StandardError => e
  "#{e.class}: #{e.message}"
end

def fresh = $hash = {a: 1, b: 2, c: 3}
def add(hash) = answer { hash[:new] = 0; hash.delete(:new) }

# An object whose `name` runs the block, for what calls it between two pairs.
def calling(name, value, &block)
  Object.new.tap { |o| o.define_singleton_method(name) { |*| block.call; value } }
end

# What `change` answers the first time `walk`'s block runs, how often it ran,
# the keys left, and whether the Hash takes a key after it.
def during(walk, change)
  hash = fresh
  runs = 0
  first = nil
  walk.call(hash, lambda do
    runs += 1
    raise "no end" if runs > 20
    first ||= answer { change.call(hash) }
  end)
  "#{first}; #{runs} runs, #{hash.keys.size} keys, then #{add(hash)}"
end

WALKS = {
  each: ->(h, b) { h.each { b.() } }, each_pair: ->(h, b) { h.each_pair { b.() } },
  each_key: ->(h, b) { h.each_key { b.() } }, each_value: ->(h, b) { h.each_value { b.() } },
  for: ->(h, b) { for _ in h do b.() end },
  select!: ->(h, b) { h.select! { b.(); true } }, filter!: ->(h, b) { h.filter! { b.(); true } },
  keep_if: ->(h, b) { h.keep_if { b.(); true } }, reject!: ->(h, b) { h.reject! { b.(); false } },
  delete_if: ->(h, b) { h.delete_if { b.(); false } }, any?: ->(h, b) { h.any? { b.(); false } },
  "any?(pattern)": ->(h, b) { h.any?(calling(:===, false, &b)) },
  transform_values!: ->(h, b) { h.transform_values! { b.(); 1 } },
  transform_keys: ->(h, b) { h.transform_keys { |k| b.(); k } }, to_h: ->(h, b) { h.to_h { |k, v| b.(); [k, v] } },
  map: ->(h, b) { h.map { b.() } }, flat_map: ->(h, b) { h.flat_map { b.(); [1] } }, filter_map: ->(h, b) { h.filter_map { b.() } },
  find: ->(h, b) { h.find { b.(); false } }, find_all: ->(h, b) { h.find_all { b.(); true } }, count: ->(h, b) { h.count { b.(); true } },
  all?: ->(h, b) { h.all? { b.(); true } }, none?: ->(h, b) { h.none? { b.(); false } },
  inject: ->(h, b) { h.inject(0) { b.(); 0 } }, sum: ->(h, b) { h.sum { b.(); 0 } }, min_by: ->(h, b) { h.min_by { b.(); 1 } },
  sort_by: ->(h, b) { h.sort_by { b.(); 1 } }, group_by: ->(h, b) { h.group_by { b.(); 1 } }, partition: ->(h, b) { h.partition { b.(); true } },
  each_with_index: ->(h, b) { h.each_with_index { b.() } }, each_with_object: ->(h, b) { h.each_with_object([]) { b.() } },
  each_slice: ->(h, b) { h.each_slice(1) { b.() } }, each_entry: ->(h, b) { h.each_entry { b.() } }, cycle: ->(h, b) { h.cycle(1) { b.() } },
  zip: ->(h, b) { h.zip([1, 2, 3]) { b.() } }, lazy: ->(h, b) { h.lazy.map { b.() }.to_a }, "each.with_index": ->(h, b) { h.each.with_index { b.() } },
  "merge's receiver": ->(h, b) { h.merge!({a: 5, b: 6}) { b.(); 1 } }, "merge's argument": ->(h, b) { {a: 5, b: 6}.merge(h) { b.(); 1 } },
  value?: ->(h, b) { h[:a] = calling(:==, false, &b); h.value?(9) }, key: ->(h, b) { h[:a] = calling(:==, false, &b); h.key(9) },
  assoc: ->(h, b) { h.assoc(calling(:==, false, &b)) }, rassoc: ->(h, b) { h.rassoc(calling(:==, false, &b)) },
  "==": ->(h, b) { h[:a] = calling(:==, true, &b); h == {a: 1, b: 2, c: 3} }, "<=": ->(h, b) { h[:a] = calling(:==, true, &b); h <= {a: 1, b: 2, c: 3} },
  inspect: ->(h, b) { h[:a] = calling(:inspect, "o", &b); h.inspect }, hash: ->(h, b) { h[:a] = calling(:hash, 1, &b); h.hash },
  invert: ->(h, b) { h[:a] = calling(:hash, 1, &b); h.invert },
  rehash: ->(h, b) { k = calling(:hash, 1) { $on&.call }; h[k] = 1; $on = b; h.rehash; $on = nil },
  # These walk a copy, or an Array of the pairs.
  select: ->(h, b) { h.select { b.(); true } }, filter: ->(h, b) { h.filter { b.(); true } }, reject: ->(h, b) { h.reject { b.(); false } },
  transform_values: ->(h, b) { h.transform_values { b.(); 1 } }, transform_keys!: ->(h, b) { h.transform_keys! { |k| b.(); k } },
  sort: ->(h, b) { h.sort { b.(); 0 } }, reverse_each: ->(h, b) { h.reverse_each { b.() } }, "to_a.each": ->(h, b) { h.to_a.each { b.() } },
  # These do not walk.
  "default block": ->(h, b) { h.default_proc = proc { b.() }; h[:zz] }, fetch: ->(h, b) { h.fetch(:zz) { b.() } }, delete: ->(h, b) { h.delete(:zz) { b.() } },
}
CHANGES = {
  "[]= new": ->(h) { h[:new] = 1 }, "[]= old": ->(h) { h[:b] = 9 }, "[]= String": ->(h) { h["new"] = 1 }, store: ->(h) { h.store(:new, 1) },
  "default block stores": ->(h) { h.default_proc = proc { |x, k| x[k] = 1 }; h[:new] }, "fetch block stores": ->(h) { h.fetch(:new) { h[:new] = 1 } },
  "merge! new": ->(h) { h.merge!({new: 1}) }, "merge! old": ->(h) { h.merge!({a: 1}) }, "update, block": ->(h) { h.update({a: 3, new: 1}) { 7 } }, "merge! itself": ->(h) { h.merge!(h) },
  "delete this": ->(h) { h.delete(:a) }, "delete next": ->(h) { h.delete(:b) }, "delete all to come": ->(h) { h.delete(:b); h.delete(:c) }, "delete and store": ->(h) { h.delete(:c); h[:c] = 1 },
  shift: ->(h) { h.shift }, clear: ->(h) { h.clear }, "clear and store": ->(h) { h.clear; h[:a] = 1 }, "delete_if": ->(h) { h.delete_if { |k, _| k == :b } }, compact!: ->(h) { h.compact! },
  replace: ->(h) { h.replace({x: 1}) }, "replace(5)": ->(h) { h.replace(5) }, "replace(itself)": ->(h) { h.replace(h) }, initialize_copy: ->(h) { h.send(:initialize_copy, {x: 1}) }, "initialize_copy(itself)": ->(h) { h.send(:initialize_copy, h) },
  rehash: ->(h) { h.rehash }, compare_by_identity: ->(h) { h.compare_by_identity }, transform_keys!: ->(h) { h.transform_keys!(&:to_s) }, transform_values!: ->(h) { h.transform_values! { 0 } },
  "dup and add": ->(h) { h.dup.tap { |d| d[:new] = 1 }.size }, "clone and add": ->(h) { h.clone.tap { |d| d[:new] = 1 }.size }, "merge and add": ->(h) { h.merge({z: 1}).tap { |d| d[:new] = 1 }.size }, "Marshal and add": ->(h) { Marshal.load(Marshal.dump(h)).tap { |d| d[:new] = 1 }.size },
  "what shows": ->(h) { [h.instance_variables, h.inspect, h == {a: 1, b: 2, c: 3}, h.hash == {a: 1, b: 2, c: 3}.hash, h.size] },
}
WALKS.each { |name, walk| puts "#{name}: #{during(walk, CHANGES[:"[]= new"])}" }
WALKS.each { |name, walk| puts "rehash in #{name}: #{during(walk, CHANGES[:rehash])}" unless name == :rehash }
%i[each each_value any? delete_if].each { |walk| CHANGES.each { |name, change| puts "#{name} in #{walk}: #{during(WALKS[walk], change)}" } }

def leave(name, hash = fresh)
  yield hash
rescue StandardError, SystemStackError => e
  puts "#{name} raised #{e.class}"
ensure
  puts "after #{name}: #{add(hash)}"
end
def returns(hash) = hash.each { [1].each { return 1 } }
def deep(hash, n, &block) = n == 0 ? block.call : hash.each { deep(hash, n - 1, &block); break }
def endless(hash) = hash.each { endless(hash) }

leave("its end") { |h| h.each { } }
leave("next") { |h| h.each { next } }
leave("break") { |h| p h.each { break 5 } }
leave("return") { |h| returns(h) }
leave("throw") { |h| catch(:out) { h.each { h.each_key { throw :out } } } }
leave("raise") { |h| h.each { h.any? { raise "x" } } }
leave("retry") { |h| n = 0; begin; n += 1; h.each { raise "x" if n < 3 }; rescue; retry; end }
leave("a nested break") { |h| h.each { h.each { break }; puts "between: #{add(h)}"; break } }
leave("300 deep") { |h| deep(h, 300) { puts "300 deep: #{add(h)}" } }
leave("a full stack") { |h| endless(h) }
leave("a refusal") { |h| h.each { h[:new] = 1 } }
leave("exit") { |h| begin; h.each { exit }; rescue SystemExit; end }
leave("Thread#kill") { |h| q = Queue.new; t = Thread.new { h.each { q << 1; sleep } }; q.pop; puts "in a thread: #{add(h)}"; t.kill.join }
leave("a thread's own end") { |h| Thread.new { h.each { Thread.exit } }.join }
leave("Thread#raise") { |h| q = Queue.new; t = Thread.new { h.each { q << 1; sleep } rescue 0 }; q.pop; t.raise("x"); t.join }
leave("many threads") { |h| 8.times.map { Thread.new { 50.times { h.each { Thread.pass } } } }.each(&:join) }
leave("a fiber under way") { |h| $fiber = Fiber.new { h.each { Fiber.yield } }; $fiber.resume }
leave("a fiber's end") { |h| f = Fiber.new { h.each { Fiber.yield } }; 4.times { f.resume } }
leave("Fiber#raise") { |h| f = Fiber.new { h.each { Fiber.yield } }; f.resume; f.raise("x") }
leave("Fiber#kill") { |h| f = Fiber.new { h.each { Fiber.yield } }; f.resume; f.kill }
leave("each.next") { |h| $each = h.each; $each.next }
leave("each_key.peek") { |h| $each = h.each_key; $each.peek }
leave("map.next") { |h| $each = h.map; $each.next }
leave("each.next to its end") { |h| e = h.each; loop { e.next } }
leave("rewind") { |h| e = h.each; e.next; e.rewind }
leave("an enumerator collected") { |h| 20.times { h.each.next }; GC.start; GC.start }
leave("what takes the first") { |h| h.first; h.first(2); h.lazy.map { 1 }.first; h.each_slice(2).first; h.each.size }
leave("an empty Hash", {}) { |h| h.each { }; begin; h.each.next; rescue StopIteration; end }
leave("a subclass", Class.new(Hash)[a: 1]) { |h| h.each { puts "in a subclass: #{add(h)}, its copy: #{add(h.dup)}"; break } }
leave("an identity Hash", {}.compare_by_identity.merge!({"a" => 1})) { |h| h.each { puts "by identity: #{add(h)}" } }
leave("many pairs", (0...40).to_h { |i| [i, i] }) { |h| h.each { |k, _| h[k] = 0; h.delete(k + 1) if k.even? }; p h.size }
leave("frozen inside") { |h| h.each { h.freeze; h.each { }; puts "rehash: #{answer { h.rehash }}"; break }; puts "rehash: #{answer { h.rehash }}" }
leave("frozen", {a: 1}.freeze) { |h| h.each { h.each { puts "its copy: #{add(h.dup)}" } } }

# A Ractor's copy is not the one iterated here.
fresh.each do
  puts "in a Ractor: #{Ractor.new($hash) { |h| h[:new] = 1; h.size }.value}"
  break
end

# A Set is walked and refuses in its own words.
set = Set[1, 2]
{add: -> { set << 3 }, "add old": -> { set << 1 }, add?: -> { set.add?(3) }, merge: -> { set.merge([1]) }, replace: -> { set.replace([1]) },
 "replace(itself)": -> { set.replace(set) }, initialize_copy: -> { set.send(:initialize_copy, Set[4]) }, "initialize_copy(itself)": -> { set.send(:initialize_copy, set) },
 reset: -> { set.reset }, compare_by_identity: -> { set.compare_by_identity }, "dup and add": -> { set.dup << 3 }}.each do |name, change|
  set.each { puts "Set #{name}: #{answer(&change)}"; break }
end
%i[each map any? delete_if keep_if select! reject! map!].each { |name| puts "add in Set##{name}: #{answer { Set[1, 2].then { |s| s.send(name) { |x| s << x + 5 } } }}" }
puts "after: #{answer { set << 3 }}"

# Random deletions while two iterations are under way: what each still visits.
random = Random.new(7)
40.times do
  hash = (0...random.rand(3..24)).to_h { |i| [i, i] }
  seen = []
  hash.each_key do |k|
    seen << k
    random.rand(4).times { hash.delete(random.rand(24)) }
    hash.each { |j, _| seen << -j; hash.delete(j + random.rand(3)); break if random.rand(5) == 0 } if random.rand(4) == 0
    hash.shift if random.rand(6) == 0
  end
  puts "#{seen.join(" ")} left #{hash.keys.join(" ")}"
end

# A key taken out: the others stay in order and are found, a Hash of any size
# and one that is being iterated.
puts "-- delete"
big = {}
40.times { |i| big["k#{i}"] = i }
20.times { |i| big.delete("k#{i * 2}") }
p big.size, big["k1"], big["k2"], big.delete("k39"), big.key?("k39"), big.delete("k39"), big.to_a.last
seen = []
going = { a: 1, b: 2, c: 3, d: 4 }
going.each do |key, _|
  seen << key
  going.delete(key)
  going.delete(:c)
end
p seen, going
moved = [1]
held = { moved => 1, 2 => 2 }
moved << 2
p held.delete(moved), held.delete([1]), held.delete(2), held.size
held.rehash
p held.delete(moved), held
# What an iteration was handed is the program's to change.
cut = { a: 1, b: 2, c: 3 }
cut.each_pair { |pair| pair.pop if pair[0] == :b }
cut.delete(:b)
p cut
