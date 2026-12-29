# `String#bytesplice` and `String#append_as_bytes`: results, encodings, and the
# error for each argument that does not fit (#130).
def t; r = yield; [r, r.encoding.to_s, r.valid_encoding?]; rescue => e; [e.class, e.message]; end
class Sub < String; def to_str = raise("no"); def bytesize = 99; end
strs = -> { [+"hello", +"こんに", (+"h\xE9").force_encoding("ISO-8859-1"), +"", (+"\xff\xe3").b, "ab".encode("UTF-16LE"), (+"a\xE3\x81")] }
vals = ["xxx", "é", "", "\xff".b, "é".encode("ISO-8859-1"), Sub.new("sub"), :sym, nil, 1]
rngs = [0..1, 1.., ..2, 0...0, -2..-1, 9..10, -9..1, 3..1, 1, nil, 0.0, "a", 5.., (0..3).step(2)]
strs.call.size.times do |i|
  vals.each do |v|
    rngs.each { |r| p [i, v, r, t { strs.call[i].bytesplice(r, v) }] }
    [[0, 1], [0, 3], [1, 2], [-1, 1], [9, 0], [-9, 0], [0, -1], [0, 99], [3, 3], [0.9, 1.2], [nil, 1], [1, nil], [2**70, 0], ["1", 1]].each { |a| p [i, v, a, t { strs.call[i].bytesplice(*a, v) }] }
  end
end
[[0..1, "xyz", 0..1], [0..1, "こん", 0..2], [0..1, "こん", 0..1], [0, 1, "xyz", 1, 1], [0, 1, "xyz", 1, 9], [0, 1, "xyz", 9, 1], [0, 1, "xyz", -1, 1], [0, 1, "xyz", 1, -1], [0, 1, "xyz", 1], [0], [], [1, 2, 3, 4, 5, 6], [0..1, "xyz", 1], [0..1, "xyz", 7..8], [0..1, nil, 7..8]].each { |a| p [a, t { (+"hello").bytesplice(*a) }] }
s = +"hello"; p s.bytesplice(1, 2, s), s.bytesplice(0..1, s, 1..2).equal?(s)
p t { "hello".freeze.bytesplice(0, 1, "x") }, t { "hello".freeze.bytesplice(9, 1, "x") }, t { "he".freeze.append_as_bytes }, t { "he".freeze.append_as_bytes(nil) }, t { "he".freeze.append_as_bytes(1) }
strs.call.size.times { |i| [["é"], [255], [-1, 2**70 + 5], ["\xff".b, "a"], [Sub.new("s")], [], [nil], [1.5], ["ab".encode("UTF-16LE")], ["a", :b]].each { |a| p [i, a, t { strs.call[i].append_as_bytes(*a) }] } }
x = +"ab"; p x.append_as_bytes(x, x)
p "".method(:bytesplice).arity, "".method(:append_as_bytes).arity
