# Source and patterns nested very deeply, in every way they nest: at a depth
# that works, and at one that raises what a program can rescue. The same on the
# main thread, in a Thread, in a Fiber and in a Ractor.
#
# The `.out` is ruby 4.0.10's with a stack of 64 MiB in each of those places,
# where by default it raises sooner in the last three:
#   ulimit -s 65536; export RUBY_THREAD_MACHINE_STACK_SIZE=67108864 \
#     RUBY_FIBER_MACHINE_STACK_SIZE=67108864 RUBY_FIBER_VM_STACK_SIZE=1048576
#   ruby -W0 nested_source.rb

def around(open, middle, close, depth) = open * depth + middle + close * depth

# Each at some half of what ruby takes on its main thread, and at a part of that.
def works(part) = {
  "[]" => around("[", "1", "]", 3750 / part),
  "{}" => around("{a: ", "1", "}", 2000 / part),
  "**" => around("{**", "{}", "}", 2000 / part),
  "()" => around("(", "1", ")", 3750 / part),
  "!" => around("!", "1", "", 4250 / part),
  "+ ()" => around("1+(", "1", ")", 1500 / part),
  "+" => "1" + "+1" * (4250 / part),
  "&&" => "1" + " && 1" * (4000 / part),
  ".a" => "1" + ".to_i" * (4250 / part),
  "&.a" => "1" + "&.to_i" * (3950 / part),
  ".a {}" => "1" + ".then { 1 }" * (2500 / part),
  "[0]" => "1" + "[0]" * (4250 / part),
  "a()" => "def self.i(x) = x\n" + around("i(", "1", ")", 1500 / part),
  "a(&)" => "def self.j(&b) = nil\n" + around("j(&", "nil", ")", 1500 / part),
  "::" => "Object" + "::Object" * (4250 / part),
  "a {}" => around("1.then { ", "1", " }", 350 / part),
  "->" => around("-> { ", "1", " }", 450 / part),
  "def" => around("def self.k; ", "1", " end", 1250 / part),
  "def =" => "def self.k = " * (1250 / part) + "1",
  "class" => around("class self::K; ", "1", " end", 1250 / part).sub("self::", "Object::"),
  "class <<" => around("class << self; ", "1", " end", 500 / part),
  "if" => around("if true\n", "1", "\nend", 1500 / part),
  "if ()" => around("if (", "true", ")\n1 end", 1000 / part),
  "elsif" => "if false\n1\n" + "elsif false\n1\n" * (3750 / part) + "end",
  "a if" => "1" + " if true" * (3250 / part),
  "?:" => "true ? 1 : " * (2000 / part) + "1",
  "while" => around("while true\n", "break", "\nbreak; end", 2000 / part),
  "for" => around("for a in [1] do ", "1", " end", 350 / part),
  "case" => around("case 1 when 1 then ", "1", " end", 200 / part),
  "case in" => around("case 1; in 1 then ", "1", " end", 500 / part),
  "begin" => around("begin\n", "1", "\nrescue\n2 end", 2000 / part),
  "ensure" => around("begin\n", "1", "\nensure 2 end", 2000 / part),
  "rescue" => "begin; 1\n" + "rescue A\n2\n" * (4250 / part) + "end",
  "rescues" => around("begin; 1\n" + "rescue A\n" * 200, "1", "\nend", 40 / part),
  "a rescue" => "1" + " rescue 1" * (4250 / part),
  "interpolation" => around('"#{', "1", '}"', 1000 / part),
  "command" => around('1 || `#{', "1", "}`", 900 / part),
  "regexp" => around('/#{', "1", "}/", 500 / part),
  "in []" => "case 1; in " + around("[", "1", "]", 1500 / part) + " then 1; else 2 end",
  "in {}" => "case 1; in " + around("{a: ", "1", "}", 1000 / part) + " then 1; else 2 end",
  "in A()" => "case 1; in " + around("String(", "1", ")", 1000 / part) + " then 1; else 2 end",
  "in |" => "case 1; in 1" + "|1" * (4250 / part) + " then 1; else 2 end",
  "a, b =" => around("(", "a, b", ")", 3750 / part) + ", c = 1",
  "|(a)|" => "proc { |" + around("(", "a, b", ")", 4250 / part) + ", c| }",
  "a =" => "a = " * (1500 / part) + "1",
  "a[0] +=" => "a = [1]\n" + "a[0] += " * (1500 / part) + "1",
  "[*]" => around("[*", "[]", "]", 3750 / part),
  "default" => around("->(a = ", "1", ") { }", 350 / part),
  "return" => around("-> { return(", "1", ") }.()", 250 / part),
  "yield" => "def self.l; " + around("yield(", "1", ")", 1500 / part) + " end; 1",
  "defined?" => around("defined?(", "1", ")", 3750 / part),
  "defined?(.a)" => "defined?(1" + ".to_i" * (4250 / part) + ")",
  "constant" => "# shareable_constant_value: literal\nObject::A = " + around("[", "1", "]", 3750 / part),
}

RAISES = {
  "[]" => around("[", "1", "]", 10_100),
  "()" => around("(", "1", ")", 10_100),
  "a {}" => around("1.then { ", "1", " }", 2010),
  "in []" => "case 1; in " + around("[", "1", "]", 3400) + " then 1; else 2 end",
  "+" => "1" + "+1" * 210_000,
  "rescues" => around("begin; 1\n" + "rescue A\n" * 1000, "2", "\nend", 220),
  "literal" => "/" + "(" * 5000 + ")" * 5000 + "/",
}.freeze

PATTERNS = {
  "()" => ["(", "a", ")"],
  "(?:)" => ["(?:", "a", ")"],
  "(?>)" => ["(?>", "a", ")"],
  "(?=)" => ["(?=", "a", ")"],
  "(?<!)" => ["(?<!", "a", ")"],
  "(?:|)" => ["(?:b|", "a", ")"],
  "(?:)*" => ["(?:", "a", ")*"],
  "(?:)+?" => ["(?:", "a", "b?)+?"],
  "(?:){2}{2}" => ["(?:", "a", "){2}{2}"],
  "[]" => ["[a", "a", "]"],
  "[^]" => ["[^", "a", "]"],
}.each_value(&:freeze).freeze

def outcome
  yield
rescue Exception => e
  "#{e.class}: #{e.message[/stack level too deep|nesting too deep|parse depth limit over/]}"
end

def all(part)
  answers = works(part).map { |name, source| "#{name} #{outcome { Object.new.instance_eval(source).class }}" }
  RAISES.each { |name, source| answers << "#{name} #{outcome { eval(source) }}" }
  PATTERNS.each do |name, (open, middle, close)|
    [4000 / part, 5000].each do |depth|
      source = around(open, middle, close, depth)
      answers << "#{name} #{outcome { Regexp.new(source).match?("aaa") }}"
    end
  end
  # And the thread goes on, with the parser and the compiler as they were.
  answers << eval("[1, 2].sum { |x| x + 1 }") << /(a)(b)/.match("ab").to_a
  GC.start
  answers
end

Ractor.make_shareable([RAISES, PATTERNS])
puts(main = all(1))
puts "Thread: #{Thread.new { all(4) }.value == main}"
puts "Fiber: #{Fiber.new { all(4) }.resume == main}"
puts "Ractor: #{Ractor.new { all(4) }.value == main}"
