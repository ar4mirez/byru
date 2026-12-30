# The visibility a method defined by name takes from the code that defines it:
# `attr_*`, `define_method` and `alias_method`, and a `def` after a bare
# `private` or `module_function`, by every route to them and from every kind of
# caller. Each case is a file of its own, run with `load` or `require`.
require "tmpdir"

ATTRS = {
  "attr_accessor" => ":a", "attr_reader" => ":b", "attr_writer" => ":c", "attr" => ":d",
  "define_method" => ":e, BODY", "define_method " => ":f, UNBOUND", "alias_method" => ":g, :orig"
}.freeze
class Base; def orig = nil; end
BODY = proc {}
UNBOUND = Base.instance_method(:orig)

# On the class the caller is in, `self`, or on one it is not.
ON_CLASS = {
  "direct" => "C.NAME(ARGS)", "send" => "C.send(:NAME, ARGS)", "__send__" => "C.__send__(:NAME, ARGS)",
  "public_send" => "C.public_send(:NAME, ARGS)", "Method#call" => "C.method(:NAME).call(ARGS)",
  "bind_call" => "C.method(:NAME).unbind.bind_call(C, ARGS)", "Method#to_proc" => "C.method(:NAME).to_proc.call(ARGS)",
  "Symbol#to_proc" => ":NAME.to_proc.call(C, ARGS)", "in a block" => "[1].each { C.send(:NAME, ARGS) }",
  "in a lambda" => "-> { C.NAME(ARGS) }.call", "class_eval" => "C.class_eval { NAME(ARGS) }",
  "class_eval, send" => "C.class_eval { send(:NAME, ARGS) }", "class_eval, private" => "C.class_eval { private; NAME(ARGS) }",
  "class_eval a string" => "C.class_eval('private; NAME(ARGS)')", "instance_eval" => "C.instance_eval { NAME(ARGS) }",
  "instance_eval, private" => "C.instance_eval { private; NAME(ARGS) }", "another class" => "D.send(:NAME, ARGS)"
}.freeze
ON_SELF = {
  "self" => "NAME(ARGS)", "self, send" => "send(:NAME, ARGS)", "self, public_send" => "public_send(:NAME, ARGS)",
  "self, Method#call" => "method(:NAME).call(ARGS)", "self, eval" => "eval('NAME(ARGS)')"
}.freeze
CALLERS = {
  "a class body" => "class C; %s; end",
  "a private body" => "class C; private; %s; end",
  "a protected body" => "class C; protected; %s; end",
  "a public body" => "class C; private; public; %s; end",
  "another private body" => "class Z; private; %s; end",
  "a module_function body" => "module Y; module_function; %s; end",
  "a singleton body" => "class C; class << self; private; %s; end; end",
  "a private body's block" => "class C; def self.go = yield; private; go { %s }; end",
  "an instance method" => "class C; private; def go; %s; end; public :go; end; C.new.go",
  "a module function" => "module Y; module_function; def go; %s; end; end; Y.go",
  "the top level" => "%s",
  "a top-level block" => "[1].each { %s }",
  "a top-level method" => "def top; %s; end; top",
  "a public top level" => "public; %s; private"
}.freeze
SELF_CALLERS = ["a class body", "a private body", "a protected body", "a public body", "another private body",
                "a module_function body", "a private body's block"].freeze

DIR = Dir.mktmpdir
$files = 0

def run_source(source, with = :load)
  $files += 1
  path = "#{DIR}/case#{$files}.rb"
  File.write(path, source)
  send(with, path)
  nil
rescue NoMethodError, NameError, TypeError => e
  e.class
end

def visibility(owner, name)
  %w[public protected private].find { |kind| owner.send("#{kind}_method_defined?", name, false) }
end

def fresh
  %i[C D Y Z].each { |name| Object.send(:remove_const, name) if Object.const_defined?(name) }
  Object.const_set(:C, Class.new(Base))
  Object.const_set(:D, Class.new(Base))
  Object.const_set(:Z, Class.new(Base))
  Object.const_set(:Y, Module.new { def orig = nil })
end

def defined_by(source, with)
  fresh
  error = run_source(source, with)
  found = [C, D, Z, Y].flat_map do |owner|
    [[owner, ""], [owner.singleton_class, "."]].flat_map do |place, dot|
      %i[a a= b c= d e f g].filter_map { |name| (kind = visibility(place, name)) && "#{owner}#{dot}#{kind}" }
    end
  end
  (found.uniq + [error]).compact.join("+")
end

