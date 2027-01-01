# The same calls with a collection at every allocation.
def t(name) = puts("#{name}: #{yield.inspect}")
class Foo
  attr_reader :read
  def initialize(n) = @read = "r#{n}"
  def make = "m" + @read
  def opt(*rest, k: "k", &block) = [rest, k, block&.call]
  def method_missing(name, *args) = [name.to_s, args]
  def respond_to_missing?(*) = true
end
foos = Array.new(3) { |i| Foo.new(i) }
def two(a, b) = yield(a, b)
def keyed(a) = yield(a, "x" * 2, k: "y" * 2)
GC.stress = true
t("map") { foos.map(&:make) + foos.map(&:read) + foos.map(&:gone) }
t("natives") { [%w[a b].map(&:upcase), %w[a b].map(&:dup), [[1], [2, 3]].map(&:to_a), [1, 2].map(&:to_s)] }
t("two") { [two("a" * 3, "b", &:+), two(foos[0], "z" * 2, &:opt), two([1], [2], &:+)] }
t("keyed") { keyed(foos[0], &:opt) }
t("called") { [:opt.to_proc.call(foos[1], "q" * 2, k: "w") { "b" * 2 }, :make.to_proc.call(foos[2]), :to_s.to_proc.call(:sym)] }
t("new symbols") { 5.times.map { |i| [Foo.new(i)].map(&:"fresh#{i}") } }
t("same") { a = :brand_new.to_proc; a.equal?(:brand_new.to_proc) }
t("error") { foos.map(&:raise) rescue $!.class }
t("no receiver") { :make.to_proc.call rescue $!.message }
t("iterators") { [%w[bb a].sort_by(&:size), {a: "b"}.map(&:last), %w[a b].inject(&:+), %w[a b].each_slice(1).map(&:first)] }
GC.stress = false
