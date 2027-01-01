# Ranges that cross into large Integers while every allocation collects.
GC.stress = true
big = 2**62
a = []
(big - 2..big + 2).each { |x| a << x }
(big - 2...big + 2).reverse_each { |x| a << x }
(-big - 2..-big + 1).each { |x| a << x }
(2**70..).each { |x| a << x; break if a.size > 16 }
b = (2**64..2**64 + 3).to_a
c = [(big..big + 3).sum, (2**64...2**64 + 3).sum(2**65), (2**64..2**66).sum]
d = (1..4).map { |x| "#{x}" }
e = (big - 1..big + 1).each
f = [e.next, e.next, e.next]
g = [(big..big + 3).include?(big + 1), (1..3.5).to_a]
GC.stress = false
p a, b, c, d, f, g
