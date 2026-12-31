# `String#to_f`, `Float()`, `String#to_c` and `format`'s `%a` reading a number:
# which digits count, how they round, what is refused and what is warned about.
module Warning
  # Without where it was given: `Float()` is a frame of its own in CRuby.
  def self.warn(text, category: nil) = puts("  " + text[/warning: .*/])
end

def bits(value) = value.nil? ? "nil" : [value].pack("G").unpack1("H*")

def try
  bits(yield)
rescue => e
  "#{e.class}: #{e.message.size > 70 ? e.message[0, 70] + "..." : e.message}"
end

def show(text)
  name = text.size > 50 ? "#{text[0, 24]}..#{text.size}..#{text[-16..]}" : text
  puts "#{name.inspect} #{try { text.to_f }} | #{try { Float(text) }} | #{try { Float(text, exception: false) }}"
end

zeros = ->(count) { "0" * count }
ones = ->(count) { "1" * count }

puts "shapes"
["", " ", "0", "-0", "+0", "3.14", "-3.14", "1.", "1.e5", ".5", "-.5", ".", "-", "+-5", "- 5", ".e5", "1..5", "1.5.5",
 "1e5", "1E+5", "1e-5", "1e", "1e+", "1e+x", "007.50", "Infinity", "NaN", "1,5",
 " \t\n\v\f\r5", " 1.5  ", "1.5\n", "1.5 x", "1 2", "1.5abc", "-0abc", "\u00a05", "\u{ff11}"].each { show(_1) }

puts "underscores"
["1_000.5", "1__0", "_1", "1_", "1_.5", "1._5", "1.5_5", "1.5_", "1e_5", "1e5_", "1e1_0", "1_e5", "1_0.e5", "0_8",
 "1_0.5.5", "1_0 5", "1_0 "].each { show(_1) }

puts "hexadecimal"
["0x1A", "-0x1A", "+0x1p3", "0x", "-0x", "0x.8", "0x.", "0x1.", "0x1.p3", "0x1p", "0x1p+", "0x1.8p-1", "0x1_0", "0x0_1",
 "-0x1.8_1", "0x1p1_0", "0xg", "0x1g", "0x1.000000000000081p0", "0x1.00000000000008p0", "0x0.0000001p0",
 "0x1p-1074", "0x1.8p-1074", "0x1p-1075", "0x1p1023", "0x1p1024", "0x0p99999", "0x1p99999999999999999999",
 "0x#{ones[300]}", "0x1_#{ones[300]}", "0x1#{zeros[300]}p-1200", "0x0.#{zeros[300]}1p1204"].each { show(_1) }

puts "rounding"
["9007199254740992", "9007199254740993", "9007199254740994", "9007199254740995", "9007199254740993.0000000001",
 "9007199254740992.9999999999", "0.1", "0.3", "1.7976931348623157e308", "1.7976931348623158e308",
 "1.7976931348623159e308", "#{2**1024 - 2**970 - 1}", "#{2**1024 - 2**970}", "2.2250738585072014e-308",
 "2.2250738585072011e-308", "2.225073858507201136057409796709131975934819546351645648e-308", "5e-324", "2.4703282292062327e-324",
 "2.4703282292062328e-324", "7.4109846876186981e-324", "7.4109846876186982e-324", "1e400", "-1e400", "1e-400", "-1e-400",
 "0e400", "1e400x"].each { show(_1) }

puts "long"
[ones[100], ones[309], ones[310], "0.#{ones[100]}", "#{ones[59]}x", "#{ones[60]}x", "#{ones[61]}x", "#{ones[100]}x",
 "1_#{ones[100]}", "#{ones[100]}.5 ", "#{ones[58]}e12 x", "#{ones[59]}e12 x", "#{ones[60]}e12 x", "#{ones[59]}e-2 ",
 "#{ones[70]}e-2 ", "#{ones[70]}e0012_3", "#{zeros[100]}1x", "0.#{zeros[100]}1", "0.#{zeros[100]}1x",
 "9007199254740993.#{zeros[43]}1", "9007199254740993.#{zeros[44]}1", "9007199254740993.#{zeros[45]}1",
 "9007199254740993.#{zeros[200]}1", "#{9007199254740993 * 10**200 + 1}e-200", "#{9007199254740993 * 10**200}e-200",
 "0.#{zeros[400]}1e401", "0.#{zeros[20_001]}1e20002", "1#{zeros[20_001]}e-20001", "1#{zeros[400]}e-400",
 "1e#{"9" * 40}", "1e-#{"9" * 40}", "1e#{zeros[40]}5", "0e#{"9" * 40}"].each { show(_1) }

puts "bytes"
["1\0", "1\0002", "\0001", "1\xff", "\xff1", "1.5\xff".b, "1.5".b, "1.5\x82".dup.force_encoding("Shift_JIS"),
 "1.5".encode("US-ASCII"), "1.5".encode("UTF-16LE"), "1.5".encode("UTF-32BE")].each { show(_1) }

puts "who reads them"
class Sub < String
  def to_f = 9.0
end
p Float(Sub.new("2.5")), Sub.new("2.5").to_f, Float("2.5".freeze)
p "1_#{ones[70]}.5+2.5i".to_c, Complex("1.5e3"), format("%a", "0x1.8p1"), format("%.3f", "1_0.5")
puts "warned"
$VERBOSE = true
["1e400", "-1e400x", "1e-400", "1_0e400", "0x1p5000", "0x1p-5000", "0e400", "#{ones[400]}", "2e-324", "5e-324"].each { show(_1) }
