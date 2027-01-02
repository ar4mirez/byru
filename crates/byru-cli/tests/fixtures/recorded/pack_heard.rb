# The program's own code while `pack` runs: what it is asked for, when, and
# what becomes of an Array, a buffer or a format it changes.
def try(label)
  value = begin
    yield.inspect
  rescue StandardError => error
    "#{error.class}: #{error.message}"
  end
  puts "#{label} => #{value}"
end

class Told
  def initialize(name, answer, &also) = (@name, @answer, @also = name, answer, also)
  def heard(by) = (puts "  #{@name}.#{by}"; @also&.call; @answer)
  def to_int = heard(:to_int)
  def to_str = heard(:to_str)
  def to_s = heard(:to_s)
  def inspect = "told"
end
class Number < Numeric
  def initialize(float, &also) = (@float, @also = float, also)
  def to_f = (puts "  to_f"; @also&.call; @float)
end
class Missing
  def respond_to_missing?(name, all) = (puts "  #{name}? #{all}"; %i[to_int to_str].include?(name))
  def method_missing(name, *) = (puts "  missing #{name}"; name == :to_int ? 7 : "seven")
end

try("order") { [Told.new(:a, 1), 2, Told.new(:b, "x"), Number.new(1.5), Told.new(:c, 3)].pack("CCa2gC") }
try("star") { [1, Told.new(:a, 2), 3, Told.new(:b, 2**70), 5].pack("n*") }
try("before an unknown directive") { [Told.new(:a, 1)].pack("C?") }
try("before too few") { [Told.new(:a, 1)].pack("C2") }
try("every directive") { %w[c S> q_ N U w].map { |format| [Told.new(:a, 300)].pack(format) } }
try("every text") { %w[a5 A5 Z* B* b3 H* h3 m m0 u].map { |format| [Told.new(:a, "0101")].pack(format) } }
try("M") { [Told.new(:a, "q=")].pack("M") }
try("M answered by no String") { [Told.new(:a, 3)].pack("M").sub(/0x\h+/, "") }
try("missing") { [Missing.new, Missing.new].pack("Ca*") }
try("refused") { [Told.new(:a, "1")].pack("a") + [Told.new(:a, 1)].pack("a") }
try("a raise") { [1, Told.new(:a, 1) { raise "no" }].pack("CC") }
try("numeric") { [Number.new(0.5), Number.new(-2.0)].pack("eG") }
try("break") { [1].each { |_| [Told.new(:a, 1) { break :broken }].pack("C") } }
p(catch(:out) { [1, Told.new(:a, 1) { throw :out, :thrown }].pack("CC") })

# What is in the buffer when an element is asked.
buffer = +"q"
try("seen") { [1, Told.new(:a, 2) { p buffer }, 3, Told.new(:b, 4) { p buffer }, "z"].pack("CCNxCa", buffer: buffer) }
buffer = +"q"
try("left") { [1, Told.new(:a, 2) { raise "no" }].pack("CC", buffer: buffer) }
p buffer
buffer = +"q"
try("moved back") { [Told.new(:a, 2) { p buffer }].pack("x2X3C", buffer: buffer) }
buffer = +"abcdef"
try("cleared") { [1, Told.new(:a, 2) { buffer.clear }, 3].pack("CCC", buffer: buffer) }
buffer = +"abcdef"
try("grown") { [1, Told.new(:a, 2) { buffer << "more" * 20 }, 3].pack("CCX2C", buffer: buffer) }
buffer = +"abcdef"
try("cleared and moved") { [1, Told.new(:a, 2) { buffer.clear }].pack("CCX2", buffer: buffer) }
p buffer
buffer = +"abcdef"
try("frozen") { [1, Told.new(:a, 2) { buffer.freeze }, 3].pack("CCC", buffer: buffer) }
p buffer
buffer = +"abcdef"
try("packed in turn") { [1, Told.new(:a, 2) { [9, 9].pack("CC", buffer: buffer) }, 3].pack("CCC", buffer: buffer) }

# The Array.
values = [1, Told.new(:a, 2) { values.clear }, 3]
try("array cleared") { values.pack("C*") }
values = [1, Told.new(:a, 2) { values << 4 << 5 }, 3]
try("array grown, star") { values.pack("C*") }
values = [1, Told.new(:a, 2) { values << 4 << 5 }, 3]
try("array grown") { values.pack("C3C2") }
values = [1, Told.new(:a, 2) { values[2] = "text"; values[1] = nil }, 3]
try("array changed") { values.pack("CCa*") }
values = [Told.new(:a, 2) { values.replace([0, "z"] * 50) }, 3]
try("array replaced") { values.pack("Ca3C") }

# The format.
format = +"CCC"
try("format replaced by one as long") { [1, Told.new(:a, 2) { format.replace("CCa") }, "z"].pack(format) }
format = +"CCC"
try("format grown") { [1, Told.new(:a, 2) { format << "C" }, 3].pack(format) }
format = +"CCC"
try("format cut") { [1, Told.new(:a, 2) { format.clear }, 3].pack(format) }
format = +"C*"
try("format cut after its last") { [1, Told.new(:a, 2) { format << "C" }].pack(format) }

# The arguments.
try("format") { [1].pack(Told.new(:format, "C")) }
try("format of unpack") { "abc".unpack(Told.new(:format, "C*")) }
try("format and offset") { "abc".unpack(Told.new(:format, "C*"), offset: Told.new(:offset, 1)) }
try("format and offset of unpack1") { "abc".unpack1(Told.new(:format, "C*"), offset: Told.new(:offset, 1)) }
try("buffer") { [1].pack(Told.new(:format, "C"), buffer: Told.new(:buffer, "b")) rescue puts $!.class }

# A block is given what there is before an error.
seen = []
try("yielded") { "abcd".unpack("aaX9a") { seen << _1 } }
p seen
try("breaking off") { "abcd".unpack("C*") { |n| break n if n > 97 } }
p "abcd".unpack("C2") { |n| n }
try("raising") { "abcd".unpack("C*") { raise "no" } }
