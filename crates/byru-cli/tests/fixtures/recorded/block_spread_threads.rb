# Blocks that take one Array apart while another thread changes it, and in
# Ractors, fibers and threads of their own.

pair = [1, 1]
done = false
writer = Thread.new { i = 0; until done; i += 1; pair.replace([i, i]); pair.clear if i % 7 == 0; pair.push(i, i) if pair.empty?; end }
odd = 0
20_000.times { [pair].each { |a, b| odd += 1 unless a == b }; proc { |a, *b| odd += 1 unless b.empty? || b == [a] }.call(pair) }
done = true
writer.join
p odd

work = Ractor.new do
  add = proc { |a, b| a + b }
  rest = proc { |a, *b| [a, b] }
  got = [[1, 2], [3, 4]].map { |a, b| b - a }
  [got, {a: 1, b: 2}.map { |k, v| [v, k] }, add.call([5, 6]), rest.call([7, 8, 9]), [[1, [2, 3]]].map { |a, (b, c)| a + b + c }]
end
p work.value

shared = Ractor.make_shareable([[1, 2].freeze, [3, 4].freeze])
p Ractor.new(shared) { |given| given.each_with_index.map { |(a, b), i| [a, b, i] } }.value
p Ractor.new([1, 2]) { |a, b| [a, b] }.value
p Ractor.new([1, 2], 3) { |a, b| [a, b] }.value
p Ractor.new([1, 2]) { |a, *b| [a, b] }.value
body = Ractor.shareable_proc { |a, b| [b, a] }
p Ractor.new(body) { |f| [f.call([1, 2]), f.call(3, 4), [[5, 6]].map(&f)] }.value

p 4.times.map { |n| Thread.new { (1..50).map { |i| [[i, n]].each { |a, b| Thread.pass; break a * b } }.sum } }.map(&:value)
lanes = 3.times.map { |n| Fiber.new { [[n, 1], [n, 2]].each { |a, b| Fiber.yield a * b }; [[n, 1]].map { |a, *b| Fiber.yield(b); a } } }
p 4.times.map { lanes.map(&:resume) }
