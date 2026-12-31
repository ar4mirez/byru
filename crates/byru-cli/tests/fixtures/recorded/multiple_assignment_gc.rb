# The same with a collection at every allocation: what a multiple assignment
# holds between the Array and its targets has to be kept (#131).

class Pair
  def initialize(n) = @n = n
  def to_ary = ["#{@n}a", ["#{@n}b", "#{@n}c"], "#{@n}d"]
end

class Sink
  attr_reader :all
  def initialize = @all = []
  def v=(v)
    # Makes garbage between two of the writes.
    20.times { |i| "#{v}#{i}" }
    @all << v
  end
end

def fresh(n) = Array.new(n) { |i| "s#{i}" }

class Odd < Array; end

# An Array whose class is not Array itself: a subclass's, and one with a
# singleton class.
def odd(n) = Odd.new(fresh(n))
def single(n) = fresh(n).tap { |array| def array.mine = 1 }

def bracketed((a, *b), c) = [a, b, c, "x" + "y"]
def both_sides((a, *b, c), d) = [a, b, c, d]

GC.stress = true
out = []
3.times do |n|
  a, b, c = fresh(3)
  out << [a, b, c]
  a, *b, c = fresh(5)
  out << [a, b, c]
  *a, b = fresh(2 + n)
  out << [a, b]
  a, (b, *c), d = Pair.new(n)
  out << [a, b, c, d]
  s = Sink.new
  s.v, (s.v, *s.v), s.v = Pair.new(n)
  out << s.all
  @i, $g = fresh(2)
  out << [@i, $g]
  out << bracketed(fresh(3), "z#{n}")
  [[fresh(2), "m"]].each { |(x, y), z| out << [x, y, z] }
  for x, *y in [fresh(3)]
    out << [x, y]
  end
  [:odd, :single].each do |kind|
    a, *b, c = send(kind, 4)
    out << [kind, a, b, c]
    a, (b, *c, d), e = ["l", send(kind, 4), "r"]
    out << [kind, a, b, c, d, e]
    out << [kind, *both_sides(send(kind, 4), "z#{n}")]
    for x, *y, z in [send(kind, 4)]
      out << [kind, x, y, z]
    end
  end
  x = (a, b = fresh(2))
  out << x << a << b
  a, b = "o#{n}"
  out << [a, b]
end
GC.stress = false
out.each { |line| p line }
