# What a thread sees of a constant another thread is still autoloading, read
# by a nested name: `const_get("A::B")` waits for the load as `A::B` does, at
# each segment, and `const_defined?("A::B")` answers without waiting. The file
# stops half-way on a queue until the reader has answered or is waiting. Every
# case has a time limit, since what it guards against may be a deadlock.
require "tmpdir"
require "timeout"
$stdout.sync = true
Thread.report_on_exception = false
D = File.realpath(Dir.mktmpdir)
at_exit { FileUtils.rm_rf(D) }
$:.unshift(D)
$n = 0
def answer = (begin; yield; rescue Exception => e; "#{e.class}: #{e.message}"; end)
# A class by whether it has been seen whole.
def show(v) = v.is_a?(Module) ? [v.name, v.const_defined?(:DONE, false)] : v
# `NN` is the case's number, so that no two share a name. The file is `hNN_0`,
# the next one `hNN_1`, and the first to reach `HOLD` stops there.
def try(label, read, setup: "module ANN; autoload :B, 'hNN_0'; end", body: "class ANN::B; X = 1; HOLD; DONE = 1; end", start: "ANN::B")
  n = $n += 1
  code = ->(text) { text.gsub("NN", n.to_s) }
  $go = Queue.new; $on = Queue.new; $held = false
  Array(body).each_with_index do |text, i|
    File.write("#{D}/h#{n}_#{i}.rb", code[text].gsub("HOLD", "(unless $held then $held = true; $go << 1; $on.pop end)"))
  end
  eval(code[setup], TOPLEVEL_BINDING)
  got = answer do
    Timeout.timeout(20) do
      loader = Thread.new { answer { eval(code[start], TOPLEVEL_BINDING); :loaded } }
      $go.pop
      reader = Thread.new { answer { show(eval(code[read], TOPLEVEL_BINDING, "read")) } }
      Thread.pass until reader.status == "sleep" || !reader.alive?
      waited = reader.alive?
      $on << 1
      [waited ? :waits : :answers, reader.value, loader.value]
    end
  end
  puts "#{label}: #{got.inspect.gsub(D, "DIR").gsub(/(?<=[ABP])#{n}\b|h#{n}(?=_)/, "")}"
end
GET = {
  "nested" => 'Object.const_get("ANN::B")', "leading ::" => 'ANN.const_get("::ANN::B")', "nested, false" => 'Object.const_get("ANN::B", false)',
  "past it" => 'Object.const_get("ANN::B::X")', "past it, not yet there" => 'Object.const_get("ANN::B::DONE")', "past it, never there" => 'Object.const_get("ANN::B::NO")',
  "past it, false" => 'Object.const_get("ANN::B::DONE", false)', "a String" => 'ANN.const_get("B")', "a String, false" => 'ANN.const_get("B", false)',
  "a Symbol" => "ANN.const_get(:B)", "a Symbol, false" => "ANN.const_get(:B, false)", "A::B" => "ANN::B",
}
ASK = {
  "const_defined?" => 'Object.const_defined?("ANN::B")', "const_defined?, false" => 'Object.const_defined?("ANN::B", false)', "const_defined? past it" => 'Object.const_defined?("ANN::B::DONE")',
  "const_source_location" => 'Object.const_source_location("ANN::B").size', "const_source_location past it" => 'Object.const_source_location("ANN::B::DONE").size',
  "defined?" => "defined?(ANN::B)", "defined? past it" => "defined?(ANN::B::DONE)",
}
puts "-- half-way through the class"
GET.merge(ASK).each { |l, read| try(l, read) }
puts "-- before the class"
GET.merge(ASK).each { |l, read| try(l, read, body: "HOLD; class ANN::B; X = 1; DONE = 1; end") }
puts "-- in the class's inherited hook"
HOOK = "module ANN; class P; def self.inherited(c) = (HOLD; c.const_set(:DONE, 1)); end; autoload :B, 'hNN_0'; end".sub("HOLD", "($go << 1; $on.pop)")
["nested", "nested, false", "A::B"].each { |l| try(l, GET[l], setup: HOOK, body: "class ANN::B < ANN::P; end") }
puts "-- the load started another way"
{ "const_get" => 'Object.const_get("ANN::B")', "class" => "class ANN::B; end" }.each { |l, start| try("by #{l}", GET["nested"], start: start) }
# Then what the file assigns is not the autoload's, and is seen as it is.
["nested", "nested, false", "past it", "a Symbol", "a Symbol, false"].each { |l| try("by a plain require, #{l}", GET[l], start: "require 'hNN_0'") }
try("by a plain require, inherited", GET["nested"], setup: "class PNN; autoload :B, 'hNN_0'; end; class ANN < PNN; end", body: "class PNN::B; HOLD; end", start: "require 'hNN_0'")
puts "-- private and deprecated"
["nested", "nested, false", "past it"].each do |l|
  { "private" => "private_constant", "deprecated" => "deprecate_constant" }.each do |kind, mark|
    try("#{kind}, #{l}", GET[l], body: "module ANN; class B; X = 1; end; #{mark} :B; HOLD; B::DONE = 1; end", start: "ANN.const_get(:B)")
    try("#{kind} once whole, #{l}", GET[l], body: "module ANN; class B; X = 1; HOLD; DONE = 1; end; #{mark} :B; end", start: "ANN.const_get(:B)")
  end
