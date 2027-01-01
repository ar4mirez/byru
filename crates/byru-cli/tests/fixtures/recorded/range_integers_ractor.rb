# A Range shared between Ractors, and one made in each.
RANGE = (1..1000)
got = 3.times.map do
  Ractor.new do
    own = (2**62 - 2..2**62 + 2)
    [RANGE.sum, RANGE.sum { |x| x }, RANGE.to_a.size, RANGE.include?(7), own.to_a.size, own.sum]
  end
end
got.each { |r| p r.value }
p Ractor.shareable?(RANGE)
