# `Array#pack`: every directive, modifier and kind of count, over values that
# are at home in them and ones that are not.
def shown(value)
  case value
  when String then "#{value.b.inspect} #{value.encoding}"
  when Array then "[#{value.map { shown(_1) }.join(", ")}]"
  else value.inspect
  end
end

def try(label)
  value = begin
    shown(yield)
  rescue StandardError => error
    "#{error.class}: #{error.message}"
  end
  puts "#{label} => #{value}"
end

WHOLE = [0, 1, -1, 127, 200, 65_535, -70_000, 2**31, 2**32 + 5, 2**62, -2**62 - 1, 2**63, 2**64 + 258, -2**90, 3.99, -3.99, 1e18, 1e25]
REAL = [0.0, -0.0, 1.5, -2.25, 0.1, 1e-46, 1e39, -1e39, 3.4028235677973366e38, 1e308, Float::INFINITY, -Float::INFINITY, 3, -7, 2**53 + 1, 2**70, 1.5r]
TEXT = ["", "a", "abc", "0110 1", "ff0AzZ", "h\u00e9llo", "\xff\x00 =\n".b, "a b \t\n= end", "x" * 100]

%w[C c S s L l Q q J j I i n N v V].each do |letter|
  modifiers = "sSiIlLqQjJ".include?(letter) ? ["", "_", "!", "<", ">", "!<", ">_"] : [""]
  modifiers.each do |modifier|
    try("#{letter}#{modifier}*") { WHOLE.pack("#{letter}#{modifier}*") }
    try("#{letter}#{modifier}") { WHOLE.pack("#{letter}#{modifier}") }
    try("#{letter}#{modifier}2#{letter}0") { [258, -2, 7].pack("#{letter}#{modifier}2#{letter}0") }
    try("#{letter}#{modifier}4") { [258, -2, 7].pack("#{letter}#{modifier}4") }
  end
end
%w[D d F f E e G g].each do |letter|
  try("#{letter}*") { REAL.pack("#{letter}*") }
  try("#{letter}2") { [1, 2.5, 3].pack("#{letter}2") }
end
[0, 0x7f, 0x80, 0x7ff, 0x800, 0xd800, 0xffff, 0x10000, 0x10ffff, 0x1fffff, 0x200000, 0x3ffffff, 0x4000000, 0x7fffffff, 0x80000000, -1, 2**64].each do |code|
  try("U #{code}") { [code].pack("U") }
  try("w #{code}") { [code].pack("w") }
end
try("w*") { [0, 127, 128, 16_384, 2**62, 2**63, 2**64, 2**100].pack("w*") }
try("w") { [-2**80].pack("w") }

%w[a A Z B b H h m M u].each do |letter|
  ["", "0", "1", "2", "3", "5", "8", "45", "64", "120", "*"].each do |count|
    TEXT.each { |text| try("#{letter}#{count} #{text[0, 8].inspect}") { [text].pack(letter + count) } }
    try("#{letter}#{count} nil") { [nil].pack(letter + count) }
  end
end
("0".."~").each { |char| try("Hh #{char}") { [char, char].pack("Hh") } }
[1, 2, 3, 4, 71, 72, 73, 200].each do |count|
  try("M#{count} long") { ["ab =\n" * 20 + "c \n" + "\u00e9" * 30].pack("M#{count}") }
  try("m#{count} long") { ["abcde" * 30].pack("m#{count}") }
  try("u#{count} long") { ["abcde" * 30].pack("u#{count}") }
end
[1, -2, 2.5, :sym, [1], { a: 1 }].each { |value| try("M #{value}") { [value].pack("M") } }

%w[x x0 x3 x* X X0 X2 X* @ @0 @1 @6 @*].each do |move|
  try("C3#{move}C") { [1, 2, 3, 4].pack("C3#{move}C") }
  try("#{move} with a buffer") { [4].pack("#{move}C", buffer: +"abc") }
end

# The encoding is the first directive's to choose.
%w[U C Ua aU UU mU Um m M u x0 X0 @0 C0U U0C a0].push("").each do |format|
  values = format.delete("0-9xX@").each_char.map { |char| "amMu".include?(char) ? "q" : 233 }
  try("encoding #{format}") { values.pack(format) }
  ["", "q", "q".b, "q".encode("ISO-8859-1")].each do |buffer|
    try("encoding #{format} #{buffer.inspect} #{buffer.encoding}") { values.pack(format, buffer: +buffer) }
  end
end

# What a format may have besides directives.
["C C", " C\tC\n", "\vC\f\rC", "C # two\nC", "C#", "#C", "C2 #C", "C 2", "C\0C", "C02", "C1 1", "nNC", "a4N", "Cx2C", "N1n1"].each do |format|
  try("format #{format.inspect}") { (format.start_with?("a") ? ["a", 2, 3] : [1, 2, 3]).pack(format) }
end
try("tar") { ["name.rb", "0000644", "0001750", "0001750", "00000000012", "00000000000", "ustar"].pack("a100a8a8a8a12a12a7") }

class Row < Array; def [](*) = raise; def each = raise; def length = raise; end
class Text < String; def to_str = raise; def to_s = "other"; def bytes = raise; end
try("subclasses") { Row[1, Text.new("ab")].pack(Text.new("Ca*")) }
try("subclass M") { [Text.new("ab")].pack("M") }
buffer = Text.new("q")
p [1].pack("C", buffer: buffer).equal?(buffer), buffer.class, [1].pack("C").frozen?
half = "0123456789" * 4
try("shared buffer") { tail = half[20..]; ["z"].pack("X3a", buffer: tail); [tail, half] }
try("itself") { text = +"ab"; [text, text].pack("a*xa*", buffer: text) }
try("itself cut") { text = +"abcd"; [text].pack("X2a*", buffer: text) }
1000.times.map { _1 * 7 }.then { |all| p all.pack("N*").sum, all.pack("s>*").sum, all.pack("U*").sum, all.pack("w*").sum, all.map(&:to_f).pack("G*").sum }
