# `Dir.glob` and `Dir.[]` over a small tree: what each answers and in what order.
require "tmpdir"
require "fileutils"

def ask(*args, **options, &block)
  Dir.glob(*args, **options, &block)
rescue Exception => e
  "#{e.class}: #{e.message.gsub(Dir.pwd, "PWD")}"
end

def show(*args, **options)
  puts "#{args.map(&:inspect).join(", ")}#{options.map { |k, v| " #{k}: #{v.inspect}" }.join} => #{ask(*args, **options).inspect}"
end

Dir.mktmpdir do |top|
  top = File.realpath(top)
  Dir.chdir(top) do
    %w[a/b/c a/.h/c a/n b/c .h/d e].each { |d| FileUtils.mkdir_p(d) }
    %w[a/x.rb a/b/x.rb a/b/c/x.rb a/b/y.txt a/.h/x.rb a/.dot b/x.rb b/c/z .h/x.rb .dot x.rb -y b/a,b b/{c} b/[d] b/s*r].each { |f| File.write(f, "") }
    { "b/loop" => "..", "l" => "a", "e/gone" => "nothing", "e/self" => ".", "e/file" => "../x.rb" }.each { |name, to| File.symlink(to, name) }

    puts "== shapes"
    patterns = ["", "a", "nope", "a/x.rb", "a/nope", "nope/x.rb", "*", "*/", "*/*", "?", "?.rb", "*.rb", "[ab]", "[!a]", "[^a-e]", "a*", ".*", ".*/", "*/.*", ".", "..", "./*", "../nope*", "a/.", "a/..", "a/./x.rb", "a/../b/*",
      "**/", "**/*", "**/*.rb", "**/x.rb", "**", "a/**", "a/**/", "a/**/*", "a/**/x.rb", "**/b/**/c", "**/**/x.rb", "**/.*", "**/.h/*", "**/c/", "**/l/*", "l/**/*.rb", "l/*", "e/*", "e/*/", "e/**/*", "b/loop/*", "**/loop/x.rb", "**/nope", "*/**/*/x.rb",
      "{a,b}", "{b,a}/x.rb", "{a,b}/{x.rb,c}", "a*/{y,x}*", "{a,{b,e}}/*", "{a/b,b}/c", "**/{x.rb,z}", "**/{b/c,z}", "**/*.{rb,txt}", "{,a/}x.rb", "{a,b", "a,b}", "{}", "{a}", "x{.rb,}", "{*,*/c}", "**/{*.rb,c}/",
      "a//x.rb", "a//", "a///*", "//a", "*//x.rb", "**//x.rb", "a/b//c/", "x.rb/", "x.rb/*", "x.rb/nope",
      "b/a,b", "b/\\{c\\}", "b/\\[d\\]", "b/[[]d]", "b/s\\*r", "b/s*r", "\\a", "a\\", "a/\\x.rb", "\\", "*\\", "a\\/x.rb", "[", "[a", "a/[x", "[a/x.rb", "a[/]x.rb", "[]", "[]a]"]
    patterns.reject { |one| one.start_with?("//") }.each { |one| show(one) }

    puts "== flags"
    flags = [File::FNM_DOTMATCH, File::FNM_NOESCAPE, File::FNM_PATHNAME, File::FNM_CASEFOLD, File::FNM_EXTGLOB, File::FNM_DOTMATCH | File::FNM_NOESCAPE]
    ["*", "**/", "**/*.rb", "a/*", "A*", "\\a", "b/\\{c\\}", "{a,b}/*", ".*", "**/{x.rb,c}"].each { |one| flags.each { |f| show(one, f) } }
    show("*", flags: File::FNM_DOTMATCH)

    puts "== base"
    class Into; def initialize(path) = @path = path; def to_path = @path; end
    ["a", "a/", "./a", "", nil, "nope", "x.rb", "l", top, File.join(top, "a")].each do |base|
      ["*", "**/", "**/*.rb", "x.rb", "", ".", "b/", "{b,n}/*", "../b/*"].each { |one| r = ask(one, base: base); puts "#{one.inspect} base #{base.to_s.sub(top, "TOP").inspect} => #{r.inspect}" }
    end
    show("**/x.rb", base: "b")
    p ask("*", base: Into.new("b")), ask(File.join(top, "a", "*"), base: "b").map { |one| one.sub(top, "TOP") }, ask("*", base: 1), ask("*", base: "a\0b")
    Dir.open("a") { |dir| p ask("*", base: dir), ask("**/x.rb", base: dir) }

    puts "== several"
    show(["*.rb", "x*", "nope", "a/*.rb"])
    show([])
    show(["b", "a", "b"], base: ".")
    p Dir["*.rb", "x*"], Dir["a", "a"], Dir[], Dir["*", base: "a"]
    order = []
    asked = Class.new { define_method(:initialize) { |name| @name = name }; define_method(:to_path) { order << @name; @name } }
    p Dir.glob([asked.new("b"), "x.rb", asked.new("a")], base: asked.new(".")), order

    puts "== unsorted"
    p Dir.glob("**/*", sort: false).sort == Dir.glob("**/*").sort, Dir["*", sort: false].sort == Dir["*"].sort
    show("*", sort: nil)
    show("*", sort: 1)

    puts "== refused"
    show("a\0b")
    show(["a\0b"])
    show(nil)
    show(1)
    show(["a", nil])
    show("*", "x")
    puts ask("a".encode("UTF-16LE"))[/\A[^:]*::[^:]*/]

    puts "== a block"
    p Dir.glob("*.rb") { |one| p one }, Dir.glob("nope") { raise }
    p Dir.glob("a/*") { |one| break one }
    seen = []
    Dir.glob("a/*") { |one| seen << one; FileUtils.rm_rf("a/n"); File.write("a/new", "") }
    p seen, Dir.glob("a/*")
    File.delete("a/new")
    p Dir.glob("a/*")

    puts "== results"
    first, second = Dir.glob("{a,a}")
    p first.frozen?, first.equal?(second), first << "x", Dir.glob("a"), Class.new(String).new("a*").then { |one| Dir.glob(one).map(&:class).uniq }
    pattern = "a/{b,n}/".freeze
    p Dir.glob(pattern), pattern
    p Dir.glob(File.join(top, "a/*.rb")).map { |one| one.delete_prefix(top) }, Dir.glob("#{top}//a/x*").map { |one| one.delete_prefix(top) }

    puts "== encodings"
    names = ->(list) { list.map { |one| [one, one.encoding] } }
    ["UTF-8", "BINARY", "US-ASCII", "EUC-JP", "Shift_JIS", "ISO-8859-1"].each { |name| p names.(Dir.glob("[ab]*".dup.force_encoding(name))), names.(Dir.glob("a".dup.force_encoding(name))) }
    verbose, $VERBOSE = $VERBOSE, nil
    Encoding.default_internal = "EUC-JP"
    p names.(Dir.glob("[ab]")), names.(Dir.glob("[ab]".b))
    Encoding.default_internal = nil
    $VERBOSE = verbose

    puts "== many"
    start = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    p Dir.glob("**/" * 30 + "x.rb") == Dir.glob("**/x.rb"), Dir.glob("*" * 200 + "x*r*b*q"), Dir.glob("#{"a/../" * 100}x.rb").size, Dir.glob("{a}" * 300)
    p Process.clock_gettime(Process::CLOCK_MONOTONIC) - start < 20
  end
end
