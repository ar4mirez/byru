# The same while every allocation collects: elements nothing else holds.
GC.stress = true
got = [Array.new(12) { |i| "s#{i * 7 % 12}" }.sort, Array.new(12) { |i| 2**70 + i * 7 % 12 }.min(3),
       Array.new(12) { |i| 1e200 * (i * 7 % 12) }.sort, Array.new(12) { |i| 1e200 * (i * 7 % 12) }.max,
       Array.new(8) { |i| "s#{i * 3 % 8}" }.sort_by { |s| [s.size, s + "x"] }, Array.new(8) { |i| [i % 3, "s#{i}"] }.minmax,
       Array.new(8) { |i| "s#{i * 3 % 8}".to_sym }.sort!, Array.new(8) { |i| "s#{i * 3 % 8}" }.max(2),
       [2**70, 1.5] <=> [2**70, 2.5], Array.new(5) { |i| [[i]] }.max]
GC.stress = false
p(*got)
