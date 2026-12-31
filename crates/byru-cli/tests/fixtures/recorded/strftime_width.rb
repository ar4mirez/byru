# Widths `strftime` copies, refuses or pads to, and where one becomes too wide.
# CRuby's limit follows the format's length, so the widths on each side of it
# are here; none writes more than four million characters.
require "date"

# A width that is written out after all fails here, not the machine.
Process.setrlimit(:AS, 4 << 30) if RUBY_PLATFORM.include?("linux")

TIME = Time.at(0).utc
DATE_TIME = DateTime.new(1970, 1, 1)

def show
  value = yield
  value.size > 60 ? "#{value.size} characters, #{value[0, 6].inspect} to #{value[-6, 6].inspect}" : value.inspect
rescue SystemCallError => e
  "#{e.class}: #{e.message.sub(e.class.new.message, "refused")}"
rescue => e
  "#{e.class}: #{e.message}"
end

def rows(*formats)
  formats.each do |format|
    puts "#{format.inspect} Time: #{show { TIME.strftime(format) }}"
    puts "#{format.inspect} DateTime: #{show { DATE_TIME.strftime(format) }}"
  end
end

LETTERS = "YCymdeHIjklMSsuwUWVGgLNzBbhAapPZnt%cDxFTXRrv".chars

puts "-- every directive"
LETTERS.each do |letter|
  rows("%2147483648#{letter}.", "%2147483647#{letter}", "%99999999999#{letter}.", "%2000#{letter}", "%20000#{letter}")
end

puts "-- flags"
["-", "_", "0", "^", "#", "-0", "_^"].each do |flag|
  rows("%#{flag}99999999999Y", "%#{flag}2147483648A", "%#{flag}2147483647N", "%#{flag}2147483647z")
end
rows("%-2147483647Y", "%_2147483647Y", "%02147483647d", "%-2147483647A", "%0000000000005d")

puts "-- a copied directive ends at its digits"
rows("%99999999999", "%99999999999%", "%99999999999%d", "%2147483648 %d", "a%2147483648Yb%d", "%18446744073709551617d")
rows("%2147483648:z", "%2147483647:z", "%2147483647::z", "%2147483647:Y", "%2147483647q")

puts "-- a format that ends inside a directive"
rows("%", "a%", "%-", "%5", "%:", "%5:")

puts "-- the first width refused"
# Fractions where the answer is long: they are the quickest to write.
rows("%3932160N", "%3932161N", "%3932161Y", "x%3932159N", "x%3932160N", "x%3932160A", "%3932156F", "%3932149c")
rows("%100000%", "%100000Y", "%1000000N%d%1000000N", "%3932160N%9000000Y", "%100000N%d%100000A%Y%100000z", "%9000000Y%1Y")
rows("%8191Y", "%8192Y", "%8190A", "%8191A", "%8190Yx", "%8191Yx", "%8191F", "%8192F")
rows("%4000Y%4000A%500d", "%8180Y%c", "%16374Y%A", "%16375Y%A", "%-8193Y", "%8193q")

puts "-- parts between NULs, for a Date"
["%8000Y\0%8191Y", "%8191Y\0%8192Y", "\0%99999Y", "%\0%d\0"].each do |format|
  puts "#{format.inspect}: #{show { DATE_TIME.strftime(format).encode("UTF-8") }}"
end

puts "-- digits of a second"
[8_000, 16_000, 40_000, 2**31 - 1, 2**31, 2**62, 2**63].each do |digits|
  puts "iso8601(#{digits}): #{show { DATE_TIME.iso8601(digits) }}"
  puts "jisx0301(#{digits}): #{show { DATE_TIME.jisx0301(digits) }}"
end
puts "Time#iso8601: #{show { TIME.iso8601(1_000) }}, #{show { TIME.iso8601(2**63) }}"
