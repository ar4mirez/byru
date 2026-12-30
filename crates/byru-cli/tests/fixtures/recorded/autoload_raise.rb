# An autoload whose file raises, or is left some other way, before the
# constant, inside its body and after it: what the name is then, and what
# `remove_const`, a second reference, `require`, an assignment and a second
# `autoload` do to it, on `Object` and in a module, and from other threads.
require "tmpdir"
$stderr = $stdout
DIR = Dir.mktmpdir

def show(label)
  answer = begin
    yield.inspect
  rescue Exception => e
    # CRuby leaves `Object::` out of what `Object.const_get` says.
    "#{e.class}: #{e.message.lines.first&.chomp}".sub("constant Object::", "constant ")
  end
  puts "#{label}: #{answer.gsub(DIR, "DIR").gsub(__FILE__, "FILE").gsub(/0x\h+/, "XX")}"
end

def state(owner, name)
  [owner.autoload?(name), owner.const_defined?(name, false), owner.constants(false).include?(name),
   owner.const_source_location(name)]
end

# Registers `name` on `owner`, for a file with `source`.
def register(name, source, owner = Object)
  path = "#{DIR}/#{name.downcase}.rb"
  File.write(path, source)
  owner.autoload(name.to_sym, path)
  path
end

module Space; end
FILES = {
  "raise before" => "$runs += 1\nraise 'x' if $fail\nKEYWORD NAME; def self.v = 1; end\n",
  "raise inside" => "$runs += 1\nKEYWORD NAME\n  define_singleton_method(:\"run\#{$runs}\") {}\n  raise 'x' if $fail\nend\n",
  "raise after" => "$runs += 1\nKEYWORD NAME\n  define_singleton_method(:\"run\#{$runs}\") {}\nend\nraise 'x' if $fail\n",
  "throw inside" => "$runs += 1\nKEYWORD NAME; throw :out if $fail; end\n",
  "exit inside" => "$runs += 1\nKEYWORD NAME; exit if $fail; end\n",
  "no definition" => "$runs += 1\nraise 'x' if $fail\n"
}.freeze
THEN = {
  "again, raising" => ->(owner, name, _) { show("  again") { catch(:out) { owner.const_get(name) } } },
  "again" => ->(owner, name, _) { $fail = false; show("  again") { owner.const_get(name).singleton_methods.sort } },
  "remove" => lambda do |owner, name, path|
    show("  remove_const") { owner.send(:remove_const, name) }
    show("  state") { state(owner, name) }
    show("  remove_const again") { owner.send(:remove_const, name) }
    $fail = false
    show("  autoload") { owner.autoload(name, path) }
    show("  state") { state(owner, name) }
    show("  get") { owner.const_get(name).singleton_methods.sort }
    show("  state") { state(owner, name) }
    show("  remove_const") { owner.send(:remove_const, name).class }
  end,
  # A plain `class`: CRuby refuses a `module` whose autoload defines nothing.
  "class" => ->(_, name, _) { next if $keyword == "module"; $fail = false; show("  class") { eval("#{$keyword} #{$prefix}#{name}; self; end").class } },
  "assign" => lambda do |owner, name, _|
    show("  const_set") { owner.const_set(name, 5) }
    show("  state") { state(owner, name) }
    show("  remove_const") { owner.send(:remove_const, name) }
  end,
  "autoload again" => lambda do |owner, name, path|
    show("  autoload") { owner.autoload(name, path) }
    $fail = false
    show("  get") { owner.const_get(name).singleton_methods.sort }
  end
}.freeze
count = 0
[["class", Object], ["class", Space], ["module", Space]].each do |keyword, owner|
  FILES.each do |file, source|
    THEN.each do |label, action|
      name = :"K#{count += 1}"
      $keyword = keyword
      $prefix = owner == Space ? "Space::" : ""
      $fail = true
      $runs = 0
      path = register(name.to_s, source.gsub("KEYWORD NAME", "#{keyword} #{$prefix}#{name}"), owner)
      puts "#{keyword} on #{owner}, #{file}, then #{label}"
      show("  first") { catch(:out) { owner.const_get(name) } }
      show("  state") { state(owner, name) }
      action.call(owner, name, path)
      show("  state") { state(owner, name) }
      puts "  runs: #{$runs}"
    end
  end
end

puts "-- a require of the file after a load that raised"
[["A1", ""], ["A2", "raise 'x' if $fail"], ["Space::A3", ""], ["Space::A4", "raise 'x' if $fail"]].each do |name, after|
  owner = name.start_with?("Space") ? Space : Object
  constant = name.split("::").last.to_sym
  inside = after.empty? ? "raise 'x' if $fail" : ""
  $fail = true
  path = register(constant.to_s, "class #{name}; #{inside}; end; #{after}", owner)
  show("first") { owner.const_get(constant) }
  show("require, raising") { require path }
  show("state") { state(owner, constant) }
  $fail = false
  show("require") { require path }
  show("state") { state(owner, constant) }
  show("remove") { [owner.send(:remove_const, constant), state(owner, constant)] }
