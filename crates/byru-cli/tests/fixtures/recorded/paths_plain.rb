# `File.dirname`, `File.absolute_path`, `File.expand_path` and `File.path` over
# every small path there is, and what a program can put in place of one.
require "digest"
require "pathname"
require "stringio"
require "tmpdir"

def show
  value = yield
  # The encoding of "." and "/" is not always the path's.
  "#{value.inspect} #{value.encoding if value != "." && value != "/"} #{value.class}"
rescue Exception => e
  "#{e.class}: #{e.message}"
end

def table(name)
  rows = []
  yield rows
  puts rows if [name, "all"].include?(ARGV[0])
  puts "#{name}: #{rows.size} rows, #{Digest::MD5.hexdigest(rows.join("\n"))}"
end

Dir.chdir("/usr")
ENV["HOME"] = "/home/me"
SMALL = (0..5).flat_map { |n| ["/", ".", "a", "~"].repeated_permutation(n).map(&:join) }
PARTS = ["", "a", "a/b", "é/ü", ".", "..", "...", ".a", "a.", "..a", "a..", "a/.b/c", "a/..b", "~", "~/x", "a~", "a//b", "a/", "a///", " ", "a b", "a\\b", "a\nb", "\n", "a/\n/b", "x" * 300]
PATHS = PARTS + PARTS.map { |part| "/#{part}" } + PARTS.map { |part| "//#{part}/" } + PARTS.map { |part| "../#{part}" } + PARTS.map { |part| "#{part}/../c/./d" }

table("dirname") { |rows| (SMALL + PATHS).each { |path| rows << "#{path.inspect} #{show { File.dirname(path) }}" } }
table("levels") do |rows|
  (SMALL.first(400) + PATHS).each { |path| rows << "#{path.inspect} #{[1, 2, 3, 9, 1.9].map { |level| show { File.dirname(path, level) } }.join(" ")}" }
end
table("path") { |rows| (SMALL.first(100) + PATHS).each { |path| rows << show { File.path(path) } } }
table("absolute") { |rows| (SMALL + PATHS).each { |path| rows << "#{path.inspect} #{show { File.absolute_path(path) }}" } }
DIRS = ["/", "/r", "/r/", "/r/.s", "/r/./s", "/r/../s", "/r//s", "r", "", ".", "..", "~", "/~", "é", "/é", "/..", "/r/..."]
table("absolute in") do |rows|
  (SMALL.first(400) + PATHS).each { |path| DIRS.each { |dir| rows << "#{path.inspect} #{dir.inspect} #{show { File.absolute_path(path, dir) }}" } }
end
puts ["a", "a/b", "~", "é", ".a", ".", "a/"].map { |path| show { File.absolute_path(path, "//") } }.join(" ; ")
table("expand in") do |rows|
  (SMALL.first(400) + PATHS).reject { |path| path =~ /\A~[^\/]/ }.each { |path| DIRS.each { |dir| rows << "#{path.inspect} #{dir.inspect} #{show { File.expand_path(path, dir) }}" } }
end

ENCODINGS = ["UTF-8", "US-ASCII", "BINARY", "ISO-8859-1", "Shift_JIS", "EUC-JP", "GB18030", "UTF-16LE", "UTF-7"]
ODD = ["a/b", "/a/b/c", "é/b", "/é/ü/x", "\xff/a", "/\xff/a/b", "a/\xff", "/\x82\x5c/a", "/a\x81/b", "a\0b", "\0", "/a\0/b"]
IN = ["a/b", "/a/b/c", "é/b", "/é/ü/x"]
table("encodings") do |rows|
  ODD.each do |path|
    ENCODINGS.each do |encoding|
      # US-ASCII's are named for the other encoding they are joined with.
      next if encoding == "US-ASCII" && !path.ascii_only?
      tagged = path.dup.force_encoding(encoding)
      rows << "#{path.b.inspect} #{encoding} #{show { File.dirname(tagged) }} #{show { File.dirname(tagged, 2) }} #{show { File.path(tagged) }} #{show { File.absolute_path(tagged) }}"
      IN.each do |dir|
        ENCODINGS.first(6).each { |other| next if other == "US-ASCII" && !dir.ascii_only?; rows << "#{path.b.inspect} #{encoding} #{dir.b.inspect} #{other} #{show { File.absolute_path(tagged, dir.dup.force_encoding(other)) }}" }
      end
    end
  end
end

puts "-- objects"
class Sub < String
  def to_s = raise("not asked")
  def encoding = raise("not asked")
  def include?(*) = raise("not asked")
  def start_with?(*) = raise("not asked")
end
class ToPath
  def initialize(answer) = @answer = answer
  def to_path = (print("to_path "); @answer)
end
class ToStr
  def to_str = (print("to_str "); "x/y")
end
class Level
  def to_int = (print("to_int "); 2)
end
[Sub.new("/a/b/c"), Sub.new("a/b"), ToPath.new("/a/b"), ToPath.new(1), ToPath.new(ToStr.new), ToStr.new, Pathname("/p/q"), :sym, nil, 1, "/a/b".freeze].each do |object|
  puts [show { File.dirname(object) }, show { File.path(object) }, show { File.absolute_path(object) }, show { File.absolute_path("n", object) }, show { File.absolute_path(object, "/d") }].join(" ; ")
end
puts [0, -1, nil, "1", Level.new, 2**64, 1.0].map { |level| show { File.dirname("/a/b/c/d", level) } }.join(" ; ")
path = "/a/b"
puts File.path(path).equal?(path), File.absolute_path(path).equal?(path)

puts "-- require_relative"
Dir.mktmpdir do |top|
  top = File.realpath(top)
  %w[lib lib/.hidden other lib/é].each { |dir| Dir.mkdir("#{top}/#{dir}") }
  File.write("#{top}/lib/leaf.rb", "puts __FILE__")
  File.write("#{top}/other/leaf.rb", "puts __FILE__")
  File.write("#{top}/lib/.hidden/leaf.rb", "puts __FILE__; puts require_relative('../leaf'), require_relative('./deep')")
  File.write("#{top}/lib/.hidden/deep.rb", "puts __FILE__, __dir__")
  File.write("#{top}/lib/é/leaf.rb", "puts __FILE__, require_relative('../é/leaf')")
  File.write("#{top}/lib/~.rb", "puts __FILE__")
  File.write("#{top}/lib/main.rb", <<~'RUBY')
    # `require_relative` calls neither of these.
    class << File
      alias plain_dirname dirname
      alias plain_absolute_path absolute_path
      def dirname(*) = raise("not asked")
      def absolute_path(*) = raise("not asked")
    end
    named = Object.new
    def named.to_path = "leaf"
    ["leaf", "./leaf", "leaf.rb", ".hidden/leaf", "../other/leaf", "../lib//leaf", "é/leaf", "~", named, "#{__dir__}/leaf", "none", "../none", "a\0b", nil, 1].each do |name|
      puts begin
        require_relative(name).inspect
      rescue LoadError, StandardError => e
        "#{e.class}: #{e.message} #{e.path.inspect if e.is_a?(LoadError)}"
      end
    end
    class << File
      alias dirname plain_dirname
      alias absolute_path plain_absolute_path
    end
  RUBY
  File.symlink("#{top}/lib/main.rb", "#{top}/other/main.rb")
  old = $stdout
  $stdout = StringIO.new
  begin
    require "#{top}/other/main.rb"
    puts $LOADED_FEATURES.grep(/#{top}/)
  ensure
    text, $stdout = $stdout.string, old
  end
  puts text.gsub(top, "TOP")
end
