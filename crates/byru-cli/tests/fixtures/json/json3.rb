# json 3 (`stdlib/gems/json-3.3.2/lib` over `lib/json/byru/`), run over valid
# and malformed documents, every parser and generator option, and a parser fed
# in pieces. `json3.out` beside this file is what ruby 4.0.10 prints for it
# with the json 3.3.2 gem:
#
#   ruby -e 'gem "json", "3.3.2"; load ARGV.shift' crates/byru-cli/tests/fixtures/json/json3.rb > crates/byru-cli/tests/fixtures/json/json3.out
#
# json 2 has `json.rb`. What is here is what the two majors do differently,
# and enough of the rest to see that a json 3 app gets one json throughout.
require "json"
require "bigdecimal"
require "stringio"

def show(label)
  print label, ": "
  puts yield.inspect
rescue StandardError => e
  where = e.respond_to?(:json_path) ? " #{e.line.inspect}/#{e.column.inspect} #{e.json_path.inspect}" : ""
  puts "#{e.class}: #{e.message.gsub(/0x\h+/, "0x...").inspect}#{where}"
end

def parse(label, source, **opts)
  show(label) { JSON.parse(source, **opts) }
end

puts "== version"
show("VERSION") { JSON::VERSION }
show("classes") { [JSON::Parser, JSON::State, JSON.generator, JSON::Ext::ParserConfig, JSON::ResumableParser] }
show("removed") { [defined?(JSON::GenericObject), Object.new.respond_to?(:j, true), JSON.respond_to?(:unsafe_load), JSON::State.new.respond_to?(:escape_slash)] }

puts "== values"
parse("scalars", '[null, true, false, 0, -0, 1, -1, 3.25, -0.0, 1E5, 1e+2, 1e-2, 0.1, 1e400, 1e-400]')
parse("big", "[123456789012345678, -123456789012345678901234567890, 9007199254740993.0]")
parse("strings", %q(["", "a", "\u00e9\ud83d\ude00\/\b\f\n\r\t\"\\\\", "\u0000", "é€😀"]))
parse("keys order", '{"b": 1, "a": {"c": [1, {}]}}')

puts "== errors"
[
  "", " ", "\n", "[1,]", "[1 2]", '{"a" 1}', '{"a":1,}', '{"a":1 "b"}', "{1:2}", "{,}", "{", "[",
  "[\"a\tb\"]", "[\"a\nb\"]", "[\"a\\qb\"]", "[\"\\u12\"]", "[\"ab\\u12zz\"]",
  "[\"\\ud800\"]", "[\"ab\\ud800\"]", "[\"\\ud800\\u0041\"]", "[\"\\udc00\"]", "[\"abc", "[\"\\",
  "[01]", "[-]", "[1.]", "[1e]", "[.5]", "[-Inf]", "[-Infinity]", "[NaN]", "nul", "truex", "[1] x", "[1x]",
  "/* c */ [1]", "[1] // c", "/x", "\n\n  [1,\n   x]", "[1,\r\n2,\n x]", "[\x00]", "[\"\\\n\"]", "[\"%s %d\"x]",
  "[xxéééééééééééééééé]", '{"a":1,"a":2}', "[1,\n{\"b\":[{\"x\":1,\"x\":2}]}]", '{"a":[1,{"b":nope}]}', '{"%s":1,"%s":2}',
].each_with_index { |source, i| parse("error #{i} #{source.inspect}", source) }
doc = %q({"name": "Ünï \u00e9\ud83d\ude00", "list": [1, -2.5e3, true, null, {"k": "v\n"}], "n": 0.5})
(0...doc.bytesize).each { |cut| parse("cut #{cut}", doc.byteslice(0, cut).force_encoding("UTF-8")) }

puts "== options"
parse("allow_comments", "/* a */ [1 /**/, // b\n 2] // c", allow_comments: true)
parse("unterminated comment", "[1 /* a *", allow_comments: true)
parse("allow_invalid_escape", '["\q\n"]', allow_invalid_escape: true)
parse("allow_control_characters", "[\"a\tb\"]", allow_control_characters: true)
parse("allow_trailing_comma", '[1, {"a": 1,},]', allow_trailing_comma: true)
parse("allow_nan", "[NaN, Infinity, -Infinity]", allow_nan: true)
parse("allow_duplicate_key", '{"b":0,"a":1,"b":2}', allow_duplicate_key: true)
parse("symbolize_names", '{"a": {"é": 1}}', symbolize_names: true)
parse("symbolize_names invalid", "{\"\xff\":1}", symbolize_names: true)
show("freeze") { x = JSON.parse('[{"a":"b"}]', freeze: true); [x.frozen?, x[0].frozen?, x[0]["a"].frozen?] }
parse("max_nesting", "[[[1]]]", max_nesting: 2)
parse("max_nesting off", "[" * 150 + "]" * 150, max_nesting: 0)
parse("max_nesting default", "[" * 101 + "]" * 101)
parse("max_nesting negative", "[]", max_nesting: -1)
parse("max_nesting string", "[]", max_nesting: "x")
parse("unknown option", "[]", create_additions: true)
parse("unknown options", "[]", object_class: Hash, nope: 1)
parse("decimal_class", "[1.5, 2, 1e2]", decimal_class: BigDecimal)
parse("on_load bad", "[]", on_load: 1)
show("on_load") { seen = []; [JSON.parse('{"a":[1,{"b":2.5}]}', on_load: ->(v) { seen << v; Integer === v ? v * 10 : v }), seen] }
show("on_load before an error") { seen = []; (JSON.parse("[1,2,x]", on_load: ->(v) { seen << v; v }) rescue seen << $!.message); seen }
show("binary source") { JSON.parse("[\"\xc3\xa9\"]".b) }
show("utf-16 source") { JSON.parse('["é", 1]'.encode("UTF-16LE")) }
show("parse nil") { JSON.parse(nil) }
show("load") { [JSON.load(nil), JSON.load(""), JSON.load("[1]"), JSON.load("[1,[2]]", ->(v) { v })] }
show("Coder") { c = JSON::Coder.new { |x, key| key ? x.to_s : x.class.name }; [c.dump([Object, {1 => 2..3}]), c.load("[1, 2.5]")] }