CALLERS.each do |caller_name, body|
  routes = SELF_CALLERS.include?(caller_name) ? ON_CLASS.merge(ON_SELF) : ON_CLASS
  routes.each do |route, call|
    (caller_name.include?("top") ? %i[load require] : %i[load]).each do |with|
      answers = ATTRS.map do |name, args|
        defined_by(body % call.gsub("NAME", name.strip).gsub("ARGS", args), with)
      end
      puts "#{caller_name}, #{route}#{", required" if with == :require}: #{answers.join(" ")}"
    end
  end
end

puts "-- a bare private, protected, public and module_function"
BARE = {
  "direct" => "NAME", "send" => "send(:NAME)", "__send__" => "__send__(:NAME)", "Method#call" => "method(:NAME).call",
  "bind_call" => "method(:NAME).unbind.bind_call(self)", "Method#to_proc" => "method(:NAME).to_proc.call",
  "Symbol#to_proc" => ":NAME.to_proc.call(self)", "in a block" => "[1].each { NAME }", "in a lambda" => "-> { NAME }.call",
  "class_eval" => "T.class_eval { NAME }", "a string" => "eval('NAME')", "another module" => "U.send(:NAME)"
}.freeze
THEN = [
  "def z; end", "define_method(:z) {}", "method(:define_method).call(:z) {}", "attr_reader :z", "attr :z",
  "send(:attr_reader, :z)", "method(:attr_reader).call(:z)", "alias_method :z, :orig", "[1].each { def z; end }"
].freeze
%w[module class].each do |keyword|
  (%w[private protected public] + (keyword == "module" ? %w[module_function] : [])).each do |name|
    BARE.each do |route, call|
      answers = THEN.map do |definition|
        %i[T U].each { |constant| Object.send(:remove_const, constant) if Object.const_defined?(constant) }
        Object.const_set(:T, keyword == "module" ? Module.new : Class.new)
        Object.const_set(:U, Module.new)
        T.class_eval { def orig = nil }
        before = name == "public" ? "private; " : ""
        error = run_source("#{keyword} T; #{before}#{call.gsub("NAME", name)}; #{definition}; end")
        "#{visibility(T, :z)}#{"+singleton" if T.singleton_class.method_defined?(:z, false)}#{error}"
      end
      puts "#{keyword} #{name}, #{route}: #{answers.join(" ")}"
    end
  end
end

puts "-- Object, hooks and names converted with to_str"
Object.send(:attr_accessor, :o1)
Object.send(:define_method, :o2) {}
[1].each { Object.define_method(:o3) {} }
class Object; private; attr_reader :o4; end
p(%i[o1 o2 o3 o4].map { |name| visibility(Object, name) })
class Hooked
  def self.method_added(name) = (@seen ||= []) << [name, private_method_defined?(name)]
  private
  attr_accessor :h1
  send(:attr_reader, :h2)
  p @seen
end
class Named
  name = Object.new
  def name.to_str = "named"
  private
  attr_reader name
end
p visibility(Named, :named)
class Macro
  private
  def self.make(name) = attr_reader(name)
  make :made
  Inner = Struct.new(:field)
end
p visibility(Macro, :made), visibility(Macro::Inner, :field)

puts "-- blocks in a singleton body, which return past it"
def private_in(owner) = owner.private_instance_methods(false).sort
class Blocks
  class << self
    private
    [1].each { def in_each = nil }
    [1].each { [1].each { def nested = nil; attr_reader :reader; define_method(:defined) {} } }
    -> { def in_lambda = nil }.call
    proc { def in_proc = nil }.call
    [1].each { eval("def in_eval = nil") }
    public
    [1].each { def open = nil }
    [1].each { private; [1].each { def again = nil } }
    def after = nil
  end
  p private_in(singleton_class)
end
def opened_in_a_method(object)
  class << object
    private
    [1].each { def first = nil }
    def go = [1].each { def by_go = nil }
  end
  object.send(:go)
  private_in(object.singleton_class)
end
p opened_in_a_method(Object.new)
class Handed
  class << self
    private
    def make = proc { def made = nil }
  end
  class << self
    private
    Handed.send(:make).call
  end
  p private_in(singleton_class)
end
class Outside
  private
  class << self
    [1].each { def in_each = nil }
    -> { def in_lambda = nil }.call
  end
  p singleton_class.instance_methods(false).sort
end
Evaluated = Class.new
Evaluated.class_eval do
  [1].each { def open = nil; attr_reader :reader }
  -> { def in_lambda = nil }.call
  private
  [1].each { def hidden = nil }
end
p Evaluated.instance_methods(false).sort, private_in(Evaluated)
def evaluate(owner) = owner.class_eval { private; [1].each { def hidden = nil } }
Evaluated2 = Class.new
evaluate(Evaluated2)
p private_in(Evaluated2)

