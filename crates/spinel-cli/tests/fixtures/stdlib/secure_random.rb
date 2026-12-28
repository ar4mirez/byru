# `SecureRandom`'s numbers: the kind, range and spread of each form, and that
# they come from its own bytes and not from the generator `srand` seeds.
require "securerandom"

draw = ->(*args, times: 60) { Array.new(times) { SecureRandom.random_number(*args) } }
p draw.().all? { |x| Float === x && x >= 0 && x < 1 }, draw.(2.5).all? { |x| x >= 0 && x < 2.5 }
p draw.(6, times: 600).tally.sort.map { |value, count| [value, count.between?(40, 160)] }
p draw.(-1..1).uniq.sort, draw.(1...3).uniq.sort, draw.(1.5..2.5).minmax.map(&:round)
p draw.(2**70).then { |all| [all.min >= 0, all.max < 2**70, all.max > 2**67, all.uniq.size] }
p draw.(times: 300).sum.between?(100, 200), SecureRandom.random_number(0).class, SecureRandom.rand.class, SecureRandom.rand(3..3)
p SecureRandom.alphanumeric(40).match?(/\A[A-Za-z0-9]{40}\z/), [1, 2, 3].shuffle(random: SecureRandom).sort

seeded = Array.new(2) { srand(5); [SecureRandom.random_number(2**64), SecureRandom.rand, rand(2**64)] }
p seeded[0][0] == seeded[1][0], seeded[0][1] == seeded[1][1], seeded[0][2] == seeded[1][2]

asked = []
SecureRandom.singleton_class.prepend(Module.new { define_method(:bytes) { |n| asked << n; super(n) } })
SecureRandom.random_number(16); SecureRandom.rand; SecureRandom.rand(2**64 + 1)
p asked.first(2), asked.drop(2).uniq
[["x"], [1..], [Float::NAN], [1, 2]].each { |args| SecureRandom.random_number(*args) rescue puts "#{$!.class}: #{$!.message}" }
