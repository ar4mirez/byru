# `Prism.find` (prism 2.0): the node of a method or a proc. Not compared with
# ruby 4.0.10's answers: there the gem looks a node up by the id the
# interpreter's own Prism, 1.8.2, gave it, which is another node's in the
# gem's 2.3.0. What a node's kind must be is what 1.8.2's own tree has under
# that id: the `def`, the block or the lambda. Each line says what it must
# find.
require "prism"

class Found
  def one(a) = a + 1
  alias uno one

  define_method(:two) { |x| x }
  define_method(:three, ->(x) { x })
  attr_reader :four; [1].each { |not_four| not_four }
  %w[five].each { |name| class_eval "def #{name}; end", __FILE__, __LINE__ }

  def frame = caller_locations(0, 1).first
end

def check(want, callable)
  found = Prism.find(callable)
  got = found && "#{found.class.name.delete_prefix("Prism::")} #{found.slice}"
  puts got == want ? "ok" : "want #{want.inspect}, got #{got.inspect}"
end

check("DefNode def one(a) = a + 1", Found.instance_method(:one))
check("DefNode def one(a) = a + 1", Found.new.method(:one))
check("DefNode def one(a) = a + 1", Found.new.method(:uno))
check("DefNode def one(a) = a + 1", Found.new.method(:one).to_proc)
check("BlockNode { |x| x }", Found.instance_method(:two))
check("LambdaNode ->(x) { x }", Found.instance_method(:three))
# No node of this file: a method with no body in Ruby, and one from a string.
check(nil, Found.instance_method(:four))
check(nil, Found.instance_method(:five))
check(nil, String.instance_method(:upcase))
check(nil, :upcase.to_proc)
# Several on a line are told apart by where they start, "é" and all.
é, b, c = proc { |x| [x, "é"] }, lambda { |y| proc { |z| z } }, ->(w) do w end
check('BlockNode { |x| [x, "é"] }', é)
check("BlockNode { |y| proc { |z| z } }", b)
check("BlockNode { |z| z }", b.call(1))
check("LambdaNode ->(w) do w end", c)

# A block that starts below its call's first line.
d = [1]
  .each_slice(1)
  .then { |s| proc { |t|
    t } }
check("BlockNode { |t|\n    t }", d)

# A frame has a line and not a node, and the wrong node would be worse.
[Found.new.frame, 1].each do |other|
  Prism.find(other)
rescue ArgumentError => e
  puts e.message.sub(__FILE__, "find.rb")
end
