# Every way into the parser, the compiler and the regexp compiler, given what
# nests too deeply: which exception, its message, and that what comes after
# still works. The `.out` is ruby 4.0.10's, with the stacks of `nested_source.rb`.
require "tmpdir"
require "prism"

CHAIN = "1" + ".to_i" * 210_000
BRACKETS = "[" * 10_100 + "1" + "]" * 10_100
PATTERN = "(" * 5000 + ")" * 5000
KNOWN = /stack level too deep|nesting too deep|parse depth limit over/

def try(name)
  value = yield
  puts "#{name}: #{value.inspect[0, 60]}"
rescue Exception => e
  puts "#{name}: #{e.class} #{e.message[KNOWN]} #{e.message == "stack level too deep"}"
end

dir = Dir.mktmpdir
{ chain: CHAIN, brackets: BRACKETS, pattern: "/#{PATTERN}/" }.each do |name, source|
  path = File.join(dir, "#{name}.rb")
  File.write(path, source)
  try("#{name} eval") { eval(source) }
  try("#{name} Binding#eval") { binding.eval(source) }
  try("#{name} instance_eval") { Object.new.instance_eval(source) }
  try("#{name} class_eval") { Class.new.class_eval(source) }
  try("#{name} require") { require path }
  try("#{name} require again") { require path }
  try("#{name} load") { load path }
  try("#{name} after") { eval("[1, [2]].flatten.sum") }
end

try("Regexp.new") { Regexp.new(PATTERN) }
try("match?") { "a".match?(PATTERN) }
try("interpolated") { /#{PATTERN}/ }
try("Regexp.union") { Regexp.union(PATTERN, "a").match?("a") }
try("Prism.dump") { Prism.dump(BRACKETS).empty? }
try("Prism.parse_success?") { Prism.parse_success?(BRACKETS) }
try("a syntax error") { eval("1 +") }

# A lock held, or anything kept, would show here.
def resident = GC.start && nil || File.read("/proc/self/status")[/VmRSS:\s+(\d+)/, 1].to_i
again = lambda do |times|
  times.times do
    begin
      eval(BRACKETS)
    rescue SyntaxError
      nil
    end
    begin
      Regexp.new(PATTERN)
    rescue RegexpError
      nil
    end
  end
end
2.times do
  begin
    eval(CHAIN)
  rescue SystemStackError
    nil
  end
end
if File.exist?("/proc/self/status")
  Thread.new { again.(3) }.join
  before = resident
  Thread.new { again.(25) }.join
  puts "kept: #{resident - before < 30_000}"
else
  puts "kept: true"
end
File.delete(*Dir[File.join(dir, "*")])
Dir.rmdir(dir)
