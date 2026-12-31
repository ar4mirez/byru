# A String read as an Integer: `to_i`, `hex`, `oct` and `Integer()`.
def shown
  value = yield
  value.inspect
rescue StandardError => error
  "#{error.class}: #{error.message}"
end

def row(text, *bases)
  name = text.size > 40 ? "#{text[0, 8].inspect}... of #{text.size}" : text.inspect
  bases = [0, 2, 8, 10, 16, 36] if bases.empty?
  puts "#{name} hex #{shown { text.hex }} oct #{shown { text.oct }}"
  bases.each do |base|
    puts "  #{base.inspect}: #{shown { text.to_i(base) }} | #{shown { Integer(text, base) }} | " \
         "#{shown { Integer(text, base, exception: false) }}"
  end
end

puts "-- every base"
(0..36).each { |base| puts "#{base}: #{shown { "10zyx".to_i(base) }} #{shown { Integer("-1_1", base) }}" }

puts "-- prefixes"
%w[0x1f 0X1F 0b11 0B11 0o17 0O17 0d19 0D19 017 08 0x 0b 0 00 0x0x1 0b0b1 0x_1 0x1_f -0x1f +0b1 0x-1 0x0_1 00x1].each { |text| row(text) }

puts "-- signs, spaces and underscores"
["", " ", "-", "+", "--1", "+-1", "- 1", " \t\n\v\f\r-12 \t\n\v\f\r", "1 2", "0x 1",
 "1_000", "1__0", "_1", "1_", "1_ ", "0_", "0_7", "0__7", "00_ 1", "-_1", "0_x1"].each { |text| row(text, 0, 10) }

puts "-- bytes that are no digits"
["1\0", "\0001", "1\0002", "1_0\0", "1_0\0x", "1 \0", "9" * 30 + "\0x", "9" * 30 + " \0", "\uFF11\uFF12", "1\uFF12",
 "\u0661", "1\u00e9", "1\xff", "\xff1", "1\u00a0", "1.5", "1e3", "@", "`", "[", "{", "/", ":"].each { |text| row(text, 10) }

puts "-- small and big"
[2**61, 2**62, 2**63, 2**64, 2**128].each do |edge|
  (-1..1).each do |step|
    [edge + step, -edge + step].each do |number|
      same = [2, 7, 10, 16, 32, 36].all? { |base| [number.to_s(base).to_i(base), Integer(number.to_s(base), base)] == [number] * 2 }
      puts "#{number} #{same}"
    end
  end
end
[18, 19, 20, 100, 3_999, 4_000, 4_001, 8_001, 30_000].each do |size|
  [7, 10, 32].each do |base|
    digits = Array.new(size) { |index| (index * index + index / 3 + 1) % base }
    text = digits.map { |digit| digit.to_s(base) }.join
    puts "#{size} digits in base #{base}: #{text.to_i(base) % 1_000_000_007} #{text.to_i(base).to_s(base) == text}"
  end
end

puts "-- bases that are none"
[1, -1, -2, -8, -16, -37, 37, 2**31, -2**31 - 1, 2**40, 2**62, 2**70, 2.9, nil, "8"].each { |base| ["11", "", "-", "0x1f"].each { |text| row(text, base) } }
sixteen = Object.new
def sixteen.to_int = 16
puts shown { "ff".to_i(sixteen) }, shown { Integer("ff", sixteen) }

puts "-- encodings"
%w[UTF-16LE UTF-16BE UTF-32LE UTF-16 UTF-7 Shift_JIS EUC-JP ISO-8859-1].each do |name|
  text = "12".b.force_encoding(name)
  puts "#{name}: #{shown { text.to_i }} | #{shown { text.to_i(-1) }} | #{shown { text.hex }} | #{shown { text.oct }} | " \
       "#{shown { Integer(text) }} | #{shown { Integer(text, exception: false) }}"
end

puts "-- the message quotes the String"
["a" * 300, "a\"\u00e9\n\0", "\xff".b, "\u00e9".encode("ISO-8859-1")].each { |text| puts shown { Integer(text) } }

puts "-- objects"
class Text < String
  def to_i(*) = 99
  def to_int = 98
  def to_str = "97"
  def inspect = "a Text"
end
puts shown { Integer(Text.new("5")) }, shown { Integer(Text.new("5"), 16) }, shown { Integer(Text.new("x")) }, Text.new("11").hex
class Answers
  def self.with(methods)
    Class.new(self) { methods.each { |name, value| define_method(name) { value } } }.new
  end
end
[{ to_str: "0x1f" }, { to_str: "x" }, { to_int: 5 }, { to_i: 6 }, { to_int: nil, to_i: 7 }, { to_int: "x", to_str: "8" },
 { to_str: nil, to_i: 3 }, { to_int: 1, to_str: "2", to_i: 3 }].each do |methods|
  object = Answers.with(methods)
  puts "#{methods} #{shown { Integer(object) }} | #{shown { Integer(object, exception: false) }} | " \
       "#{shown { Integer(object, 10) }} | #{shown { Integer(object, 10, exception: false) }}"
end
puts shown { Integer(nil) }, shown { Integer(nil, exception: false) }, shown { Integer(12, 10) }, nil.to_i, :"12".respond_to?(:to_i)

puts "-- methods the reading does not call"
redefined = { Integer => %i[< > <= >= == === + - * / % -@ | & coerce to_int], String => %i[getbyte bytesize [] byteslice delete strip to_str encoding =~] }
originals = redefined.flat_map { |owner, names| names.map { |name| [owner, name, owner.instance_method(name)] } }
called = []
originals.each { |owner, name, _| owner.define_method(name) { |*| called << name; 0 } }
read = ["1f".hex, "17".oct, "-1_2".to_i, "zz".to_i(36), Integer("-1_2"), Integer("12", 8), Integer("0" * 30 + "99", 10), Integer("x", exception: false)]
calls = called.dup
originals.each { |owner, name, original| owner.define_method(name, original) }
p read, calls
