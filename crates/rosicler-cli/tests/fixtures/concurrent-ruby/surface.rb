# What the parts of concurrent-ruby that concurrent-ruby-rosicler patches
# answer: `surface.txt` is this script's output on CRuby 4.0.9 with upstream
# concurrent-ruby 1.3.8 (`build.rb`), and `tests/concurrent_ruby.rs` compares
# Rosicler's with it, line for line.
require "bundler/setup"
require "concurrent/map"
require "concurrent/set"
require "concurrent/atomic/thread_local_var"
require "concurrent/atomic/fiber_local_var"

def show(what)
  answer = begin
    yield.inspect
  rescue => e
    "#{e.class}: #{e.message}"
  end
  puts "#{what}: #{answer}"
end

puts "== a default block that uses the map"
# ActiveSupport::Notifications::Fanout's: what raised "deadlock; recursive locking".
map = Concurrent::Map.new { |m, k| m.compute_if_absent(k) { [k] } }
show("compute_if_absent in it") { [map[:a], map[:a].equal?(map[:a]), map.keys] }
map = Concurrent::Map.new { |m, k| m[k] = k.to_s * 2 }
show("a store in it") { [map[:a], map[:b], map.size, map.key?(:a)] }
map = Concurrent::Map.new { |m, k| m.put_if_absent(k, m.size) }
show("put_if_absent and size in it") { [map[:a], map[:b], map[:a]] }
map = Concurrent::Map.new { |m, k| k.zero? ? 0 : m[k] = m[k - 1] + k }
show("a read of another absent key in it") { [map[10], map.size, map.keys.sort] }
map = Concurrent::Map.new { |_, k| raise ArgumentError, "no #{k}" }
show("a raise in it") { map[:a] }
show("the map after the raise") { [map.size, map[:a] = 1, map[:a]] }
map = Concurrent::Map.new { |m, k| [m.equal?(map), k] }
show("what it is given") { [map[:x], map.size] }
copy = map.dup
show("dup keeps it, for the copy") { map = copy; copy[:y] }
map = Concurrent::Map.new { |m, k| m.compute_if_absent(k) { 1 } }
show("fetch, get and key? do not run it") { [map.fetch(:a, 2), map.key?(:a), map.get(:a), map.fetch(:a, 3)] }

puts "== methods that take the lock twice"
map = Concurrent::Map.new
show("compute, absent") { map.compute(:n) { |v| [v] } }
show("compute, present") { map.compute(:n) { |v| [v] } }
show("compute to nil") { [map.compute(:n) { nil }, map.key?(:n)] }
show("compute that raises") { map.compute(:n) { raise "no" } }
show("get_and_set, absent") { map.get_and_set(:s, 1) }
show("get_and_set, present") { [map.get_and_set(:s, 2), map[:s]] }
map = Concurrent::Map.new { |m, k| m[k] = :default }
show("compute does not run the default block") { [map.compute(:n) { |v| v.inspect }, map[:n]] }

puts "== the rest of the map"
map = Concurrent::Map.new
show("store and read") { [map[:a] = 1, map[:a], map[:b], map.size, map.empty?] }
show("compute_if_absent") { [map.compute_if_absent(:a) { 9 }, map.compute_if_absent(:c) { 3 }] }
show("compute_if_absent, a stored nil") { map[:nil] = nil; [map.compute_if_absent(:nil) { 9 }, map.key?(:nil)] }
show("compute_if_present") { [map.compute_if_present(:a) { |v| v + 1 }, map.compute_if_present(:z) { 1 }, map[:a]] }
show("compute_if_present to nil") { [map.compute_if_present(:c) { nil }, map.key?(:c)] }
show("merge_pair") { [map.merge_pair(:m, 1) { |v| v + 10 }, map.merge_pair(:m, 1) { |v| v + 10 }] }
show("replace_pair") { [map.replace_pair(:m, 1, 2), map.replace_pair(:m, 11, 2), map[:m]] }
show("replace_if_exists") { [map.replace_if_exists(:m, 3), map.replace_if_exists(:z, 3), map[:m]] }
show("delete") { [map.delete(:m), map.delete(:m), map.key?(:m)] }
show("delete_pair") { [map.delete_pair(:a, 9), map.delete_pair(:a, 2), map.key?(:a)] }
show("put_if_absent") { [map.put_if_absent(:p, 1), map.put_if_absent(:p, 2), map[:p]] }
show("fetch") { [map.fetch(:p), map.fetch(:q, 5), map.fetch(:q) { |k| k }] }
show("fetch, absent") { map.fetch(:q) }
show("fetch_or_store") { [map.fetch_or_store(:q) { |k| k.to_s }, map.fetch_or_store(:q, 1)] }
show("keys, values, value?, key") { [map.keys, map.values, map.value?("q"), map.key("q")] }
show("each_pair, storing in the block") { seen = []; map.each_pair { |k, v| seen << [k, v]; map[[k]] = v }; [seen, map.size] }
show("a break out of a block leaves the map usable") { [map.each_pair { |k, _| break k }, map.compute_if_absent(:brk) { break :out }, map.key?(:brk), map[:p]] }
show("dup is apart") { copy = map.dup; copy[:only] = 1; [map.key?(:only), copy.size - map.size] }
show("Marshal") { Marshal.load(Marshal.dump(map)).then { |m| [m.class, m[:p], m.size == map.size] } }
show("Marshal with a default block") { Marshal.dump(Concurrent::Map.new { 1 }) }
show("clear") { [map.clear.equal?(map), map.size] }
show("freeze") { map.freeze }
show("options") { Concurrent::Map.new(initial_capacity: -1) }

