# `parameters` of the core methods CRuby writes in Ruby have names, and
# `inspect` shows them; those of a method written in C have none (#130).
[[Array, :sample], [Array, :pack], [Kernel, :Float], [Kernel, :clone], [Kernel, :tap], [Kernel, :warn], [Integer, :ceildiv], [String, :unpack1],
 [IO, :read_nonblock], [Dir, :initialize], [Kernel, :puts], [Array, :push], [Hash, :[]=]].each do |owner, name|
  method = owner.instance_method(name)
  p [name, method.parameters, method.arity]
end
p Dir.method(:glob).parameters, Marshal.method(:load).parameters, GC.method(:start).parameters, Kernel.method(:Integer).parameters
puts 5.method(:ceildiv).inspect[/\(.*?\)/], [].method(:sample).inspect[/\(.*?\)/], [].method(:push).inspect[/\(.*?\)/]
class Array; alias pick sample; end
p Array.instance_method(:pick).parameters, [].method(:sample).to_proc.parameters
