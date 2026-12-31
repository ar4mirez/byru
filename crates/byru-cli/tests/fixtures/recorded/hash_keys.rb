# Which stored key a Hash finds, and what of the program's it calls to find
# out: `[]`, `fetch`, `key?`, `[]=` and `delete` with every kind of key, in a
# Hash small enough to scan and in one with a table.
def show(name)
  answer = begin
    yield.inspect
  rescue StandardError => e
    "#{e.class}: #{e.message}"
  end
  puts "#{name}: #{answer}#{" (#{$calls.join(' ')})" unless $calls.empty?}"
  $calls.clear
end
$calls = []

# A key that is no other's, with a code of its own.
Other = Struct.new(:code) do
  def hash = code
end

# A Hash of `size` other pairs, then `pairs`.
def filled(size, pairs = {})
  hash = {}
  size.times { |i| hash[Other.new(100 + i)] = i }
  pairs.each { |key, value| hash[key] = value }
  hash
end

class Key
  attr_accessor :id

  def initialize(id, code = 7)
    @id = id
    @code = code
  end

  def hash
    $calls << "hash #{@id}"
    @during&.call
    @code
  end

  def eql?(other)
    $calls << "#{@id} eql? #{other.id}"
    @asked&.call
    @id == other.id
  end

  def on_hash(&block) = (@during = block; self)
  def on_eql(&block) = (@asked = block; self)
  def inspect = "Key #{@id}"
end

class Text < String
  def hash = ($calls << "Text#hash"; super)
  def eql?(other) = ($calls << "Text#eql?"; super)
end

[2, 30].each do |size|
  puts "-- beside #{size} pairs"

  # Strings: the bytes, and an encoding they can be compared in.
  ascii = "key"
  accent = "caf\u00e9"
  broken = "\xff"
  hash = filled(size, ascii => :ascii, accent => :accent, broken => :broken)
  show("same bytes") { [hash["key"], hash["key".b], hash["key".dup.force_encoding("US-ASCII")]] }
  show("UTF-16 of them") { hash["key".encode("UTF-16LE")] }
  show("accent") { [hash["caf\u00e9"], hash["caf\u00e9".b], hash["caf\u00e9".encode("ISO-8859-1")]] }
  show("broken") { [hash["\xff"], hash["\xff".b], hash["\xff".dup.force_encoding("US-ASCII")]] }
  show("part of a String") { hash["a key here"[2, 3]] }
  show("a Symbol is not one") { hash[:key] }

  # Numbers: `eql?`, so no Integer finds a Float.
  nan = Float::NAN
  big = 2**70
  hash = filled(size, 1 => :one, 2.0 => :two, 0.0 => :zero, nan => :nan, big => :big, 2**62 => :edge)
  show("numbers") { [hash[1], hash[1.0], hash[2], hash[2.0]] }
  show("zeros") { [hash[0.0], hash[-0.0], hash[0]] }
  show("NaN") { [hash[nan], hash[0.0 / 0.0]] }
  show("big ones") { [hash[2**70], hash[(2**70).to_f], hash[2**62], hash[-(2**62)]] }
  show("nil, true, false") { filled(size, nil => 1, true => 2, false => 3).values_at(nil, true, false) }

  # The program's own keys: `hash` once, then `eql?` of the key looked for
  # against each key stored with that code, unless they are one object.
  one, two, three = Key.new(1), Key.new(2), Key.new(3)
  hash = filled(size, one => :one, two => :two, three => :three)
  $calls.clear
  show("the same object") { hash[one] }
  show("an equal one") { hash[Key.new(2)] }
  show("the last") { hash.fetch(Key.new(3)) }
  show("none") { hash.key?(Key.new(4)) }
  show("another code") { hash[Key.new(1, 8)] }
  show("a code past a word") { hash[Key.new(1, 2**80)] }
  show("store over") { hash[Key.new(2)] = :again }
  show("the key kept") { hash.keys.last(3).map { |key| key.equal?(two) } }
  show("store new") { hash[Key.new(5)] = :five }
  show("delete") { hash.delete(Key.new(1)) }
  show("after it") { hash[Key.new(3)] }
  show("raising in hash") { hash[Key.new(1).on_hash { raise "hash" }] }
  show("raising in eql?") { hash[Key.new(9).on_eql { raise "eql?" }] }
  show("storing in hash") { [hash[Key.new(9).on_hash { hash[:stored] = 1 }], hash[:stored]] }
  growing = Key.new(9)
  growing.on_eql { growing.on_eql; 40.times { |i| hash["grown #{i}"] = i } }
  show("storing many in eql?") { [hash[growing], hash["grown 39"], $calls.clear] }

  # String subclasses: `eql?` of the key looked for, never `hash`.
  hash = filled(size, Text.new("text") => :text, "plain" => :plain)
  $calls.clear
  show("a Text for a String") { hash[Text.new("plain")] }
  show("a String for a Text") { hash["text"] }

  # A key changed after it was stored stays where its old code put it.
  key = ["a"]
  hash = filled(size, key => 1)
  key << "b"
  show("changed") { [hash[["a"]], hash[["a", "b"]], hash[key]] }
  show("rehashed") { [hash.rehash[["a"]], hash[["a", "b"]]] }

  # A String key is stored as a frozen copy, a subclass's as it is.
  string = "mine".dup
  text = Text.new("theirs")
  hash = filled(size, {})
  hash[string] = 1
  hash[text] = 2
  string << "!"
  $calls.clear
  show("copied") { hash.keys.last(2).map { |stored| [stored, stored.frozen?, stored.equal?(text)] } }

  # By identity: no `hash`, no `eql?`.
  hash = filled(size).compare_by_identity
  first = "same".dup
  hash[first] = 1
  hash[one] = 2
  $calls.clear
  show("identity") { [hash[first], hash["same".dup], hash[one], hash[Key.new(1)], hash.keys.last(2).first.frozen?] }

  # Frozen, and handed to another Ractor's reach.
  hash = filled(size, "key" => 1, two => 2).freeze
  $calls.clear
  show("frozen") { [hash["key"], hash["no"], hash[Key.new(2)]] }
  show("frozen store") { hash.key?("no") || (hash["no"] = 1) rescue $!.class }
  hash = Ractor.make_shareable(filled(size, "key" => 1, 5 => 2))
  show("shareable") { [hash["key"], hash[5], hash["no"]] }
end

# Hashes the VM makes: keywords, `**`, a literal.
def keywords(**given) = given
given = keywords(a: 1, b: 2, **{ "c" => 3, 4 => 5 })
show("keywords") { [given[:a], given[:z], given["c"], given[4], given[4.0]] }
given["c"] = 6
given[:d] = 7
show("stored in them") { [given["c"], given[:d], given[:b], given.size] }

# A miss asks `default`.
class Named < Hash
  def default(key = nil) = "no #{key}"
end
named = Named.new
named[:a] = 1
show("default overridden") { [named[:a], named[:b], named.fetch(:b, 0)] }
show("a default") { [Hash.new(5)[1], Hash.new { |hash, key| hash[key] = key * 2 }[4]] }
single = { a: 1 }
def single.default(key = nil) = "single #{key}"
show("on one object") { [single[:a], single[:b]] }
show("fetch") { { a: 1 }.fetch(:b) }
show("fetch with a block") { { a: 1 }.fetch(:b) { |key| [key] } }

# One site, many receivers and redefinitions.
class Loud < Hash
  def [](key) = "loud #{super}"
end
class Plain < Hash; end
loud = Loud.new.merge!("a" => 1)
plain = Plain.new.merge!("a" => 2)
found = [{ "a" => 3 }, loud, plain, ["x"], { "a" => 4 }].map { |object| object[Array === object ? 0 : "a"] }
show("one site") { found }
class Hash
  alias kept []
  def [](key) = key == "a" ? "mine #{kept(key)}" : kept(key)
end
found = [{ "a" => 3 }, loud, plain].map { |object| object["a"] }
class Hash
  alias [] kept
end
show("redefined") { [found, { "a" => 3 }["a"]] }

# A String subclass is asked with its own `eql?` or `==` from when it has one.
class Name < String; end
class Same < String
  def ==(other) = ($calls << "Same#=="; super)
end
[4, 20].each do |size|
  hash = filled(size, "x" => 1, Name.new("n") => 2)
  show("a subclass") { [hash[Name.new("x")], hash[Name.new("n")], hash["n"], hash[Name.new("y")]] }
  show("with its own ==") { [hash[Same.new("x")], hash.key?(Same.new("y"))] }
  one = Name.new("x")
  def one.eql?(other) = ($calls << "one.eql?"; false)
  show("with an eql? on one object") { [hash[one], hash[Name.new("x")]] }
end
class Name
  def eql?(other) = ($calls << "Name#eql?"; super)
end
show("with an eql? added later") { [{ "x" => 1 }[Name.new("x")], { "x" => 1 }.fetch(Name.new("x"))] }