puts "-- eval strings"
def state(owner) = [private_in(owner), owner.singleton_methods.sort]
[
  "class T; eval('private; def a; end; attr_reader :b; [1].each { def c; end }'); def d; end; end",
  "module T; eval('module_function; def a; end; [1].each { def b; end }'); def c; end; end",
  "module T; eval('[1].each { module_function }; def a; end'); def b; end; end",
  "class T; eval('[1].each { private }; def a; end'); def b; end; end",
  "class T; private; eval('public; def a; end; [1].each { def b; end }'); def c; end; end",
  "class T; private; eval('def a; end; [1].each { def b; end; public }; def c; end'); def d; end; end",
  "eval('class T; private; def a; end; [1].each { def b; end; public }; def c; end; end')",
  "eval('class T; [1].each { private }; def a; end; eval(%q(public; def b; end)); def c; end; end')",
  "eval('class T; def self.go = [1].each { def a; end }; private; go; def b; end; end')",
  "class T; def self.go = proc { def a; end }; P = go; private; P.call; def b; end; end",
  "class T; [1].each { eval('private; def a; end'); def b; end }; def c; end; end"
].each do |source|
  Object.send(:remove_const, :T) if Object.const_defined?(:T)
  eval(source, TOPLEVEL_BINDING)
  puts "#{source}: #{state(T)}"
end

puts "-- every file has a default of its own"
IN_A_FILE = <<~'RUBY'
  def NAME_def = nil
  [1].each { def NAME_block = nil }
  -> { def NAME_lambda = nil }.call
  eval("def NAME_eval = nil; [1].each { def NAME_eval_block = nil }")
  [1].each { eval("def NAME_block_eval = nil") }
  self.class.send(:attr_reader, :NAME_attr)
  self.class.send(:define_method, :NAME_define) {}
RUBY
def in_a_file(name) = IN_A_FILE.gsub("NAME", name)
def written(name, source) = "#{DIR}/#{name}.rb".tap { |path| File.write(path, source) }
def defined_in(*names)
  names.each do |name|
    found = %w[def block lambda eval eval_block block_eval attr define].map do |kind|
      visibility(Object, "#{name}_#{kind}") || visibility(singleton_class, "#{name}_#{kind}")&.prepend(".")
    end
    puts "#{name}: #{found.map(&:inspect).join(" ")}"
  end
end
{ "require" => "require %p", "load" => "load %p" }.each do |how, call|
  inner = written("#{how}_inner", in_a_file("#{how}_inner"))
  load written("#{how}_outer", "public\n#{call % inner}\n#{in_a_file("#{how}_outer")}")
  setter = written("#{how}_setter", "public\n[1].each { public }\n#{in_a_file("#{how}_setter")}")
  load written("#{how}_after", "#{call % setter}\n#{in_a_file("#{how}_after")}")
  load written("#{how}_later", in_a_file("#{how}_later"))
  defined_in(*%w[inner outer setter after later].map { |file| "#{how}_#{file}" })
end
wrapped = written("wrapped", "def wrapped = nil\np private_methods.include?(:wrapped)")
load written("wraps", "public\nload #{wrapped.inspect}, true\n#{in_a_file("wraps")}")
defined_in("wraps")

puts "-- a block called from another file"
caller = written("caller", "$hook.call\ndef by_caller = nil")
load written("block_public", "public\n$hook = proc { def from_block = nil }\nload #{caller.inspect}")
p visibility(Object, :from_block), visibility(Object, :by_caller)
load written("lambda_public", "public\n$hook = -> { def from_lambda = nil }\nload #{caller.inspect}")
p visibility(Object, :from_lambda), visibility(Object, :by_caller)
load written("block_sets", "$hook = proc { public }\nload #{caller.inspect}\ndef after_hook = nil")
p visibility(Object, :by_caller), visibility(Object, :after_hook)
class T; end
class T
  $hook = proc { def from_string = nil }
  private
  eval("public; $hook.call; def in_string = nil")
  p visibility(T, :from_string), visibility(T, :in_string)
end

puts "-- a block called after its file has finished"
load written("finished_public", "public\n$hook = -> { def from_finished = nil }")
$hook.call
p visibility(Object, :from_finished)
public
load written("finished_sets", "$hook = proc { public }\n$nested = proc { [1].each { public } }")
private
$hook.call
def after_finished = nil
$nested.call
def after_nested = nil
p visibility(Object, :after_finished), visibility(Object, :after_nested)
public
load written("finished_hides", "$hook = -> { private }")
$hook.call
def after_hidden = nil
private
p visibility(Object, :after_hidden)
class T
  $hook = eval("proc { private }")
  $hook.call
  def after_string = nil
  p visibility(T, :after_string)
end
