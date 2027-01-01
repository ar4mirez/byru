# Keys and items made by the block alone, while every allocation collects.
class Fresh
  include Enumerable
  def initialize(n) = @n = n
  def each = @n.times { |i| yield("item#{(i * 7) % @n}") }
end
f = Fresh.new(13)
GC.stress = true
got = [f.min_by { |x| x + "k" }, f.max_by { |x| [x] }, f.minmax_by { |x| x.size.to_s + x }, f.min_by(3) { |x| x + "k" },
       f.max_by(2) { |x| [x.size, x] }, f.min(2), f.max(3) { |a, b| a.dup <=> b.dup }, f.minmax { |a, b| a.dup <=> b.dup },
       f.to_a.max(2), f.to_a.min(20) { |a, b| a <=> b }.size, f.min_by(1) { |x| x.size + 2.0**70 }]
GC.stress = false
p(*got)
