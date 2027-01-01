# The same while every allocation collects: answers and elements nothing else holds.
GC.stress = true
got = [Array.new(8) { |i| 2**70 + i }.sum, Array.new(8) { |i| 1e200 * i }.sum, Array.new(8) { |i| -0.0 }.inject(:+),
       Array.new(8) { |i| 2**70 * i }.inject(:+), Array.new(8) { |i| 2**62 - i }.inject(1e100, :+),
       Array.new(8) { |i| 2**70 + i }.sum { |x| x + 1 }, Array.new(8) { |i| i }.sum(1e100) { |x| 1e100 * x },
       Array.new(8) { |i| i.odd? ? Rational(2**70, i) : 2**70 }.sum(1e100), [2**70, 1e100, 2**70, Complex(2**70, 1), 2**70].sum,
       (1..8).sum { |x| 2**70 * x }, (1..8).sum(1e100) { |x| -1e100 * x }, ["a" * 30, "b" * 30].sum(""), [2**70, 3r, [1]].each_entry.sum { |x| x == [1] ? 2**71 : x },
       [2**70, 2**71, 0.5r, 2**72].inject(:+), (begin; [2**70, 1e100, nil].sum; rescue => e; e.message; end)]
GC.stress = false
p(*got)
