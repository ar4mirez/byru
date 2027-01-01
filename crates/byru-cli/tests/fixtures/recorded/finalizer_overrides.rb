# Finalizers run between any two instructions of a program, so they ask an
# Array nothing the program has redefined: in the middle of it, for an IO's
# write buffer, and as it ends.
require "tempfile"

ran = []
path = Tempfile.create("finalizer") { |file| file.path }
def drop(ran) = 100.times { ObjectSpace.define_finalizer(Object.new, proc { ran << :ran }) }
def drop_io(path) = 100.times { File.open(path, "a").write("x") }
drop(ran)
drop_io(path)

NAMES = %i[size length [] each empty? first].freeze
class Array
  NAMES.each do |name|
    alias_method :"old_#{name}", name
    define_method(name) { |*| :mine }
  end
end
raised = nil
begin
  GC.start
  10_000.times { Object.new }
rescue Exception => e
  raised = e
end
class Array
  NAMES.old_each { |name| alias_method name, :"old_#{name}" }
end
p raised
p ran.size > 50
p File.size(path) > 50
File.delete(path)

KEPT = Object.new
ObjectSpace.define_finalizer(KEPT, proc { $stdout.write("at the end\n") })
class Array
  def empty? = :mine
end