puts "== resumable"
feed = lambda do |source, size, **opts|
  parser = JSON::ResumableParser.new(opts)
  out = []
  source.b.scan(/.{1,#{size}}/mn).each do |piece|
    parser << piece.force_encoding("UTF-8")
    out << parser.value while parser.parse
  end
  [out, parser.partial_value, parser.rest, parser.eos?, parser.parsed_bytes]
end
stream = %({"a": [1, 2.5, "é\\u00e9"], "b": null}\n[true, -12]\n"x" 17 )
[1, 2, 3, 7, 1000].each { |size| show("pieces of #{size}") { feed[stream, size] } }
show("unfinished") { feed['{"a": [1, {"b": "cd', 4] }
show("comments") { feed["/* a */ [1, // b\n 2] ", 3, allow_comments: true] }
show("error") { feed['[1, nope]', 5] }
show("duplicate") { feed['{"a":1,"a":2}', 3] }
show("no value") { JSON::ResumableParser.new.value }
show("clear") { q = JSON::ResumableParser.new; q << "[1,"; q.parse; q.clear; q << "[2]"; [q.parse, q.value] }

puts "== generate"
show("types") { JSON.generate([1, 2.5, "x", nil, true, false, {"a" => []}, :sym, 2**70, -0.0, 1e20, 1.5e-7]) }
show("escapes") { JSON.generate("é\u2028/\x01\x1f\"\\\b\f\n\r\t😀\x7f") }
show("script_safe") { JSON.generate("é\u2028/</script><SCRIPT><!--<b>", script_safe: true) }
show("ascii_only") { JSON.generate("é😀\u2028/", ascii_only: true) }
show("ascii_only script_safe") { JSON.generate("é</script>", ascii_only: true, script_safe: true) }
nested = {"b" => [1, {"d" => nil, "c" => []}], "a" => {}}
show("pretty") { JSON.pretty_generate(nested) }
show("indent alone") { JSON.generate(nested, indent: "  ") }
show("indent and array_nl") { JSON.generate(nested, indent: "  ", array_nl: "\n") }
show("indent and object_nl") { JSON.generate(nested, indent: "  ", object_nl: "\n", space: " ", space_before: " ") }
show("sort_keys") { [JSON.generate(nested, sort_keys: true), JSON.generate(nested, sort_keys: ->(h) { h.to_a.reverse.to_h })] }
show("sort_keys bad") { JSON.generate(nested, sort_keys: 1) }
show("rfc8785") { JSON.generate({"b" => [1.0, 1e21, 1e-7, -0.0, 333333333.33333329], "é" => "\u2028/", "a" => 10**15, "\u{1f600}" => 1, "\ufb33" => 2}, rfc8785: true) }
show("rfc8785 big") { JSON.generate([2**60], rfc8785: true) }
show("rfc8785 nan") { JSON.generate([Float::NAN], rfc8785: true) }
show("rfc8785 with indent") { JSON.generate([1], rfc8785: true, indent: " ") }
show("unknown option") { JSON.generate([1], escape_slash: true) }
show("nan") { JSON.generate([Float::NAN]) }
show("allow_nan") { JSON.generate([Float::NAN, -Float::INFINITY], allow_nan: true) }
show("mixed keys") { JSON.generate({:a => 1, "a" => 2}) }
show("mixed keys allowed") { JSON.generate({:a => 1, "a" => 2, 1 => 3, nil => 4}, allow_duplicate_key: true) }
show("invalid utf-8") { JSON.generate(["\xff"]) }
show("binary") { JSON.generate("\xc3\xa9".b) }
show("latin-1") { JSON.generate("\xe9".dup.force_encoding("ISO-8859-1")) }
show("circular") { a = []; a << a; JSON.generate(a) }
show("strict") { JSON.generate([Object], strict: true) }
show("strict key") { JSON.generate({1 => 2}, strict: true) }
show("as_json") { JSON.generate([1..2, {1 => Object}, Float::NAN], strict: true, as_json: ->(o, key) { key ? "k#{o}" : o.to_s }) }
show("Fragment") { JSON.generate({"a" => JSON::Fragment.new("[1, 2]")}) }
show("to_json") { o = Object.new; def o.to_json(state = nil, *) = "[#{state.class},#{state.depth}]"; JSON.generate({"x" => [o]}) }
show("to_json methods") { [[1, {"a" => 2}].to_json, 1.5.to_json, "x".to_json, nil.to_json, :s.to_json, Object.to_json] }
show("to IO") { io = StringIO.new; JSON.dump([1, "x"], io); io.string }

puts "== state"
show("defaults") { JSON::State.new.to_h }
show("configured") { JSON::State.new(indent: "  ", max_nesting: 5, script_safe: true, sort_keys: true, depth: 1).to_h.reject { |k, _| k == :sort_keys } }
show("bad indent") { JSON::State.new.indent = 1 }
show("bad depth") { JSON::State.new.depth = -1 }
show("frozen state") { JSON::State.new.freeze.indent = "x" }
show("dup") { s = JSON::State.new(indent: "x"); d = s.dup; d.indent = "y"; [s.indent, d.indent] }

puts "== a value's own methods"
# The generator reads the value itself: what these say of themselves is not
# asked, `respond_to?` and `to_json` apart.
class Null; def nil? = true; def to_json(*) = '{"guest":true}'; end
class Same; def equal?(o) = true; def to_json(*) = '"same"'; end
class NoNil; undef_method :nil?; def to_json(*) = '"no nil?"'; end
class NoRespondTo; undef_method :respond_to?; def to_json(*) = '"no respond_to?"'; end
class SaysNo; def respond_to?(*) = false; def to_json(*) = '"unasked"'; def to_s = "says no"; end
class Proxy < BasicObject; def to_json(*) = '"proxy"'; end
class ProxyKey < BasicObject; def to_s = 5; end
class Page < Array; def size = 0; def empty? = true; def [](i) = raise("[]"); def each = raise("each"); end
class Opts < Hash; def size = 0; def empty? = true; def each_pair = raise("each_pair"); def each = raise("each"); end
class Text < String; def nil? = true; end
opts = Opts.new
opts["a"] = Object.name
show("nil? true") { JSON.generate([Null.new, 1]) }
show("nil? true, as_json") { JSON::Coder.new { |o, *| 7 }.dump([Null.new]) }
show("nil? true, strict") { JSON.generate([Null.new], strict: true) }
show("equal? true") { JSON.generate([Same.new, {"k" => Same.new}]) }
show("equal? true from as_json") { JSON.generate([Float::NAN], strict: true, as_json: ->(o, *) { Float === o ? Same.new : "called" }) }
show("equal? true as sort_keys") { JSON::State.new(sort_keys: Same.new) }
show("no nil?") { JSON.generate([NoNil.new]) }
show("no respond_to?") { JSON.generate([NoRespondTo.new]) }
show("respond_to? false") { JSON.generate([SaysNo.new]) }
show("BasicObject with to_json") { JSON.generate([Proxy.new]) }
show("BasicObject") { JSON.generate([BasicObject.new]) }
show("BasicObject key") { JSON.generate({}.compare_by_identity.tap { |h| h[ProxyKey.new] = 1 }) }
show("Array subclass") { [JSON.generate(Page.new([1, 2])), JSON.generate([Page.new([1, 2])], indent: " ", array_nl: "\n")] }
show("Array subclass of objects") { JSON.generate(Page.new([Null.new, 2])) }
show("Hash subclass") { [JSON.generate(opts), JSON.generate([opts], space: " ")] }
show("Hash subclass of objects") { JSON.generate(Opts.new.merge!("a" => Null.new, "b" => 2)) }
show("String subclass") { JSON.generate([Text.new("abc"), {Text.new("k") => 1}]) }
show("nil, true, false") { JSON.generate([nil, true, false, {nil => nil}]) }

puts "== a library's to_json"
# Active Support includes one module in Object and in these classes, whose
# `to_json` hands the generator's State on with `super`. json 3 has a `to_json`
# on Object alone, so the module's reaches itself from String before that.
module LibraryToJson
  def to_json(options = nil) = JSON::State === options ? super(options) : "library #{inspect}"
end
[Enumerable, Object, Array, FalseClass, Float, Hash, Integer, NilClass, String, TrueClass].reverse_each { |c| c.include(LibraryToJson) }
class LibraryTime
  def to_s = "noon"
  def to_json(*args) = "at #{self}".to_json(*args)
end
show("generate") { JSON.generate({"a" => LibraryTime.new, "b" => [1.5, "x", nil, :s, 1..2]}) }
show("pretty") { JSON.pretty_generate([LibraryTime.new, {"a" => 1}]) }
show("with a State") { [[1, "x"], {"a" => 2}, "s", 1.5, nil, true, 3, 1..2].map { |x| x.to_json(JSON::State.new) } }
show("without") { [[1], "s"].map(&:to_json) }
