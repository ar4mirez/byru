# Programs that Prism 2 refuses or reads otherwise, and Ruby 4.0's default
# parser, Prism 1.8, does not (#130). `prism_2.out` is what ruby 4.0.10
# prints: a parser upgrade that changes a line here changes a program that
# runs today.
def boom(*) = raise("boom")
def id(*args) = args.size > 1 ? args : args[0]

PROGRAMS = <<'RUBY'
a, b = boom 1 rescue [1, 2]; [a, b]
a, = boom 1 rescue [3]; a
a = id 1 or 2; a
a = id 1 and 2; a
a = id(nil) || id(5) or 6; a
a = id 1 in Integer; a
a = id b: 2 => z; z
a = not true; a
id not false
a = id 1 do end && 4; a
def one = boom 1 rescue 2 rescue 3
def each_two(&b) = [1, 2].each_slice 1 do |x| b.call(x) end; r = []; each_two { |x| r << x }; r
def foo=.bar; end
"x" => String,
/[]a]/
[1].map { class << self; return 5; end }
def in_class; -> { class << self; return 7; end }.call; end; in_class
# encoding: utf-8.\n__ENCODING__
# encoding: iso-8859-1\nx = 1; %I[\u00e9#{x}].map { |s| [s.encoding, s.to_s.bytes] }
# encoding: iso-8859-1\n"\351".encoding
RUBY

PROGRAMS.b.split("\n").each do |line|
  source = line.gsub("\\n", "\n").gsub("\\351", "\xE9".b).force_encoding("UTF-8")
  answer = begin
    eval(source, binding.dup).inspect
  rescue SyntaxError
    "SyntaxError"
  rescue StandardError => e
    e.class.to_s
  end
  puts "#{line.dump[1..-2]}  #=> #{answer}"
end
