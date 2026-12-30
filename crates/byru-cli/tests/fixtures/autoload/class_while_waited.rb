# `class M::C` in a file that another thread waits for, by a reference to the
# autoload the file's own parent registered.
require "tmpdir"
require "timeout"
Dir.mktmpdir do |dir|
  $:.unshift(dir)
  File.write("#{dir}/parent.rb", "module M; autoload :C, 'child'; end")
  File.write("#{dir}/child.rb", <<~RUBY)
    require "parent"
    $loading << 1
    $go.pop
    class M::C; NAME = name; end
    $read = [M::C.name, M.const_get(:C)::NAME, M.autoload?(:C)]
  RUBY
  $loading = Queue.new
  $go = Queue.new
  Timeout.timeout(10) do
    loader = Thread.new { require "child" }
    $loading.pop
    waiter = Thread.new { M::C.name }
    sleep 0.01 until waiter.status == "sleep"
    $go << 1
    p loader.value, waiter.value, $read
  end
end
