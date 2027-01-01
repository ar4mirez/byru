# `&:name` at one place while what it reaches changes: a method redefined,
# hidden, removed, answered by `method_missing`, prepended, refined; and a
# program's own `Symbol#to_proc`.
def t(name) = puts("#{name}: #{yield.inspect}")
def raised = yield && nil rescue "#{$!.class}: #{$!.message.sub(/0x\h+/, "0x")}"
def site(list) = list.map(&:v)
def called(x) = :v.to_proc.call(x)
def both(x) = [(site([x]) rescue raised { site([x]) }), (called(x) rescue raised { called(x) })]
def made(&block) = block

class V; def v = 1; end
v = V.new
t("defined") { [both(v), both(v)] }
class V; def v = 2; end
t("redefined") { both(v) }
class V; private :v; end
t("private") { both(v) }
class V; protected :v; end
t("protected") { both(v) }
class V; public :v; end
t("public") { both(v) }
class V; undef_method :v; end
t("undefined") { both(v) }
class V; def method_missing(name, *args) = [:missing, name, args]; end
t("missing") { both(v) }
class V; attr_accessor :v; end
t("reader") { v.v = 9; both(v) }
def v.v = :single
t("singleton") { [both(v), site([v, V.new, v])] }
class V; prepend(Module.new { def v = [:before, super] }); end
t("prepended") { [both(v), both(V.new)] }
module Later; def late = :late; end
t("late") { [raised { [v].map(&:late) }, v.extend(Later) && [v].map(&:late)] }
t("native redefined") do
  a = [[1, 2]].map(&:size)
  class Array; alias old_size size; def size = :mine; end
  b = [[1, 2]].map(&:size)
  class Array; alias size old_size; end
  [a, b, [[1, 2]].map(&:size)]
end

class W; def w = :plain; def out = [self].map(&:w); end
module Refined
  refine(W) { def w = :refined; def only = :only }
  refine(Class) { def tag = @tag = :refined }
  refine(Integer) { def double = self * 2; def succ = :refined }
end
module Inside
  using Refined
  KEPT = :w.to_proc
  def self.list = [W.new].map(&:w) + [W.new].map(&:only) + [1, 2].map(&:double) + [1].map(&:succ)
  def self.called = [KEPT.call(W.new), :only.to_proc.call(W.new), W.new.then(&:only), W.new.instance_exec(W.new, &:only)]
  def self.indexed = [W.new].each_with_index.map(&:only) rescue $!.class
  def self.block = made(&:w)
  def self.tag = made(&:tag)
  def self.equal = [made(&:w) == made(&:w), made(&:w).hash == made(&:w).hash, made(&:w).arity, made(&:w).lambda?]
end
2.times do
  t("plain") { [[W.new].map(&:w), W.new.out, [1].map(&:succ), raised { [W.new].map(&:only) }, :w.to_proc.call(W.new)] }
  t("refined") { [Inside.list, Inside.called, Inside.indexed, Inside.equal] }
  t("carried") { [Inside.block.call(W.new), [W.new].map(&Inside.block), Inside.block == made(&:w), Inside.block.equal?(made(&:w))] }
  t("carried to Class.new") { Class.new(&Inside.tag).instance_variable_get(:@tag) }
end

# A program's own `Symbol#to_proc`, and the core library's put back.
class Symbol
  alias core_to_proc to_proc
  def to_proc = (name = self; proc { |x| [:mine, name, x] })
end
t("own to_proc") { [[1].map(&:succ), :succ.to_proc.call(2), [1].map(&:succ.core_to_proc)] }
class Symbol; alias to_proc core_to_proc; end
t("put back") { [[1].map(&:succ), :succ.to_proc.call(2), site([V.new])] }
