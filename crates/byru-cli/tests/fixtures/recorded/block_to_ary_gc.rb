# What a block's frame holds while its argument is asked for `to_ary` is all
# that keeps some of it alive: a collection at every allocation finds the rest.

class Fresh
  def initialize(n) = @n = n
  def to_ary = ["a#{@n}", "b#{@n}", ["c#{@n}"], "d#{@n}"].map(&:dup)
end
class Whole
  def initialize(n) = @n = n
  def to_ary = ("x" * 50; nil)
  def to_s = "whole#{@n}"
end
def one(object) = yield(object)
def with(object, &block) = proc { |a, b, &c| [a, b, c.call] }.call(object, &block)

GC.stress = true
p one(Fresh.new(1)) { |a, b| [a, b] }
p one(Fresh.new(2)) { |a, *b| [a, b] }
p one(Fresh.new(3)) { |a, (b, c), (d, e), k: "k#{a}", **o| [a, b, c, d, e, k, o] }
p one(Fresh.new(4)) { |a, b = "no", *c, d| -> { [a, b, c, d] } }.call
p one(Whole.new(5)) { |a, b| [a.to_s, b] }
p one(Whole.new(6)) { |a, *b| [a.to_s, b] }
p with(Fresh.new(7)) { "block#{7}" }
p [Fresh.new(8), Whole.new(9)].map { |a, b| [a.to_s, b] }
p Fiber.new { |a, b| [a, Fiber.yield(b), b] }.then { |f| [f.resume(Fresh.new(10)), f.resume("back#{10}")] }
p Fiber.new { |a, b| [a, b] }.resume(Class.new { def to_ary = [Fiber.yield("asked"), "z#{1}"] }.new)
fiber = Fiber.new { |a, b| [a, b] }
p fiber.resume(Class.new { def to_ary = [Fiber.yield("asked"), "z#{1}"] }.new), fiber.resume("on#{1}")
p Thread.new(Fresh.new(11)) { |a, b| [a, b] }.value
p (one(Class.new { def to_ary = raise("e#{12}") }.new) { |a, b| } rescue $!.message)
p 5.instance_exec(Fresh.new(13)) { |a, b| [self, a, b] }
GC.stress = false
