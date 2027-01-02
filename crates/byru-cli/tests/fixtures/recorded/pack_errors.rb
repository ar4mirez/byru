# What `pack` and `unpack` refuse, which of two errors comes first, and what a
# buffer holds after one.
def try(label)
  value = begin
    yield.inspect
  rescue StandardError, NoMemoryError => error
    "#{error.class}: #{error.message}"
  end
  puts "#{label} => #{value}"
end

def pack(values, format)
  try("#{values.inspect[0, 40]} #{format.inspect}") { values.pack(format) }
  buffer = +"q"
  try("  with a buffer") { values.pack(format, buffer: buffer) }
  p buffer
end

[[], [1], [1, nil], [1, 2, "a"]].each do |values|
  ["C2", "C3", "C*?", "C?", "?C", "C<", "C2<", "CCn_", "C s<>", "Cs<<", "C9223372036854775808", "?9223372036854775808", "C%", "CU", "CX3", "x2X4", "C@3a", "\u00e9", "C\xff", "\x01", "C\0?", "C?\"\\\#{}\t", "-", "C-1", "CC*C"].each { pack(values, _1) }
end
[nil, "a", :a, true, false, [1], Object].each do |value|
  %w[C q U w d f g].each { |format| try("#{value.inspect} #{format}") { [value].pack(format) } }
end
[1, :a, true, [1], 1.5, Object, nil].each do |value|
  %w[a A Z3 B b* H h m u m0].each { |format| try("#{value.inspect} #{format}") { [value].pack(format) } }
end
class Real < Numeric
  def initialize(answer) = @answer = answer
  def to_f = @answer == :self ? self : @answer
  def inspect = "real #{@answer.inspect}"
end
class Hidden < Real
  private :to_f
end
[Real, Hidden].each do |kind|
  [:self, "1", 1, 2**70, nil, 1.5].each do |answer|
    %w[d E G d2].each { |format| try("#{kind} #{answer.inspect} #{format}") { [kind.new(answer), 2].pack(format) } }
    buffer = +"q"
    try("  with a buffer") { [2, kind.new(answer)].pack("g*", buffer: buffer) }
    p buffer
  end
end
class Open
  def to_f = 1.5
end
class Closed
  private def to_f = 1.5
end
[Open.new, Closed.new, Time.at(1), Class.new(String) { def self.to_s = "Text" }.new("1"), BasicObject.new, 2**70, 3r/2, Complex(1, 2)].each do |value|
  %w[d E G f e g].each { |format| try("float #{format}") { [value].pack(format) } }
end
[Float::NAN, Float::INFINITY, -Float::INFINITY].each { |value| %w[C Q U w].each { |format| try("#{value} #{format}") { [value].pack(format) } } }

["C2?", "?", "C<", "s<>", "C9223372036854775808", "C%", "x9", "X", "@9", "CX2", "a\u00e9", "\xff", "-", "C\0?"].each do |format|
  try("unpack #{format.inspect}") { "ab".unpack(format) }
  try("unpack1 #{format.inspect}") { "ab".unpack1(format) }
  seen = []
  try("unpack block #{format.inspect}") { "ab".unpack(format) { seen << _1 } }
  p seen
end

# The arguments, and which is asked first.
[nil, 1, :C, "C".encode("UTF-16LE"), "C".encode("UTF-16LE").freeze].each do |format|
  try("format #{format.inspect}") { [1].pack(format) }
  try("format #{format.inspect} with a buffer") { [1].pack(format, buffer: 3) }
  try("unpack format #{format.inspect}") { "a".unpack(format) }
  try("unpack format #{format.inspect} offset") { "a".unpack(format, offset: 5) }
  try("unpack format #{format.inspect} nil") { "a".unpack(format, offset: nil) }
  try("unpack1 format #{format.inspect} offset") { "a".unpack1(format, offset: -1) }
end
[1, :a, [], Object.new.class].each { |buffer| try("buffer #{buffer.inspect}") { [1].pack("C", buffer: buffer) } }
try("frozen") { [1].pack("C", buffer: "a".freeze) }
try("frozen and nothing to do") { [].pack("", buffer: "a".freeze) }
try("frozen and wrong") { [].pack("?", buffer: "a".freeze) }
try("nil") { [1].pack("C", buffer: nil) }
try("no format") { [1].pack }
try("two formats") { [1].pack("C", "C") }
try("keyword") { [1].pack("C", offset: 1) }
try("unpack keyword") { "a".unpack("C", buffer: 1) }

# Counts past what there is.
try("huge a") { ["a"].pack("a9223372036854775807") }
try("huge x") { [].pack("xx9223372036854775807") }
try("huge @") { [].pack("@9223372036854775807") }
try("huge C") { [1].pack("C9223372036854775807") }
try("huge m") { ["a"].pack("m9223372036854775807") }
try("huge u") { ["a"].pack("u9223372036854775807") }
try("huge M") { ["a"].pack("M9223372036854775807") }
try("huge unpack a") { "abc".unpack("a9223372036854775807b9223372036854775807") }
try("huge unpack C") { "abc".unpack("C9223372036854775807") }
try("huge unpack x") { "abc".unpack("x9223372036854775807") }
try("huge unpack1 C") { "abc".unpack1("C9223372036854775807") }
try("huge unpack block") { "abc".unpack("C9223372036854775807") { p _1 } }
