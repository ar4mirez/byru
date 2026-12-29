# The same through `English`, `Regexp.last_match`, threads, fibers, Enumerators
# and `TOPLEVEL_BINDING` (#130).
require "English"
def clobber = ("zz" =~ /(z)/)
def slotted; "yy" =~ /(y)/; clobber; $1; end
def a; "q7" =~ /(\d)/; slotted; [$MATCH, $LAST_MATCH_INFO && $LAST_MATCH_INFO[1], $PREMATCH, $LAST_PAREN_MATCH]; end
p a
def b; "q8" =~ /(\d)/; Regexp.public_send(:last_match, 1); end
p b
def c; Thread.new { "a1" =~ /(\d)/; slotted; clobber; Thread.pass; [1].each { "b2" =~ /(\d)/ }; [$1, Thread.new { $1 }.value] }.value; end
p c
def d; "x1" =~ /(\d)/; f = Fiber.new { "a2" =~ /(\d)/; Fiber.yield; slotted; clobber; $1 }; f.resume; [f.resume, $1]; end
p d
def e; m = "x1".match(/(\d)/); g = Enumerator.new { |y| y << $1; "x5" =~ /(\d)/; slotted; y << $1 }; [g.next, g.next, $1, g.to_a]; end
p e
ts = 4.times.map { |i| Thread.new { 200.times.map { |k| "v#{i}#{k}" =~ /v(\d+)/; Thread.pass; slotted; $1 == "#{i}#{k}" }.all? } }
p ts.map(&:value)
def f; "x1" =~ /(\d)/; at = [1].lazy.map { "n9" =~ /(\d)/; $1 }.first; [at, $1]; end
p f
def g; catch(:x) { "x1" =~ /(\d)/; throw :x }; $1; end
p g
def h; x = "x1" =~ /(\d)/; begin; Integer("z"); rescue ArgumentError; "e2" =~ /(\d)/; end; $1; end
p h
tp = TOPLEVEL_BINDING
tp.eval('"t4" =~ /(\d)/'); slotted
p tp.eval("$1")
o = Object.new
def o.===(x) = (x =~ /(\d)/; true)
def i(o); "x1" =~ /(\d)/; case "c5" when o then $1 end; end
p i(o)
def j; "x1" =~ /(\d)/; %w[a3 b4].grep(/(\d)/) { $1 } + [$1]; end
p j
def k; %w[a3 b4].grep(/(\d)/); $1; end
p k
def l; %w[a3 b4].any?(/(\d)/); [$1, %w[a3 b4].find { |x| /b(\d)/ === x }, $1]; end
p l
def m; "a-b_c".tr("_", "-").gsub(/[a-z]/) { |c| c.gsub(/(.)/) { $1.upcase } + $& }; end
p m
def n; s = +"a1"; s[/(\d)/] = "z"; [$1, s, s.slice!(/(a)/), $1, "k=v" =~ /=/, $`, $']; end
p n
def q; "foo bar" !~ /(o+)/; [$1, ("foo" !~ /x/), $~]; end
p q
def r; :sym =~ /(y)/; [$1, :sym.match(/(m)/)[1], $1, :sym[/s/], $~[0]]; end
p r
def s; "ab".each_char.map { |c| c =~ /([ab])/ && $1 }; end
p s
def t; "x1y2".gsub(/([a-z])(\d)/, '\2\1'); [$1, $~.pre_match]; end
p t
def u; "x1y2".to_enum(:scan, /\d/).map { $~ && $~[0] }; end
p u
class Hk; def method_missing(n, *a) = (n.to_s =~ /(.)$/; a.each { clobber2 }; $1); def clobber2 = ("t0" =~ /(\d)/); def respond_to_missing?(*) = true; end
p Hk.new.abc(1), Hk.new.public_send(:xyz, 1, 2)
