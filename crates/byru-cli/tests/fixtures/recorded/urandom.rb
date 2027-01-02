# `Random.urandom`: what it answers and refuses. The bytes themselves are never
# printed, only what is true of any.

def shown(value)
  case value
  when String, Symbol, Numeric, nil, true, false then value.inspect
  else value.class.to_s
  end
end

def ask(*args)
  bytes = Random.urandom(*args)
  puts "#{args.map { |arg| shown(arg) }.join(", ")}: #{bytes.class} #{bytes.encoding} #{bytes.bytesize} frozen=#{bytes.frozen?}"
rescue Exception => error
  puts "#{args.map { |arg| shown(arg) }.join(", ")}: #{error.class}: #{error.message}"
end

[0, 1, 255, 256, 257, 4096, 65_537, 1_000_000, 3_000_000].each { |size| ask(size) }

puts "-- arguments"
[3.9, -0.5, 3r, "3", nil, true, false, :size, [], {}, 2i].each { |size| ask(size) }
[-1, -2**31, -2**62, -2**63, -2**63 - 1, -2**64].each { |size| ask(size) }
[2**62 - 1, 2**62, 2**63 - 2, 2**63 - 1, 2**63, 2**64 - 1, 2**64, 2**80].each { |size| ask(size) }
[1e18, 1e19, 1e30, -1e18, -1e19, Float::NAN, Float::INFINITY, -Float::INFINITY].each { |size| ask(size) }
ask
ask(1, 2)

class Converts
  def initialize(answer) = @answer = answer
  def to_int = @answer.respond_to?(:call) ? @answer.call : @answer
end
ask(Converts.new(5))
ask(Converts.new(-5))
ask(Converts.new(2**64))
ask(Converts.new(-> { raise "from to_int" }))

puts "-- each answer is its own"
a = Random.urandom(32)
b = Random.urandom(32)
p a.equal?(b), a == b
p Random.urandom(0).equal?(Random.urandom(0))
a << "more"
p a.bytesize, a.encoding, b.bytesize
a.clear
p a.encoding, Random.urandom(32).bytesize
p Array.new(2_000) { Random.urandom(16) }.uniq.size

puts "-- every byte is written"
# A place is zero in all of 40 answers once in 2**320.
[1, 16, 255, 256, 257, 5_000].each do |size|
  seen = Array.new(size, 0)
  40.times { Random.urandom(size).each_byte.with_index { |byte, at| seen[at] |= byte } }
  p [size, seen.count(0)]
end
long = Random.urandom(3_000_000)
p long.bytes.each_slice(4096).count { |page| page.sum == 0 }
p long.byteslice(0, 1_000_000) == long.byteslice(1_000_000, 1_000_000)
p long.bytes.tally.size

puts "-- by other names"
class Other < Random; end
p Other.urandom(7).bytesize, Random.method(:urandom).arity, Random.respond_to?(:urandom)
p Random.new_seed.class, Random.new_seed == Random.new_seed, Random.new.seed == Random.new.seed
require "securerandom"
p SecureRandom.hex.size, SecureRandom.hex(3).size, SecureRandom.bytes(9).encoding, SecureRandom.uuid.size
p SecureRandom.hex == SecureRandom.hex, SecureRandom.random_number(5).between?(0, 4)
