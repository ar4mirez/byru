# The same in a Ractor other than the main one, whose class tables are shared.

class Pair
  def initialize(*items) = @items = items
  def to_ary = @items
end
class Missing
  def respond_to_missing?(name, all) = name == :to_ary
  def method_missing(name) = [name, 2]
end
class Raises
  def to_ary = raise("from to_ary")
end
def one(object) = yield(object)

p Ractor.new { one(Pair.new(1, 2)) { |a, b| [a, b] } }.value
p Ractor.new { [Pair.new(1, 2)].map { |a, *b| [a, b] } }.value
p Ractor.new { one(Missing.new) { |a, b| [a, b] } }.value
p Ractor.new(Pair.new(1, 2)) { |a, b| [a, b] }.value.then { |a, b| [a, b] }
p Ractor.new { one(Raises.new) { |a, b| } rescue $!.message }.value
p Ractor.new { one(Object.new) { |a, b| [a.class, b] } }.value
p 3.times.map { |i| Ractor.new(i) { |n| 100.times.sum { one(Pair.new(n, 1)) { |a, b| a + b } } } }.map(&:value)
