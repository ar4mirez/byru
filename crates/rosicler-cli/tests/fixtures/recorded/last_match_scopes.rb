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

# What a method CRuby writes in C matches for its own work is not its caller's
# to see, and what `sub` and its kin match is.
def after(code) = eval("def after_it; \"x1\" =~ /(\\d)/; (#{code}); [$1, $~ && $~[0]]; end; after_it")
require "bigdecimal"
require "date"
require "json"
require "pathname"
require "prism"
require "stringio"
require "strscan"
require "zlib"
[
  'File.basename("a/b//")', 'File.basename("a/b.rb", ".*")', 'File.dirname("//a//b/")', 'File.dirname("a/b/c", 2)',
  'File.extname("a/.b.rb")', 'File.join("a/", "/b")', 'File.join("a//", "//b")', 'File.expand_path("a/../b/", "/c")',
  'File.absolute_path("//a/./b")',
  'Date.parse("3rd Feb 2001 10:20:30 pm EST")', 'Date.parse("sat aug 28 02:55:00 bc 5")', 'Date.parse("H13.02.03")',
  'Date.parse("20010203T040506+0900")', 'Date._parse("nothing")', 'Date.strptime("2001-02-03 pm +09:00", "%Y-%m-%d %p %z")',
  'DateTime.strptime("10 eastern standard time", "%H %Z")', 'Date.iso8601("2001-W05-6")', 'Date._iso8601("x")',
  'Date.rfc3339("2001-02-03T04:05:06+07:00")', 'Date.xmlschema("2001-02")', 'Date.rfc2822("Sat, 3 Feb 2001 00:00:00 +0000")',
  'Date.httpdate("Sat, 03 Feb 2001 00:00:00 GMT")', 'Date.jisx0301("H13.02.03")', 'Date.new(2001, 2, 3).strftime("%_010Y")',
  'DateTime.parse("2001-02-03 04:05:06.7 gmt+9,5")',
  '"%a" % 1.5', '"%A" % 0.1', 'Marshal.dump(1.5)', 'Marshal.dump(0.001)', 'Float("0x1p3")', 'Float("0x0.08p1")', 'Float("1.5")',
  'StringIO.new("a\n\n\nb").gets("", chomp: true)', 'StringIO.new("a\nb").each_line(chomp: true).to_a',
  'StringScanner.new("-0x1f").scan_integer(base: 16)', 'StringScanner.new("ab").scan(/a/)',
  'BigDecimal("1234567.891")', 'BigDecimal("1234567.891").to_s("3F")', 'BigDecimal("1234567.891").to_s("3E")',
  'Pathname("a/b/").cleanpath(true)', 'Pathname("a//b//").children rescue 0', 'Pathname("/a/b/") <=> Pathname("c")',
  'Pathname("a/b/").relative_path_from("a")', 'Pathname("//").send(:del_trailing_separator, "//")', 'Pathname("a.b").sub_ext(".c")',
  '"a\r\nb\r".encode(universal_newline: true)', '"a\n".encode(crlf_newline: true)', '"a\n".encode(cr_newline: true)',
  '"a b".split', '"\xff1b".split(/1/) rescue 0', '"b".unicode_normalize', '"a".match?(/a/)',
  '"1/3".to_r', 'Complex("1+2i")', 'Time.new("2000-01-02 03:04:05")', ':"a b".inspect', '%w[a b].grep(/a/)',
  'JSON.parse("{\"%a\":1,\"%a\":2}", allow_duplicate_key: false) rescue 0', 'JSON.generate("a" => 1.5)',
  'Prism.parse("1", version: "3.4.0")', 'Prism.parse("1", version: "4.0")',
  'Zlib::GzipReader.wrap(StringIO.new(Zlib.gzip("a")), encoding: "BOM|utf-8:utf-8", &:read) rescue 0',
  '"b2".sub(/(\d)/, "")', '"b2".sub("z", "")', '"b2c3".gsub(/(\d)/, "")', '"b2".dup.sub!(/9/, "")', '"b2c3".dup.gsub!(/(\d)/, "")',
  '"b2c3".scan(/(\d)/)', '"b2" =~ /(\d)/', '"b2".match(/(\d)/)', '/(\d)/.match("b2")', '/(\d)/ === "b2"', '"b2"[/(\d)/]',
  '"b2".slice(/(\d)/)', '"b2".dup.slice!(/(\d)/)', '"b2".index(/(\d)/)', '"b2c3".rindex(/(\d)/)', '"b2".byteindex(/(\d)/)',
  '"b2".partition(/(\d)/)', '"b2c3".rpartition(/(\d)/)', '"2b".start_with?(/(\d)/)', '%w[b2 c].grep(/(\d)/) { }',
  'Pathname("b2").sub(/(\d)/, "")', 'Pathname("b2").sub(/(\d)/) { $1 + "!" }', 'Pathname("b2").sub("z") { "" }',
].each { |code| puts "#{code}: #{after(code).inspect}" }
def pathname_sub(&block) = Pathname("ab/c").sub(/(b)/, &block)
def v1; "x1" =~ /(\d)/; [pathname_sub { $1 }, $1]; end
t(:pathname_foreign_block) { v1 }

# `global_variables` lists `$1` and the rest from its caller's match.
def v2; "ab" =~ /(a)(b)/; clobber; global_variables.include?(:$2); end
t(:global_variables) { v2 }
def v3; "a" =~ /a/; "ab".then { it =~ /(a)(b)/ }; [Kernel.global_variables.include?(:$2), global_variables.include?(:$3)]; end
t(:global_variables_block) { v3 }

