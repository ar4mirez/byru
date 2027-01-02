# Packing and unpacking while every allocation collects.
class Late
  def initialize(answer) = @answer = answer
  def to_int = (Array.new(3) { "x" * 30 }; @answer)
  def to_str = (Array.new(3) { "x" * 30 }; "text#{@answer}")
  def to_s = to_str
end
GC.stress = true
numbers = [1, 2**70, Late.new(3), 2**63, 1.5, Late.new(-4)]
packed = [numbers.pack("N*"), numbers.pack("q>*"), numbers.first(4).pack("w*"), ["a", Late.new(1), "b"].pack("a3m0M")]
buffer = +"start"
2.times { [Late.new(7), "z", Late.new(8)].pack("CZ*a*", buffer: buffer) }
words = ([2**64 - 1, 2**63, 5, 2**62] * 3).pack("Q*")
unpacked = [words.unpack("Q*"), words.unpack("q*"), words.unpack("a8H4b3A*"), words.unpack1("x24Q"), [1.1, 1e300].pack("G*").unpack("G4")]
lines = ["YWJj\n", "=41=\n", "#86)C\n"].zip(%w[m M u]).map { |text, letter| text.unpack(letter + "a") }
yielded = []
words.unpack("Q3a4") { yielded << _1 }
late = "abc".unpack(Late.new(1).to_str.replace("a*"), offset: Late.new(1))
class Format
  def initialize(format) = @format = format
  def to_str = @format.dup
end
formats = [["a", Late.new(2)].pack(Format.new("a3m0")), words.unpack(Format.new("Q2a*")), words.unpack1(Format.new("x24Q"))]
error = begin
  ["a", Late.new(1)].pack("aC?")
rescue ArgumentError => error
  error.message
end
GC.stress = false
p packed, buffer, unpacked, lines, yielded, late, formats, error
