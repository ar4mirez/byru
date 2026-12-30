# `require "prism"` (#837): the prism gem's Ruby half over Byru's C half
# (`lib/prism/prism.rb`). Its output must be what ruby 4.0.10 prints with the
# prism 2.3.0 gem's C extension, which is `prism.out`.
require "prism"
require "pathname"
require "stringio"
require "tmpdir"

SOURCE = <<~'RUBY'
  # frozen_string_literal: true
  def greet(name, loud: false) = loud ? "HI #{name}" : "hi #{name}" # greeting
  =begin
  docs
  =end
  greet("you", loud: true)
RUBY

p Prism::VERSION
p Prism::AST_VERSION
p Prism::BACKEND
result = Prism.parse(SOURCE)
p result.success?
puts result.value.inspect
p result.comments.map { |c| [c.class, c.slice] }
p result.magic_comments.map { |c| [c.key, c.value] }
p result.data_loc
p Prism.lex(SOURCE).value.first(8).map { |token| [token.type, token.value, token.location.start_offset] }
p Prism.parse_lex(SOURCE).value[1].size
p Prism.parse_comments(SOURCE).map(&:slice)
p Prism.parse_success?(SOURCE), Prism.parse_failure?("def (")
p Prism.dump(SOURCE).byteslice(0, 8).bytes
p Prism.profile(SOURCE)

broken = Prism.parse("def m(a\n  1 +\nend", filepath: "broken.rb", line: 10)
p broken.success?
broken.errors.each { |e| p [e.type, e.message, e.location.start_line, e.level] }
p broken.value.location.start_line
p Prism.parse("x = 1; y", scopes: [[:y]]).value.statements.body.last.class
p Prism.parse("foo = 1", frozen_string_literal: true, freeze: true).value.frozen?
p Prism.parse("p 1", version: "3.3.0").success?
p Prism.parse("__END__\ndata").data_loc.slice
p Prism.parse("\xff", encoding: false).success?
p Prism.parse("1 +").continuable?, Prism.parse(")").continuable?
stream = StringIO.new("a = 1\n__END__\nrest")
p Prism.parse_stream(stream).value.statements.body.size, stream.read

# Ruby 4.0's syntax unless another is asked for: `&nil` and a parameter
# list's trailing comma are 4.1's.
["def m(&nil); end", "def m(a,); end"].each do |source|
  p [nil, "nearest", "current", "4.0", "4.1", "latest"].map { |version| Prism.parse_success?(source, version: version) }
end

commented = Prism.parse(<<~'RUBY', attach_comments: true)
  # above
  def m # beside
    # inside
    1 # after
  end
RUBY
commented.value.breadth_first_search_all { |node| node.comments.any? }.each do |node|
  p [node.class, node.comments.map(&:slice)]
end
p Prism.parse("1 # one").value.statements.body.first.comments

Dir.mktmpdir do |dir|
  path = File.join(dir, "a.rb")
  File.write(path, "a = [1, 2]\n")
  p Prism.parse_file(path).value.statements.body.first.class
  p Prism.parse_file(path).source.source
  p Prism.lex_file(path).value.size
  p Prism.parse_file_success?(path), Prism.parse_file_failure?(path)
  p Prism.parse_file_comments(path)
  p Prism.parse_file(Pathname(path)).value.statements.body.size
end

p Prism::StringQuery.local?("foo"), Prism::StringQuery.constant?("Foo"), Prism::StringQuery.method_name?("foo=")
p Prism::StringQuery.keyword?("while"), Prism::StringQuery.keyword?("whale", version: "3.3"), Prism::StringQuery.new("end").keyword?
p Prism::StringQuery.local?("it", version: "latest"), Prism::StringQuery.constant?("Foo", version: "nearest")

# `raise_error`, with each format, from each method that takes it.
broken = "def m(a\n  1 +\nend"
%i[parse lex parse_lex dump profile parse_comments parse_success? parse_failure?].each do |name|
  Prism.public_send(name, broken, raise_error: :plain, filepath: "broken.rb", line: 3)
rescue SyntaxError => e
  p [name, e.class, e.path, e.message.encoding, e.message.lines.size]
end
[true, :plain, :style, :color].each do |format|
  Prism.parse(broken, raise_error: format)
rescue SyntaxError => e
  p e.path, e.message
end
p Prism.parse("1", raise_error: true).success?
p Prism.parse(broken, raise_error: nil).success?
[
  -> { Prism.parse(1) },
  -> { Prism.parse("1", nope: 1) },
  -> { Prism.parse("1", version: "2.0") },
  -> { Prism.parse("1", version: 4) },
  -> { Prism.parse("1", line: "3") },
  -> { Prism.parse("1", line: true) },
  -> { Prism.parse("1", line: 2**31) },
  -> { Prism.parse("1", line: -2**40) },
  -> { Prism.parse("1", line: 2**70) },
  -> { Prism.parse("1", encoding: "UTF-16LE") },
  -> { Prism.parse("1", encoding: "nope") },
  -> { Prism.parse("1", filepath: 1) },
  -> { Prism.parse("1", raise_error: :loud) },
  -> { Prism.parse("1", raise_error: "plain") },
  -> { Prism.parse_file("missing.rb") },
  -> { Prism.parse_file("missing.rb", nope: 1) },
  -> { Prism.parse_file("a\0b") },
  -> { Prism.parse_file(1) },
  -> { Prism.parse("1", command_line: "z") },
  -> { Prism.parse("1", scopes: [1]) },
  -> { Prism::StringQuery.local?(:foo) },
  -> { Prism::StringQuery.local?("foo".encode("UTF-16LE")) },
  -> { Prism::StringQuery.local?("foo", version: "2.7") },
  -> { Prism::StringQuery.local?("foo", version: "") },
  -> { Prism::StringQuery.local?("foo", version: 4) },
  -> { Prism::StringQuery.local?("foo", version: "4\0") },
].each do |call|
  call.call
rescue StandardError => e
  p e
end