end
puts "-- the load raises"
["nested", "nested, false", "past it"].each do |l|
  try("once, #{l}", GET[l], body: "class ANN::B; HOLD; const_defined?(:X, false) or X = DONE = 1; end; $r ||= {}; $r[NN] or ($r[NN] = 1; raise 'bad')")
  try("each time, #{l}", GET[l], body: "class ANN::B; HOLD; end; raise 'bad'")
end
puts "-- inherited"
SUPER = "class PNN; autoload :B, 'hNN_0'; end; class ANN < PNN; end"
MODULE = "module PNN; autoload :B, 'hNN_0'; end; module ANN; include PNN; end"
["nested", "nested, false", "past it", "a Symbol", "a Symbol, false", "A::B"].each do |l|
  { "superclass" => SUPER, "module" => MODULE }.each do |from, setup|
    try("#{from}, #{l}", GET[l], setup: setup, body: "class PNN::B; X = 1; HOLD; DONE = 1; end", start: "PNN::B")
  end
  try("a nearer one, #{l}", GET[l], setup: "#{SUPER}; class ANN::B; X = 1; end", body: "class PNN::B; HOLD; end", start: "PNN::B")
end
ON_OBJECT = { setup: "module ANN; end; autoload :BNN, 'hNN_0'", body: "class BNN; HOLD; DONE = 1; end", start: "BNN" }
try("on Object, nested", 'Object.const_get("ANN::BNN")', **ON_OBJECT)
try("on Object, a Symbol", "ANN.const_get(:BNN)", **ON_OBJECT)
try("on Object, a nearer one", "ANN.const_get(:BNN)", **ON_OBJECT, setup: "module ANN; class BNN; end; end; autoload :BNN, 'hNN_0'")
puts "-- at each segment"
INNER = "class ANN::B::C; DONE = 1; end"
%w[C C::DONE D].each { |c| try("the second, then #{c}", "Object.const_get('ANN::B::#{c}')", body: ["class ANN::B; autoload :C, 'hNN_1'; HOLD; D = 1; end", INNER]) }
try("the third", "Object.const_get('ANN::B::C')", body: ["class ANN::B; autoload :C, 'hNN_1'; end", "class ANN::B::C; HOLD; DONE = 1; end"], start: "ANN::B::C")
try("the first", "Object.const_get('ANN::B')", setup: "autoload :ANN, 'hNN_0'", body: "module ANN; HOLD; class B; DONE = 1; end; end", start: "ANN")
puts "-- the loading thread sees its own"
GET.merge(ASK).each { |l, read| try(l, "ANN::B; $own", body: "class ANN::B; X = 1; HOLD; end; $own = answer { #{read} }.inspect") }
puts "-- asking does not load"
["const_defined?", "const_defined?, false", "const_source_location"].each do |l|
  $ran = false
  File.write("#{D}/unread.rb", "$ran = true; class Unread::B; end")
  Object.const_set(:Unread, Module.new { autoload :B, "unread" })
  puts "#{l}: #{[eval(ASK[l].gsub("ANN", "Unread")), $ran].inspect}"
  Object.send(:remove_const, :Unread)
end
puts "-- two files that name each other's constant"
def each_other(label, ref)
  n = $n += 1
  $here = { "B" => Queue.new, "C" => Queue.new }; $past = Queue.new
  mod = Object.const_set("A#{n}", Module.new)
  { "B" => "C", "C" => "B" }.each do |own, other|
    mod.autoload(own, "#{D}/e#{n}_#{own}.rb")
    File.write("#{D}/e#{n}_#{own}.rb", "class A#{n}::#{own}; $here['#{own}'] << 1; $here['#{other}'].pop; $past << 1; #{ref.gsub("ANN::B", "A#{n}::#{other}")}; end")
  end
  threads = %w[B C].map { |c| Thread.new { answer { mod.const_get(c); :loaded } } }
  got = answer do
    Timeout.timeout(20) do
      2.times { $past.pop }
      # Both wait for each other, or neither does.
      Thread.pass until threads.all? { |t| t.status == "sleep" } || threads.none?(&:alive?)
      threads.any?(&:alive?) ? :deadlock : threads.map(&:value)
    end
  end
  threads.each(&:kill)
  puts "#{label}: #{got.inspect}"
end
["nested", "past it", "A::B"].each { |l| each_other(l, GET[l]) }
["const_defined?", "const_source_location", "defined?"].each { |l| each_other(l, ASK[l]) }
