# A constant named in a module's body, or asked of a module, is found through a
# module included into `Object`; and a module whose methods are undefined, or
# forwarded, still has its `const_missing` called (#130).
module Ace; module Base; class Case; class Dice; end; end; end; class Gas; include Base; end; end
class Object
  module Addtl; class Case; class Dice; end; end; end
  include Addtl
end
module M
  def go = Case::Dice
  def self.t = Case
end
class C; include M; end
def try; yield; rescue NameError => e; "#{e.class}: #{e.message}"; end
p try { C.new.go }
p try { M.t }
p try { M.const_get(:Case) }
p try { M::Case }
p try { Object::Case }
p try { Object.const_get("Case::Dice") }
p try { M.module_eval("Case") }
p try { M.const_defined?(:Case) }
p try { M.const_defined?(:String) }
p try { M.const_source_location(:Case) }
class CM < Module
  def self.new(*a, **o, &b)
    object = super
    object
  end
  def initialize(t) = @t = t
  def const_missing(name) = @t.const_get(name)
  instance_methods.each { |m| undef_method m unless /^__|^object_id$|^const_missing$|^instance_/.match?(m) }
end
module Foo; BAR = 5; end
x = CM.new(Foo)
p((x::BAR rescue $!))
p((x::NOPE rescue $!.message))
class CM2 < Module; def const_missing(n) = [:cm, n]; end
p CM2.new::ZIP
class Forwarder < Module
  def initialize(target) = @target = target
  instance_methods.each { |m| undef_method m unless /^__|^object_id$|^const_missing$|^instance_/.match?(m) }
  private
    def method_missing(name, ...) = @target.__send__(name, ...)
    def const_missing(name) = [:missing, name, @target.name]
end
class Replacement; HERE = 1; end
Old = Forwarder.new(Replacement)
p Old::HERE, Old::Deep
