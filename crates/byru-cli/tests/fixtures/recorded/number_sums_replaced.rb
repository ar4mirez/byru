# sum does not ask a program's own `+` of Integer and Float where it adds two
# numbers, and inject does: before and after each first ran, and once the
# engine's is back.
def try(name)
  got = begin
    yield.inspect
  rescue => e
    "#{e.class}: #{e.message}"
  end
  puts "  #{name}: #{got}"
end

class Odd
  def +(other) = 5
  def coerce(other) = [6, 7]
  def inspect = "Odd"
end

def all(name)
  puts name
  [[1, 2, 3], [1.5, 2.5, 3], [1, 2.5, 3], [2**70, 1], [1], [1, nil], [1, Odd.new, 2], [Odd.new, 1, 2], [Odd.new, 2.5]].each do |list|
    shown = list.inspect
    try("#{shown}.sum") { list.sum }
    try("#{shown}.sum {}") { list.sum { |x| x } }
    try("#{shown}.sum(Odd)") { list.sum(Odd.new) }
    try("#{shown}.each_entry.sum") { list.each_entry.sum }
    try("#{shown}.inject(:+)") { list.inject(:+) }
    try("#{shown}.inject(0, :+)") { list.inject(0, :+) }
    try("#{shown}.reduce(:*)") { list.reduce(:*) }
    try("#{shown}.each_entry.inject(:+)") { list.each_entry.inject(:+) }
  end
end

all("as it was")
[Integer, Float].each do |klass|
  klass.class_eval do
    alias_method :plus, :+
    def +(other) = [:own, self.class, other]
  end
  all("#{klass}#+ replaced")
  klass.class_eval { alias_method :+, :plus }
  all("#{klass}#+ back")
  klass.class_eval { private :+ }
  all("#{klass}#+ private")
  klass.class_eval { public :+ }
end
try("under another name") { [1, 2, 3].inject(:plus) }
class Integer
  alias times_ *
  def *(other) = [:times, other]
end
all("Integer#* replaced")
class Integer
  alias * times_
  undef_method :+
end
all("Integer#+ undefined")
class Integer
  alias + plus
end
Float.prepend(Module.new { def +(other) = [:prepended, other] })
all("Float prepended")
Integer.prepend(Module.new { def +(other) = [:prepended, other] })
all("Integer prepended")
