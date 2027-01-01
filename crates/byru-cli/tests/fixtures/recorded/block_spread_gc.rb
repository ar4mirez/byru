# Blocks that take one Array apart while every allocation collects: what is
# bound is held by the block's locals alone once the Array has gone.

def one(object) = yield(object)
def fresh(n) = Array.new(n) { |i| "v#{i}" }
def pairs(n) = Array.new(n) { |i| ["k#{i}", "v#{i}"] }

class Sub < Array; end
def own(n) = fresh(n).tap { |a| def a.mine = 1 }

def round(n)
  out = []
  out << one(fresh(n)) { |a, b| x = "#{a}-#{b}"; [a, b, x] }
  out << one(fresh(n)) { |a,| x = "x" * 3; [a, x] }
  out << one(fresh(n)) { |a, b, c, d| ["y".dup, a, b, c, d] }
  out << one(fresh(n)) { |a, *b| ["y".dup, a, b] }
  out << one(fresh(n)) { |*a| ["y".dup, a] }
  out << one(fresh(n)) { |a, b = "d".dup, *c| ["y".dup, a, b, c] }
  out << one([fresh(n), "z".dup]) { |(a, b), c| ["y".dup, a, b, c] }
  out << one([fresh(n), "z".dup]) { |(a, *b), c, *d| ["y".dup, a, b, c, d] }
  out << one(Sub.new(fresh(n))) { |a, b| ["y".dup, a, b] }
  out << one(Sub.new(fresh(n))) { |a, *b| ["y".dup, a, b] }
  out << one(own(n)) { |a, *b| ["y".dup, a, b] }
  out << one(fresh(n)) { |a, *b| -> { ["y".dup, a, b] } }.call
  held = "h".dup
  # The `Proc` is on the stack alone while it is called.
  out << proc { |a, b| ["y".dup, a, b, held, self.class] }.call(fresh(n))
  out << proc { |a, *b| ["y".dup, a, b, held, self.class] }.call(fresh(n))
  out << proc { |(a, b), c| ["y".dup, a, b, c, held] }.call(fresh(n), "z".dup)
  out << lambda { |a, *b| ["y".dup, a, b, held] }.call(fresh(n), "z".dup, "w".dup)
  out << lambda { |a, b = "d".dup| ["y".dup, a, b, held] }.(fresh(n))
  out << "s#{n}".instance_eval { proc { |a, *b| ["y".dup, self, a, b] } }.call(fresh(n))
  list = pairs(3)
  list.each { |k, v| list.clear; fresh(4); out << [k, v] }
  list = pairs(3)
  list.each { |k, *v| list.clear; fresh(4); out << [k, v] }
  out << pairs(3).to_h.map { |k, v| k + v } << pairs(2).each_with_index.map { |(k, v), i| [k + v, i] }
  out << pairs(2).to_h.each_with_object([]) { |(k, v), all| all << k + v }
  out
end

plain = [0, 1, 2, 3, 5].map { |n| round(n) }
GC.stress = true
stressed = [0, 1, 2, 3, 5].map { |n| round(n) }
GC.stress = false
puts stressed.map { |each| each.map(&:inspect) }
p stressed == plain

# A collection in the splat's own Array runs the finalizers it finds.
ran = 0
done = proc { ran += 1 }
2000.times { |i| o = Object.new; ObjectSpace.define_finalizer(o, done); one([i, o]) { |a, *b| b.size } }
GC.start
p ran > 1000
