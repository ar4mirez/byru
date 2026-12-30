# The thread whose reference runs an autoload is the one loading it until its
# `require` returns, whatever that does: a `require` of the program's own may
# define the constant and load no file. Other threads see none of it half done.
# Every case has a time limit, since what it guards against may be a deadlock.
require "tmpdir"
require "timeout"
$stdout.sync = true
Thread.report_on_exception = false
D = File.realpath(Dir.mktmpdir)
at_exit { FileUtils.rm_rf(D) }
$:.unshift(D)
module Kernel
  alias_method :original_require, :require
  def require(name)
    $program && $program[name] ? $program[name].call : original_require(name)
  end
end
def answer = (begin; yield; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end)
READ = {
  "M::X" => -> { M::X::READY }, "const_get" => -> { M.const_get(:X)::READY }, "lexical" => -> { eval("module M; X; end")::READY },
  "class" => -> { eval("module M::X; self; end")::READY }, "const_source_location" => -> { [M.const_source_location(:X).size, M::X::READY] },
  "autoload?" => -> { [M.autoload?(:X), M::X::READY] }, "defined?" => -> { [defined?(M::X), M::X::READY] },
}
# The first thread stops half way, the others start, and it goes on once they
# all wait. A `require` that has done its work does nothing when called again.
def try(label, reads, path: "virtual", first: "M::X", &body)
  Object.send(:remove_const, :M) if Object.const_defined?(:M)
  Object.const_set(:M, Module.new)
  $half = Queue.new; $on = Queue.new; $calls = 0; $seen = []; $done = false
  $program = { path => -> { unless $done; $calls += 1; body.call; $done = true; end; true } }
  M.autoload(:X, path)
  got = answer do
    Timeout.timeout(10) do
      one = Thread.new { answer(&READ[first]) }
      $half.pop
      others = reads.map { |read| Thread.new { answer(&READ[read]) } }
      sleep 0.01 until others.all? { |t| t.status == "sleep" || !t.alive? }
      sleep 0.03
      $on << 1
      [one.value, others.map(&:value)]
    end
  end
  puts "#{label}: #{[got, $seen, M.autoload?(:X), M.const_defined?(:X)].inspect.gsub(D, "DIR")}"
end
def stop = ($half << 1; $on.pop)
two = -> { M.const_set(:X, Module.new); stop if $calls == 1; M::X.const_set(:READY, $calls) }

puts "-- defined in two steps"
READ.each_key { |read| try("#{read} waits", [read], &two) }
READ.each_key { |read| try("#{read} waits before it is set", [read]) { stop if $calls == 1; M.const_set(:X, Module.new); M::X.const_set(:READY, 1) } }
try("class loads", ["M::X"], first: "class", &two)
try("all wait", READ.keys, &two)
puts "-- and raises"
raising = -> { two.call; raise "x" if $calls == 1 }
READ.each_key { |read| try("#{read} waits", [read], &raising) }
try("all raise", ["M::X"]) { M.const_set(:X, Module.new); stop if $calls == 1; raise "x" }
try("the next sees the last one's value", ["M::X"]) { $seen << M.const_defined?(:X, false) if $calls == 2; M.const_set(:X, Module.new) if $calls == 1; stop if $calls == 1; raise "x" if $calls == 1; M::X.const_set(:READY, 2) }
try("raises before it is set", ["M::X"]) { stop if $calls == 1; raise "x" if $calls == 1; two.call }
try("defines nothing", []) { $half << 1 }
puts "-- with files"
File.write("#{D}/file.rb", "module M; module X; end; end; $seen << M::X.name")
try("more after the file has loaded", ["M::X", "const_get"], path: "file") { original_require("file"); stop if $calls == 1; M::X.const_set(:READY, 1) unless M::X.const_defined?(:READY) }
$".delete("#{D}/file.rb")
try("raises after the file has loaded", ["const_get"], path: "file") { original_require("file"); stop if $calls == 1; raise "x" if $calls == 1; M.const_set(:X, Module.new); M::X.const_set(:READY, 1) }
File.write("#{D}/helper.rb", "$helper << 1; $go.pop")
$helper = Queue.new; $go = Queue.new
loading = Thread.new { original_require("helper") }; $helper.pop
try("waits for another file half way", ["M::X", "const_get"]) do
  M.const_set(:X, Module.new)
  if $calls == 1
    $half << 1
    Thread.new { $on.pop; $go << 1 }
    original_require("helper")
  end
  M::X.const_set(:READY, 1)
end
loading.join
puts "-- while another thread runs the file"
# The program's `require` stops, another thread starts the file, and then that
# `require` asks for it too: from nothing, or with what a failed load left.
Dir.mkdir("#{D}/sub")
["#{D}/plain", "#{D}/sub/../plain"].product([false, true]).each do |path, failed|
  File.write("#{D}/plain.rb", "x = Module.new; M.const_set(:X, x); $inside << 1; $go.pop; x.const_set(:READY, 1)")
  $".delete("#{D}/plain.rb")
  $inside = Queue.new; $go = Queue.new
  Object.send(:remove_const, :M); Object.const_set(:M, Module.new)
  M.autoload(:X, path)
  if failed
    $program = { path => -> { M.const_set(:X, Module.new); raise "x" } }
    answer { M::X }
  end
  $half = Queue.new; $on = Queue.new
  $program = { path => -> { stop; original_require(path) } }
  got = answer do
    Timeout.timeout(10) do
      one = Thread.new { answer { M::X::READY } }
      $half.pop
      other = Thread.new { answer { original_require("#{D}/plain") } }
      $inside.pop
      $on << 1
      sleep 0.01 until one.status == "sleep"
      sleep 0.03
      $go << 1
      [one.value, other.value]
    end
  end
  puts "#{path.sub(D, "DIR")}#{" after a failure" if failed}: #{[got, M.autoload?(:X), M.const_defined?(:X)].inspect}"
end
puts "-- a built-in feature"
try("strscan, and more after it", ["M::X", "const_get", "defined?"], path: "strscan") { original_require("strscan"); M.const_set(:X, Class.new(StringScanner)); stop; M::X.const_set(:READY, 1) }
# Stopped inside the feature's own load, as it defines the first constant.
$program = nil
$half = Queue.new; $on = Queue.new; $loader = nil
def Object.const_added(name)
  super
  stop if name == :StringIO && Thread.current == $loader
end
Object.autoload(:StringIO, "stringio") unless Object.const_defined?(:StringIO)
got = answer do
  Timeout.timeout(10) do
    $loader = Thread.new { $loader = Thread.current; answer { StringIO.new("ab").read(1) } }
    $half.pop
    others = 3.times.map { Thread.new { answer { StringIO.new("ab").read(1) } } }
    sleep 0.01 until others.all? { |t| t.status == "sleep" || !t.alive? }
    sleep 0.03
    $on << 1
    [$loader.value, others.map(&:value)]
  end
end
puts "stringio: #{[got, Object.autoload?(:StringIO)].inspect}"
