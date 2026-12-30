# A width, a precision or an argument number past a C int, in every form one can
# be written, by every way into `format`. No row that succeeds has a large one:
# those are legal just under the limit and allocate that much.
require "stringio"

def show
  value = yield
  value.inspect
rescue Exception => e
  "#{e.class}: #{e.message}"
end

WAYS = {
  "format" => ->(format, *args) { format(format, *args) },
  "sprintf" => ->(format, *args) { sprintf(format, *args) },
  "%" => ->(format, *args) { format % args },
  "Kernel#printf" => ->(format, *args) { printf(format, *args) },
  "Kernel#printf to" => ->(format, *args) { printf(StringIO.new, format, *args) },
  "IO#printf" => ->(format, *args) { $stdout.printf(format, *args) },
}

def rows(format, *args)
  answers = WAYS.map { |name, way| [name, show { way.call(format, *args) }] }
  answers.group_by(&:last).each do |answer, names|
    puts "#{format.inspect} #{args.inspect} #{names.map(&:first).join(", ")}: #{answer}"
  end
end

# The first refused, and those that are 1 in 32 bits and in 64.
PAST = ["2147483648", "4294967297", "18446744073709551617"]

puts "-- digits"
PAST.each do |past|
  "diuxXobBfeEgGaAcsp%".each_char { |conversion| rows("%#{past}#{conversion}", 1) }
  ["-", "+", " ", "0", "#", "-0", "+0#"].each { |flags| rows("%#{flags}#{past}d", 1) }
  rows("a%s%#{past}s", "b", "c")
  rows("%#{past}", 1)
  rows("%#{past}y", 1)
  rows("%#{past}.3d", 1)
  rows("%#{past}.#{past}d", 1)
  rows("%1$#{past}d", 1)
  rows("%.#{past}d", 1)
  rows("%.#{past}s", "a")
  rows("%.#{past}f", 1.5)
  rows("%5.#{past}d", 1)
  rows("%.#{past}", 1)
end

puts "-- names"
PAST.each do |past|
  rows("%<a>#{past}d", { a: 1 })
  rows("%#{past}<a>d", { a: 1 })
  rows("%-#{past}<a>s", { a: 1 })
  rows("%#{past}{a}", { a: 1 })
  rows("%.#{past}{a}", { a: 1 })
  rows("%<a>.#{past}f", { a: 1 })
  puts show { format("%{a}#{past}", a: 1) }
end

puts "-- argument numbers"
["2147483647", *PAST].each do |past|
  rows("%#{past}$d", 1)
  rows("%0#{past}$d", 1)
  rows("%*#{past}$d", 1)
  rows("%.*#{past}$d", 1)
end
PAST.each do |past|
  rows("%*#{past}d", 1)
  rows("%.*#{past}d", 1)
end

puts "-- stars"
class Width
  def initialize(value) = @value = value
  def to_int = @value
  def inspect = "Width(#{@value})"
end
[2**31, 2**63 - 1, 2**63, 2**64, 10**30].flat_map { |n| [n, -n, -n - 1] }.each do |n|
  [n, Width.new(n)].each do |width|
    ["d", "s", "c", "f"].each { |conversion| rows("%*#{conversion}", width, 65) }
    rows("%-*d", width, 1)
    rows("%0*d", width, 1)
    rows("%2$*1$d", width, 1)
    rows("%.*d", width, 1) unless n == -2**31
    rows("%2$.*1$d", width, 1) unless n == -2**31
  end
end
# The least C int, which has no positive: too wide, and as a precision, none.
puts show { format("%.*d|%.*s|%.*f", -2**31, 1, -2**31, "abc", -2**31, 1.5) }

puts "-- what is allowed"
puts show { format("%00000000000000000000012d|%.000000000000000000005d", 1, 2) }
puts show { format("%012345d", 1).size }
puts show { format("%*d|%*d|%-*d|%.*d", 6, 1, -6, 2, -6, 3, 4, 5) }
puts show { format("%0000000000000000000001$d", 7) }
