# `String#unpack` and `#unpack1`: every directive, modifier and kind of count,
# with and without a block.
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

def all(string, format, **options)
  label = "#{format.inspect} #{string.b.inspect[0, 30]} #{options[:offset]}"
  try(label) { string.unpack(format, **options) }
  try("1 #{label}") { string.unpack1(format, **options) }
  yielded = []
  try("block #{label}") { string.unpack(format, **options) { yielded << _1 } }
  puts shown(yielded)
end

BYTES = "\x01\x82\xff\x7f\x00\x00\x80\x3f\xff\xff\xff\xff\xff\xff\xff\xff\x7f\x00\x00\x00\x00\x00\x00\x00\x80ab".b
%w[C c S s L l Q q J j I i n N v V D d F f E e G g].each do |letter|
  modifiers = "sSiIlLqQjJ".include?(letter) ? ["", "_", "!", "<", ">", "!<", ">_"] : [""]
  modifiers.each do |modifier|
    next if "DdFfEeGg".include?(letter)
    all(BYTES, "#{letter}#{modifier}*")
    all(BYTES, "x#{letter}#{modifier}2")
  end
  all([1.5, -0.0, 1e300, Float::INFINITY].pack("G*") + "abc", "#{letter}3") if "Gg".include?(letter)
  all([1.5, -0.0, 1e300, Float::INFINITY].pack("E*") + "abc", "#{letter}3") if "DdFfEe".include?(letter)
  # Values that are not there.
  all("a", "#{letter}3")
  all("a", "#{letter}3C")
  all("abcdefghi", "#{letter}20x0")
  all("", "#{letter}*")
  all("", letter)
end

%w[a A Z B b H h].each do |letter|
  ["", "0", "1", "3", "5", "9", "100", "*"].each do |count|
    ["", "a", "ab \0 \0", "\0ab", "ab\0cd\0", "\x81\xfe".b, "h\u00e9"].each { all(_1, letter + count + "a*") }
  end
end
[0, 0x7f, 0x80, 0x7ff, 0x800, 0xd800, 0x10ffff, 0x200000, 0x4000000, 0x7fffffff].each { all([_1, 65].pack("U*"), "U*") }
["\xc3", "\xe0\x80\x80", "\xc0\x80", "a\x80b", "\xfe", "\xff", "ab\xf8\x88\x80\x80\x80", "\xe2\x82", "\xe2a\x82", "ab\u00e9"].each do |text|
  all(text, "U*")
  all(text, "U")
  all(text, "aU2")
end
["", "\x00", "\x7f", "\x81\x00", "\x81\x82\x03\x05", "\x80\x80\x01", "\x81", "\x05\xff", "\xff" * 7 + "\x7f", "\xff" * 8 + "\x7f", "\xff" * 9 + "\x7f\x01"].each do |text|
  %w[w w2 w* wa*].each { all(text.b, _1) }
end

["", "YQ==", "YWI=", "YWJj", "YWJjZA==", "YW\nJj", "YW Jj!ZA", "YQ", "YWI", "Y", "=", "Y===", "YQ==YWJj", "YR==", "YWJ=", "YWJjZ", "-_-_", "YWJj\n", "\xff\xfeYWJj", "YWJjYW=j", "YQ=", "Y=Q="].each do |text|
  %w[m m0 m3 m* ma* m0a*].each { all(text, _1) }
end
["", "=41=42", "a=\nb", "a=\r\nb", "a=\rb", "=4", "=", "a=zzb", "=4zb", "=c3=a9", "plain\n", "a==41", "x=3D="].each do |text|
  %w[M M* Ma*].each { all(text, _1) }
end
[["abc"].pack("u"), ["x" * 100].pack("u"), "#86)C", "#86)C\n!80``\n", "#8", "#", " ", "", "abc", "#86)C*\n#86)C\n", "%86)C\r\n", "M86)C"].each do |text|
  %w[u u3 ua*].each { all(text, _1) }
end

%w[x x0 x3 x9 x* X X0 X2 X* @ @0 @1 @6 @7 @*].each do |move|
  all("abcdef", "a3#{move}a")
  all("abcdef", "a3#{move}a", offset: 2)
  all("abcdef", "a3#{move}")
  all("", move)
end
[0, 1, 6, 7, -1, nil, 1.9, "1", 2**70].each do |offset|
  all("abcdef", "a", offset: offset)
  all("abcdef", "C*", offset: offset)
  all("abcdef", "a?", offset: offset)
end
all("abcdefgh", "a # one\n a#two\na")
all("abcdefgh", "\ta\va\f2")
all("abcdefgh", "")
all("name.rb" + "\0" * 93 + "0000644\0" + "0001750\0", "A100A8A8A8")

class Text < String; def bytes = raise; def length = raise; def byteslice(*) = raise; end
p Text.new("ab").unpack("a*").map(&:class), Text.new("ab").unpack1("a").class, "ab".freeze.unpack("a").first.frozen?
long = (0...1000).to_a.pack("N*")
p long.unpack("N*").sum, long.unpack("s>*").sum, long.unpack1("N", offset: 2000), long.unpack1("@3996N"), long.unpack("x3990a*")
source = +"abcdefgh" * 10
part = source.unpack1("x10a30")
source.setbyte(12, 0)
part << "!"
p part, source[10, 8]
