# sum, inject and reduce with an operator's name, of Arrays of numbers, which
# the engine adds up itself: Integers exactly, Floats with compensation in sum
# and without in inject, each Float printed to the last bit.
NAN = Float::NAN
INF = Float::INFINITY
BIG = 2**70

def bits(got)
  case got
  when Float then got.nan? ? "NaN" : "#{got} #{[got].pack("G").unpack1("H*")}"
  when Complex then "Complex(#{bits(got.real)}, #{bits(got.imaginary)})"
  else got.inspect
  end
end

def try(name)
  got = begin
    bits(yield)
  rescue => e
    "#{e.class}: #{e.message}"
  end
  puts "  #{name}: #{got}"
end

LISTS = {
  "none" => [],
  "one Integer" => [7],
  "one Float" => [0.1],
  "one large Integer" => [BIG],
  "one -0.0" => [-0.0],
  "one nil" => [nil],
  "Integers" => [3, -1, 4, 1, -5, 9, 2, 6],
  "Floats" => [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7],
  "Floats that cancel" => [3.0, 1e16, 1.3, -1e16, 1.7],
  "3, 5.0, 2.5" => [2.78, 5.0, 2.5, 4.44, 3.89, 3.89, 4.44, 7.78, 5.0, 2.78, 5.0, 2.5],
  "Integers, then Floats" => [1, 2, 0.1, 0.2],
  "Floats, then Integers" => [0.1, 0.2, 1, 2],
  "Integers between Floats" => [0.1, 1, 0.2, 10**17, 0.3, -10**17],
  "past the fixnums and back" => [2**62 - 1, 1, 5, -2**62, -3],
  "below the fixnums and back" => [-2**62, -1, 2**62, 1],
  "past a word" => [2**62 - 1] * 5 + [-(2**62)] * 5,
  "large Integers" => [BIG, 1, -BIG, BIG, 2**130],
  "large Integers that cancel" => [BIG, -BIG],
  "large Integers and Floats" => [BIG, 0.5, BIG + 1, -2**90, 1e25],
  "an exact total, rounded once" => [2**53, 1, 1, 0.0],
  "more than a Float holds" => [1, 2.5, 2**2000],
  "more than a Float holds, first" => [2**2000, 2.5],
  "overflow" => [1e308, 1e308],
  "overflow and back" => [1e308, 1e308, -1e308],
  "infinity" => [1.5, INF, 2.5, 3],
  "both infinities" => [1.5, INF, 2.5, -INF, 7.5],
  "-infinity twice" => [-INF, 1.0, -INF],
  "NaN" => [1.5, NAN, 2.5, INF],
  "-0.0 twice" => [-0.0, -0.0],
  "0 and -0.0" => [0, -0.0],
  "tiny" => [5e-324, 5e-324, 1.0, -1.0],
  "Rationals" => [1/2r, 1/3r, 1/6r],
  "Rationals and Integers" => [1, 1/2r, 2, 1/3r, BIG],
  "Rationals, then Floats" => [1/3r, 2, 0.1, 1/7r, 3, 0.2],
  "a Rational among Floats" => [0.1, 1/3r, 0.2],
  "Complex" => [1, 2, Complex(1, 2), 3, 0.5],
  "Complex after Floats" => [0.1, 0.2, 0.3, Complex(0, 1), 0.4, 0.5],
  "nil at the end" => [1, 2, 3, nil],
  "nil after Floats" => [1.5, 2, nil, 3],
  "a String" => [1, "two", 3],
  "a String after a Float" => [1.5, "two"],
  "an Array" => [1, [2], 3],
  "a Symbol after a large Integer" => [BIG, :a],
  "true" => [0.5, true],
  "Strings" => %w[a b c],
  "Arrays" => [[1], [2, 3]],
}
INITIALS = [5, 0.0, -0.0, 0.1, INF, BIG, 1/3r, Complex(1, 2), ""]

LISTS.each do |name, list|
  puts name
  try("sum") { list.sum }
  try("sum {}") { list.sum { |x| x } }
  try("each_entry.sum") { list.each_entry.sum }
  try("each_entry.sum {}") { list.each_entry.sum { |x| x } }
  INITIALS.each do |initial|
    shown = initial.inspect
    try("sum(#{shown})") { list.sum(initial) }
    try("each_entry.sum(#{shown})") { list.each_entry.sum(initial) }
    try("inject(#{shown}, :+)") { list.inject(initial, :+) }
  end
  [:+, :-, :*, :&, :|, :^, :/, "+"].each do |op|
    try("inject(#{op.inspect})") { list.inject(op) }
  end
  try("sum(0.1) {}") { list.sum(0.1) { |x| x } }
  try("reduce(2, :*)") { list.reduce(2, :*) }
  try("reduce(1.5, :-)") { list.reduce(1.5, :-) }
  try("reduce(#{BIG}, :|)") { list.reduce(BIG, :|) }
  try("each_entry.inject(:+)") { list.each_entry.inject(:+) }
end

puts "long"
ints = Array.new(5000) { |i| i * 7919 % 10_007 - 5000 }
floats = ints.map { |i| i / 7.0 }
large = ints.map { |i| BIG * i + 1 }
[ints, floats, large, ints.zip(floats).flatten, large.zip(floats).flatten].each do |list|
  try("sum") { list.sum }
  try("sum(0.1)") { list.sum(0.1) }
  try("sum {}") { list.sum { |x| x } }
  try("inject(:+)") { list.inject(:+) }
  try("with nil") { (list + [nil]).sum }
end
try("product") { (1..300).to_a.inject(:*) }
try("product of Floats") { (1..300).map(&:to_f).inject(:*) }
# More than one call of the engine's takes.
try("large powers") { Array.new(3000) { |i| 2**(7000 + i) }.sum.bit_length }
try("a large product") { Array.new(2500) { |i| 3**60 + i }.inject(:*) % 1_000_003 }
try("a large product, then nil") { (Array.new(2500) { |i| 3**60 + i } << nil).inject(:*) }

puts "others"
try("Range") { (1..10).sum }
try("Range {}") { (1..10).sum { |x| x / 10.0 } }
try("Range from a Float") { (1...5).sum(0.1) }
try("Hash") { { a: 0.1, b: 0.2, c: 0.3 }.sum { |_, v| v } }
try("Hash of pairs") { { a: 1 }.sum([]) }
try("Struct") { Struct.new(:a, :b, :c).new(0.1, 0.2, 0.3).sum }
try("lazy") { [0.1, 0.2, 0.3].lazy.map { |x| x }.sum }
try("frozen") { [0.1, 0.2, 0.3].freeze.sum }
try("several values") { Class.new { include Enumerable; def each = yield(1, 2) }.new.sum([]) }
