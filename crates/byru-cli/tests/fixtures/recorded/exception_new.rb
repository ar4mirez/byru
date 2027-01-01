# `new` and `raise` of exception classes: each kind of message, classes with an
# `initialize` of their own, and `Exception` changed by a program (#131).
$n = 0
def t; r = begin; yield.inspect; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end; puts "#{$n += 1} #{r.gsub(/0x\h+/, "0xX")}"; end
class S; def to_s = "S!"; end
class E1 < StandardError; end
class E2 < StandardError; def initialize(a = "dflt"); @a = a; super("<#{a}>"); end; attr_reader :a; end
class E3 < StandardError; def message = "msg"; end
class E4 < StandardError; def to_s = "tos"; end
class E5 < StandardError; def initialize(a, b) = (@a = a; super); end
class E6 < StandardError; def initialize(*) = nil; end
class E7 < StandardError; def initialize(k:) = super("k#{k}"); end
ALL = [Exception, StandardError, ArgumentError, RuntimeError, E1, E2, E3, E4, E6, KeyError, NameError, NoMethodError, FrozenError, SystemExit, StopIteration, IOError, LoadError, SyntaxError, Errno::ENOENT, LocalJumpError, NoMatchingPatternKeyError, FloatDomainError]
ALL.each do |k|
  t { e = k.new; [k, e.message, e.to_s, e.inspect, e.backtrace, e.cause, e.backtrace_locations] }
  t { s = "a"; e = k.new(s); [e.message, e.message.equal?(s), e.inspect, e.full_message(highlight: false)] }
  t { e = k.new(nil); k == SyntaxError ? 0 : [e.message, e.inspect] }
  t { e = k.exception("q"); [e.class, e.message] }
  t { begin; raise k; rescue Exception => e; [e.class, e.message, e.backtrace.size > 0, e.cause]; end }
  t { begin; raise k, "m"; rescue Exception => e; [e.class, e.message, e.full_message(highlight: false, order: :top).lines.first[/\(.*/]]; end }
  t { begin; raise k.new("i"), "m"; rescue Exception => e; [e.class, e.message]; end }
  t { e = k.new("z"); f = e.exception("y"); [f.class, f.message, f.equal?(e), e.exception.equal?(e), Marshal.load(Marshal.dump(e)).message, e == k.new("z"), e.dup.message, e.clone.message] }
end
t { ArgumentError.new(:sym).message }
t { ArgumentError.new(4).message }
t { ArgumentError.new(S.new).message }
t { ArgumentError.new([1]).message }
t { ArgumentError.new(false).message }
t { ArgumentError.new(1, 2) }
t { ArgumentError.new("1", "2") }
t { ArgumentError.new(nil, nil, nil) }
t { E5.new(1, 2) }
t { E5.new(1) }
t { E7.new(k: 1).message }
t { E7.new }
t { raise E7 }
t { raise E7.new(k: 3) }
t { raise E2 }
t { raise E2, 5 }
t { raise E6 }
t { raise E6, "x" }
t { ArgumentError.new(a: 1).message }
t { ArgumentError.new("a", b: 1).message }
t { ArgumentError.new(**{}).message }
t { ArgumentError.new { }.message }
t { raise ArgumentError.new("x"), cause: nil }
t { raise ArgumentError, "m", ["l1", "l2"] }
t { begin; raise ArgumentError, "m", ["l1", "l2"]; rescue => e; e.backtrace; end }
t { KeyError.new("m", receiver: 1, key: 2).then { |e| [e.receiver, e.key, e.message] } }
t { KeyError.new("m").key }
t { NameError.new("m", :n, receiver: 3).then { |e| [e.name, e.receiver] } }
t { NameError.new("m").receiver }
t { NoMethodError.new("m", :n, [1]).args }
t { FrozenError.new("m", receiver: 5).receiver }
t { SystemExit.new(3, "z").then { |e| [e.status, e.message, e.success?] } }
t { SystemExit.new(true).status }
t { Interrupt.new.message }
t { Interrupt.new("x").message }
t { SignalException.new("INT").signo }
t { SignalException.new }
t { SystemCallError.new("x", 2).class }
t { SystemCallError.new(2).message }
t { Errno::ENOENT.new("a", "b").message }
t { s = "fr".freeze; ArgumentError.new(s).message.frozen? }
t { s = +"mut"; e = ArgumentError.new(s); s << "ed"; e.message }
t { ArgumentError.new("\xff".b).message.encoding }
t { ArgumentError.new("é".encode("UTF-16LE")).message.encoding }
class Str2 < String; end
t { ArgumentError.new(Str2.new("k")).message.class }
t { begin; begin; raise "a"; rescue; raise ArgumentError.new("b"); end; rescue => e; [e.cause.message, e.cause.class]; end }
t { begin; begin; raise "a"; rescue; raise E2, "b"; end; rescue => e; [e.cause.message, e.message, e.a]; end }
t { Exception.allocate.message }
t { E1.allocate.message }
t { E2.allocate.message }
t { E1.allocate.instance_variables }
t { E1.new.frozen? }
t { E1.method(:exception).owner }
t { E1.new("a").detailed_message }
t { E2.new.detailed_message(highlight: false) }
t { Class.new(StandardError).new.message[/#<Class/] }
t { Class.new(StandardError).new("a").message }
t { Class.new(StandardError) { def initialize = super("in") }.new.message }
t { ArgumentError.dup.new("a").message }
t { E2.dup.new("a").message }
t { def (c = Class.new(StandardError)).new(*a) = [:mine, a]; c.new(1) }
t { c = Class.new(StandardError) { class << self; private :new; end }; c.new }
t { c = Class.new(StandardError) { undef_method :initialize }; c.new }
t { c = Class.new(StandardError) { undef_method :initialize }; raise c }
# reopened, after use
module Note; def initialize(*a) = (super; @note = 1); attr_reader :note; end
t { E1.new("a"); E1.include(Note); e = E1.new("b"); [e.message, e.note] }
t { begin; raise E1, "r"; rescue => e; [e.message, e.note]; end }
module Loud; def message = super.upcase; end
t { a = IOError.new("x"); Exception.include(Loud); [a.message, IOError.new("x").message] }
t { a = IOError.new("x"); Exception.prepend(Loud); [a.message, IOError.new("x").message] }
module Cnt; def initialize(*a) = (super; ($cnt ||= []) << self.class); end
t { Exception.prepend(Cnt); [IOError.new("x").message, IOError.new.message, (raise TypeError, "t" rescue $!.message), $cnt] }
t { $cnt = []; begin; raise TypeError; rescue => e; end; [e.message, $cnt] }
module Cnt; remove_method :initialize; end
class Exception; def initialize(m = nil) = (@mine = m); def to_s = "own#{@mine.inspect}"; end
t { [RangeError.new("x").to_s, RangeError.new.to_s, RangeError.new(4).instance_variables] }
t { raise RangeError, "via" }
t { raise RangeError }
t { raise E1, "v" }
