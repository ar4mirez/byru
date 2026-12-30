# `Prism.find` (prism 2.0): the node of a method, a proc or a frame. Not
# compared with ruby 4.0.10's answers: there the gem looks a node up by the id
# the interpreter's own Prism, 1.8.2, gave it, which is another node's in the
# gem's 2.3.0. Each line here says what it must find.
require "prism"

class Found
  def one(a) = a + 1

  def two
    caller_locations(0, 1).first
  end

  define_method(:three) { |x| x }
end

def check(line, type, found)
  got = found && [found.location.start_line, found.class]
  puts got == [line, type] ? "ok" : "want #{[line, type].inspect}, got #{got.inspect}"
end

check(8, Prism::DefNode, Prism.find(Found.instance_method(:one)))
check(10, Prism::DefNode, Prism.find(Found.new.method(:two)))
check(14, Prism::CallNode, Prism.find(Found.instance_method(:three)))
check(__LINE__, Prism::CallNode, Prism.find(proc { |x| x }))
check(__LINE__, Prism::CallNode, Prism.find(lambda { |y| y }))
check(__LINE__, Prism::LambdaNode, Prism.find(->(z) { z }))
frame = Prism.find(Found.new.two)
puts frame.location.start_line == 11 ? "ok" : "want line 11, got #{frame.inspect}"
p Prism.find(String.instance_method(:upcase))
begin
  Prism.find(1)
rescue ArgumentError => e
  p e
end
