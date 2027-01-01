# The same in Ractors.
LIST = [5, 3, 9, 1, 7].freeze
got = 3.times.map do
  Ractor.new do
    [LIST.min_by { |x| -x }, LIST.minmax_by { |x| x % 5 }, LIST.max_by(2) { |x| x.to_s }, LIST.min(3), (1..9).max(2) { |a, b| a <=> b }]
  end
end
got.each { |r| p r.value }