puts "== threads"
map = Concurrent::Map.new { |m, k| m.compute_if_absent(k) { [] } }
8.times.map { |t| Thread.new { 200.times { |i| map.compute(:n) { |v| (v || 0) + 1 }; map[i % 20]; map[[t, i]] } } }.each(&:join)
show("no update lost") { [map[:n], map.size] }
runs = Queue.new
map = Concurrent::Map.new { |m, k| m.compute_if_absent(k) { runs << k; sleep 0.01; Object.new } }
answers = 8.times.map { Thread.new { map[:one] } }.map(&:value)
show("a default block's compute_if_absent runs once") { [runs.size, answers.uniq.size] }

puts "== Concurrent::Set"
# While `held` runs with a block another thread is in, `add` waits.
def order
  set = Concurrent::Set.new([1, 2, 3])
  inside, log = Queue.new, Queue.new
  first = Thread.new { yield set, -> { inside << 1; sleep 0.05; log << :block } }
  inside.pop
  second = Thread.new { set.add(9); log << :added }
  [first, second].each(&:join)
  [Array.new(log.size) { log.pop }, set.to_a]
end
show("each holds the set") { order { |set, step| set.each { |x| step.call if x == 1 } } }
show("select! holds the set") { order { |set, step| set.select! { |x| step.call if x == 1; true } } }
show("a method in a method's block") { s = Concurrent::Set.new([1, 2]); s.each { |x| s.include?(x) }.size }
set = Concurrent::Set.new([3, 1])
show("operators") { [(set | [2]).to_a, (set & [1]).to_a, (set - [1]).to_a, set == Set[1, 3], set.subset?(Set[1, 2, 3])] }
show("classes") { [set.class, (set | [2]).class, set.dup.class, set.is_a?(Set)] }
show("add?, delete?, merge") { [set.add?(1), set.add?(2).equal?(set), set.delete?(9), set.merge([5, 6]).size] }
show("dup is apart") { copy = set.dup; copy << 100; [set.include?(100), copy.include?(100)] }
8.times.map { |t| Thread.new { 200.times { |i| set.add([t, i]) } } }.each(&:join)
show("no add lost") { set.size }

puts "== thread and fiber locals"
local = Concurrent::ThreadLocalVar.new(1)
show("thread local") { local.value = 2; [local.value, Thread.new { local.value }.value, Fiber.new { local.value }.resume] }
show("bind") { [local.bind(5) { local.value }, local.value] }
show("nil is a value") { local.value = nil; local.value }
show("a default block") { Concurrent::ThreadLocalVar.new { [] }.then { |v| [v.value, v.value.equal?(v.value)] } }
local = Concurrent::FiberLocalVar.new(1)
show("fiber local") { local.value = 2; [local.value, Fiber.new { local.value }.resume] }
# Variables that die while a thread stores its first local, which takes the
# lock of the table their finalizers clean up: none may be lost.
table = Concurrent::ThreadLocalVar.const_get(:LOCALS)
arrays = table.instance_variable_get(:@all_arrays)
def arrays.[]=(key, value)
  GC.start
  super
end
def drop = (20.times { Concurrent::ThreadLocalVar.new(1) }; nil)
kept = Concurrent::ThreadLocalVar.new(0)
10.times { drop; Thread.new { kept.value = 1 }.join }
GC.start
drop
show("slots are used again") { table.instance_variable_get(:@next) < 150 }