end

puts "-- values, and what the file sees"
register("Twice", "Twice = 1\nTwice = 2\n")
show("assigned twice") { Twice }
$fail = true
register("Seen", "$seen = defined?(Seen) && [Seen, Object.autoload?(:Seen), Object.const_source_location(:Seen)]\n" \
                 "Seen = $fail ? 1 : 2\nraise 'x' if $fail\n")
show("first") { Seen }
show("saw") { $seen }
$fail = false
show("second") { Seen }
show("saw") { $seen }
$fail = true
register("Mismatch", "class Mismatch < ($fail ? String : Array); raise 'x' if $fail; end")
show("superclass") { Mismatch }
$fail = false
show("superclass changed") { Mismatch }
$fail = true
register("Hidden", "class Hidden; end\nObject.private_constant :Hidden\nraise 'x' if $fail\n")
show("private") { Hidden }
$fail = false
show("private again") { Hidden }
show("private, qualified") { Object::Hidden }

puts "-- two constants in one file"
$fail = true
path = register("One", "class One; end\nclass Two; raise 'x' if $fail; end\n")
autoload :Two, path
show("one") { One }
show("states") { [state(Object, :One), state(Object, :Two)] }
show("remove one") { [Object.send(:remove_const, :One), Object.const_defined?(:One), Object.autoload?(:Two)] }
$fail = false
show("both") { [Two, One] }

puts "-- nested"
$fail = true
File.write("#{DIR}/inner.rb", "class Outer\n  class Inner; raise 'inner' if $fail; end\nend\n")
register("Outer", "class Outer; autoload :Inner, '#{DIR}/inner.rb'; Inner.name; end")
show("inner raises") { Outer }
show("outer") { state(Object, :Outer) }
$fail = false
show("again") { [Outer, Outer::Inner, Outer.autoload?(:Inner), Object.autoload?(:Outer)] }
$fail = true
File.write("#{DIR}/part.rb", "class Whole\n  class Part; end\nend\n")
register("Whole", "class Whole; autoload :Part, '#{DIR}/part.rb'; Part.name; raise 'outer' if $fail; end")
show("outer raises") { Whole }
show("remove") { [Object.send(:remove_const, :Whole), state(Object, :Whole)] }
$fail = true
register("Space2", "module Space2; class Deep; raise 'x' if $fail; end; end")
show("deep") { Space2::Deep }
show("remove") { [Object.send(:remove_const, :Space2), state(Object, :Space2)] }

puts "-- not through a reference"
register("Rescued", "class Rescued; begin; raise 'x'; rescue; end; end")
show("rescued in the file") { [Rescued, Object.autoload?(:Rescued)] }
File.write("#{DIR}/plain.rb", "class Plain; raise 'x'; end")
show("no autoload") { require "#{DIR}/plain.rb" }
show("remove") { [Object.send(:remove_const, :Plain), state(Object, :Plain)] }
path = register("Required", "class Required; raise 'x' if $fail; end")
show("require") { require path }
show("state") { state(Object, :Required) }
show("remove") { [Object.send(:remove_const, :Required), state(Object, :Required)] }

puts "-- assigned before the file has loaded"
register("Given", "$given = true; class Given; end")
Given = Class.new
show("assigned") { [Object.autoload?(:Given), Object.const_defined?(:Given), defined?($given)] }
class Given; end
show("reopened") { defined?($given) }
show("removed") { [Object.send(:remove_const, :Given).class, Object.const_defined?(:Given), Object.autoload?(:Given)] }

puts "-- inherited and singleton"
class Parent; end
class Child < Parent; def self.go = Kid; end
$fail = true
register("Kid", "class Parent; class Kid; raise 'x' if $fail; end; end", Parent)
show("lexical") { Child.go }
show("states") { [Child.autoload?(:Kid), Child.autoload?(:Kid, false), Child.const_defined?(:Kid)] }
show("remove from the child") { Child.send(:remove_const, :Kid) }
show("remove") { [Parent.send(:remove_const, :Kid), Child.const_defined?(:Kid)] }

puts "-- threads"
$fail = true
$runs = 0
$started = Queue.new
register("Shared", "$runs += 1; class Shared; $started << 1; sleep 0.05; raise 'x' if $fail; end")
show("in a thread") { Thread.new { begin; Shared; rescue => e; e.message; end }.value }
show("here") { state(Object, :Shared) }
$started.clear
show("while it runs") do
  thread = Thread.new { begin; Shared; rescue => e; e.message; end }
  $started.pop
  during = state(Object, :Shared)
  [during, thread.value]
end
$fail = false
show("again") { [Thread.new { Shared }.value.equal?(Shared), $runs] }
$runs = 0
register("Raced", "$runs += 1; class Raced; sleep 0.05; raise 'x' if $runs == 1; end")
show("two threads") do
  2.times.map { Thread.new { begin; Raced.name; rescue => e; e.message; end } }.map(&:value).sort + [$runs]
end
show("remove") { [Object.send(:remove_const, :Raced), state(Object, :Raced)] }