# Where the match a method leaves is not simply its first: out of range, none,
# after a block that matched, and at each piece of a `split`.
class OwnCase < Regexp; def ===(other) = other == "c"; end
ONE_CASE = Regexp.new("q")
def ONE_CASE.===(other) = other == "b"
<<'CODE'.lines(chomp: true).each { |code| puts "#{code}: #{after("r = (#{code}); print r.inspect, ' '").inspect}" }
%w[a b c].slice_before(/(b)/).to_a
%w[a b c].slice_after(/(b)/).to_a
%w[a b c].lazy.slice_before(/(b)/).to_a
%w[a b c].slice_before { |x| x =~ /(b)/ }.to_a
%w[a b c].slice_before(/(b)/).map { $1 }
%w[a b c].slice_before(->(x) { x =~ /(b)/ }).to_a
%w[a b c].slice_before("b").to_a
%w[a b c].slice_before(OwnCase.new("b")).to_a
%w[a b c].slice_after(OwnCase.new("b")).to_a
%w[a b c].slice_before(ONE_CASE).to_a
%w[a b c].grep(OwnCase.new("b"))
%w[a b c].grep_v(ONE_CASE)
%w[a b c].lazy.grep(/(b)/) { $1 }.to_a
%w[a b c].lazy.grep(ONE_CASE).to_a
%w[a b c].lazy.grep(/(b)/).map { $1 }.to_a
%w[a b c].lazy.grep(/(b)/).map { $1 }.first(1)
%w[a b c].lazy.grep_v(/(b)/).map { $1 }.to_a
[proc { }, %w[a b].lazy.grep(/(b)/).to_a].last
[proc { }, %w[a b].lazy.grep(/(b)/).first(1)].last
"b2c3".rindex(/(\d)/, 2)
"b2c3".rindex(/(\d)/, 99)
"b2c3".rindex(/(\d)/, -9)
"b2c3".rindex(/9/)
"b2c3".rindex("2", -9)
"".rindex(/(\d)/, -1)
"b2".freeze.rindex(/(\d)/, -9)
"b2c3".byteindex(/(\d)/)
"b2c3".byteindex(/(\d)/, 9)
"b2c3".byteindex(/(\d)/, -9)
"b2c3".byteindex(/9/)
"b2c3".byteindex("2", 9)
"".byteindex(/(\d)/, 1)
"b2c3".byterindex(/(\d)/)
"b2c3".byterindex(/(\d)/, -9)
"b2c3".byterindex(/9/)
"b2c3".byterindex("2", -9)
"".byterindex(/(\d)/, -1)
"b2".sub(/(\d)/) { "7" =~ /(7)/; "z" }
"b2".sub(/(\d)/) { "7" =~ /9/; "z" }
"b2".sub(/(\d)/) { $1 + "!" }
"b2".sub(/9/) { "z" }
"".sub(/(\d)/) { "z" }
"b2".freeze.sub("2") { "7" =~ /(7)/; "z" }
"b2".sub(/(\d)/, Hash.new { "7" =~ /(7)/; "z" })
"b2".dup.sub!(/(\d)/) { "7" =~ /(7)/; "z" }
"b2".dup.sub!(/(\d)/) { "7" =~ /9/; "z" }
"b2".dup.sub!(/9/) { "z" }
"b2c3".gsub(/(\d)/) { "7" =~ /9/; "z" }
"b2c3".gsub(/(\d)/, Hash.new { $1 + $~.pre_match })
"a,b,c".split(/(,)/)
"a,b,c".split(/(,)/, 2)
"a,b,c".split(/(,)/, 3)
"a,b,c".split(/(,)/, 9)
"a,b,c".split(/(,)/, 1)
"a,b,c,,".split(/(,)/, -1)
"a,b,c".split(/9/)
"a,b,c".split(/9/, 2)
"".split(/,/)
"".split(/x*/, 2)
"".split(/,/, 1)
"".split(//)
"a,b".freeze.split(/(,)/)
"a,b".freeze.split(/(,)/, 2)
"é,b".split(/(,)/, 2)
"abc".split(//)
"abc".split(//i, 2)
"abc".split(/(x*)/)
"abc".split(/(x*)/, 2)
"a  b".split(/ /)
"a  b".split(/ /x, 2)
"a b".split(/\s/)
"a b".split(" ")
"a,b,c".split(",", 2)
"a,,b,,".split(/(,)/) { |x| puts "  #{[x, $1].inspect}" }
"a,,b,,".split(/,()/) { |x| puts "  #{[x, $1].inspect}" }
"a,b,c".split(/(,)/, 2) { |x| puts "  #{[x, $1].inspect}" }
"abc".split(/(x*)/) { |x| puts "  #{[x, $1].inspect}" }
"abc".split(//) { |x| puts "  #{[x, $1].inspect}" }
"a,b,c".split(/,/) { |x| x =~ /(\w)/ }
"a,b,c".split(/,/, 2) { |x| x =~ /(\w)/ }
"a,b,c".split(/9/) { |x| puts "  #{[x, $1].inspect}" }
"".split(/,/) { |x| puts "  #{[x, $1].inspect}" }
"a,b,c".split(/(,)/) { break 4 }
CODE
$; = /(,)/
t(:split_default) { "x1" =~ /(\d)/; ["a,b".split(nil, 2), $1] }
$; = nil
begin; system("true  #{"x"}"); end if "x1" =~ /(\d)/
t(:system_words) { $1 }
