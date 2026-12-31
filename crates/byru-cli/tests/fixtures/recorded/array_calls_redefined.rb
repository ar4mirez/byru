# What of a program's own methods the Array methods that answer where they are
# called ask, each replaced between two calls from the same site (#131).
def show(name)
  answer = begin
    yield
  rescue => error
    "#{error.class}: #{error.message}"
  end
  puts "#{name}: #{answer.inspect}"
end

class Item; def inspect = "I"; end

def round(turn)
  puts "-- #{turn}"
  a, b = "a", "b"
  show(:include) { [%w[a b].include?("c"), [Item.new].include?(Item.new)] }
  show(:same) { [a].include?(a) }
  show(:join) { [%w[a b].join("-"), [1, "a"].join("-")] }
  show(:flatten) { [["a", [:b]].flatten, [Item.new, [1]].flatten] }
  show(:union) { %w[a b] | %w[b c] }
  show(:uniq) { [["a", "b"].uniq!, [Item.new, Item.new].uniq!] }
  show(:push) { x = []; x << 1; x.push(2); x }
  show(:walk) { [1, 2].map { |x| x + 1 } }
end

round(:plain)

class Object
  alias plain_eq ==
  def ==(other) = Item === self ? true : plain_eq(other)
end
round("Object#==")

class Item
  def eql?(other) = true
  def hash = 7
end
round("Item#eql?")

class Item
  def to_ary = ["item"]
end
round("Item#to_ary")

class String
  alias plain_eq ==
  def ==(other) = ($asked = true)
end
round("String#==")
class String
  alias == plain_eq
end
round("String#== back")

class Integer
  def to_s(*) = "int"
end
class Symbol
  def to_ary = ["from symbol"]
end
round("Integer#to_s, Symbol#to_ary")
class Symbol
  undef_method :to_ary
end

module Counted
  def include?(*) = [:counted, super]
  def join(*) = "(#{super})"
end
Array.prepend(Counted)
round("a prepended module")

class Array
  def flatten(*) = :mine
  def |(other) = :mine
  def uniq!(*) = :mine
  def <<(other) = push(other, other)
end
round("Array's own")
