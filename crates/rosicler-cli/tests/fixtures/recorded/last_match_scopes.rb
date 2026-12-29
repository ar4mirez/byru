# `$~` and what is read off it belong to the method the match was made in and
# the blocks written there, not to one it called (#130).
def t(n) = (puts "#{n}: #{yield.inspect}"; nil)
def clobber = ("zz" =~ /(z)/)
def a; "q7" =~ /(\d)/; clobber; [$1, $~ && $~[0], $&, $`, $', $+, defined?($1), Regexp.last_match(1)]; end
t(:called) { a }
def b; "q7" =~ /(\d)/; [1].each { clobber; "w8" =~ /(\d)/ }; $1; end
t(:block_shares) { b }
def c = (x = nil; pr = proc { x }; x = ("k5" =~ /(\d)/; proc { $1 }); clobber; x.call)
t(:closure) { c }
def d = ("a1b2".gsub(/\d/) { clobber; ($&.to_i + 1).to_s })
t(:gsub) { d }
def e; "a1b2".scan(/(\d)/) { clobber; puts $1 }; $~ && $~[0]; end
t(:scan) { e }
def f; "x1" =~ /(\d)/; eval("clobber; $1"); end
t(:eval_reads) { f }
def g; eval('"x3" =~ /(\d)/'); clobber; $1; end
t(:eval_sets) { g }
def h; "x4" =~ /(\d)/; bd = binding; clobber; [bd.eval("$1"), bd.local_variables, local_variables]; end
t(:binding) { h }
def i; "x1" =~ /(\d)/; Thread.new { r = [$1]; "y2" =~ /(\d)/; clobber; r << $1; r }.value + [$1]; end
t(:thread) { i }
def j; "x1" =~ /(\d)/; fb = Fiber.new { r = [$1]; "y2" =~ /(\d)/; Fiber.yield r; Fiber.yield [$1] }; r = fb.resume; "z3" =~ /(\d)/; r + fb.resume + [$1]; end
t(:fiber) { j }
def k; case "x9" when /x(\d)/ then clobber; $1 end; end
t(:case) { k }
def l; if /(?<nm>\w)(\d)?/ =~ "u6" then clobber; [nm, $~[:nm]] end; end
t(:named) { l }
def m; $~ = /(b)/.match("abc"); clobber; r = $1; $~ = nil; [r, $1, $~]; end
t(:assign) { m }
def n; "x1".match?(/(\d)/); $~; end
t(:match_p) { n }
def o; "x1" =~ /(\d)/; "x1".match?(/x/); "x5"[/(\d)/]; $1; end
t(:index) { o }
def q; "x1" =~ /(\d)/; "zz" =~ /9/; [$~, $1]; end
t(:fails) { q }
define_method(:r1) { "x8" =~ /(\d)/; clobber; $1 } rescue self.class.define_method(:r1) { "x8" =~ /(\d)/; clobber; $1 }
t(:define_method) { r1 }
t(:shared_by_dm) { $1 }
class Kx; "x2" =~ /(\d)/; Object.new.send(:clobber); V = $1; end
t(:class_body) { Kx::V }
def s1 = ("x1" =~ /(\d)/; %w[a1 b2].map { |v| v[/\d/]; $~[0] } + [$~[0]])
t(:map) { s1 }
def s2; "x1" =~ /(\d)/; loop { clobber; break }; $1; ensure clobber; end
t(:loop) { s2 }
def s3; "x1" =~ /(\d)/; raise "z"; rescue => ex; clobber; $1; end
t(:rescue) { s3 }
def s4(&b) = "a1b2".gsub(/\d/, &b)
def s5; "h7" =~ /(\d)/; s4 { $1.to_s + "." }; end
t(:foreign_block) { s5 }
def s6; "x1" =~ /(\d)/; for z in [1] do clobber; "y6" =~ /(\d)/ end; $1; end
t(:for) { s6 }
def s7(x = ("o3" =~ /(\d)/; clobber; $1)) = [x, $1]
t(:default) { s7 }
def s8; "a,b".split(/(,)/); "a-b".partition(/-/); [$~ && $~[0]]; end
t(:partition) { s8 }
def s9; "abc".sub!(/(b)/, "x"); "abc".start_with?(/(a)/); "xay".index(/(a)/); [$1, $~.pre_match]; end
t(:index2) { s9 }
def u1; "x1" =~ /(\d)/; "z2".then { _1 =~ /(\d)/ }; [$1]; end
t(:then_) { u1 }
def u2; "x1" =~ /(\d)/; "z2".send(:=~, /(\d)/); a = [$1]; /(\d)/.method(:match).call("z3"); a + [$1]; end
t(:send) { u2 }
def u3; e = Enumerator.new { |y| "x1" =~ /(\d)/; y << $1; clobber; y << $1 }; [e.next, e.next, $1]; end
t(:enumerator) { u3 }
def u4(n) = (n == 0 ? nil : ("v#{n}" =~ /(\d)/; u4(n - 1); $1))
t(:recursion) { u4(3) }
def u5; "x1" =~ /(\d)/; 200_000.times.each_slice(50_000) { GC.start; Array.new(50) { "s" * 50 } }; clobber; GC.start; $1; end
t(:gc) { u5 }
def u6; %w[a1 b2].each_with_object([]) { |v, acc| acc << $1 if v =~ /(\d)/ }; end
t(:ewo) { u6 }
def u7; "x1" =~ /(\d)/; Object.new.instance_eval { clobber rescue 0; $1 }; end
t(:instance_eval) { u7 }
def u8; pr = proc { |s| s =~ /(\d)/; $1 }; "x1" =~ /(\d)/; [pr.("m2"), $1, Thread.new { pr.("m3"); $1 }.value, $1]; end
t(:proc_in_thread) { u8 }
"top5" =~ /(\d)/; a; b
t(:top) { $1 }
p local_variables, binding.local_variables
