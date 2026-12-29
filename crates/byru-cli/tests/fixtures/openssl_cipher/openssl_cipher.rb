# frozen_string_literal: true

# `OpenSSL::Cipher`, `OpenSSL::KDF` and `OpenSSL::PKCS5` (#130): the vectors
# their standards publish, and then what CRuby 4.0.9 answers around them.
# `openssl_cipher.out` is its output. OpenSSL's reason for a failure changes
# between releases, so errors are printed without it, and no list of ciphers
# is printed whole.

require "openssl"

Cipher = OpenSSL::Cipher
KDF = OpenSSL::KDF

def h(hex) = [hex.delete(" \n")].pack("H*")
def hex(bytes) = bytes.unpack1("H*")

def vector(name, expected, actual)
  expected = expected.delete(" \n")
  puts expected == actual ? "ok #{name}" : "MISMATCH #{name}: #{actual} is not #{expected}"
end

# The error's class and message, without OpenSSL's reason or an address.
def try(label)
  value = yield
  puts "#{label}: #{value.inspect}"
rescue Exception => e
  message = e.message.sub(/:0x\h+/, "")
  message = message[/\A[^:]*/] if OpenSSL::OpenSSLError === e
  puts "#{label}: #{e.class}: #{message}"
end

def cipher(name, direction, key, iv = nil, aad: nil, tag: nil, iv_len: nil, padding: nil)
  c = Cipher.new(name).__send__(direction)
  c.key = key
  c.iv_len = iv_len if iv_len
  c.iv = iv if iv
  c.padding = padding if padding
  c.auth_tag = tag if tag
  c.auth_data = aad if aad
  c
end

def run(c, data) = c.update(data) + c.final

puts "== AES CBC and CTR (NIST SP 800-38A, F.2 and F.5)"
PLAIN = h("6bc1bee22e409f96e93d7e117393172a ae2d8a571e03ac9c9eb76fac45af8e51
           30c81c46a35ce411e5fbc1191a0a52ef f69f2445df4f9b17ad2b417be66c3710")
KEY128 = h("2b7e151628aed2a6abf7158809cf4f3c")
KEY192 = h("8e73b0f7da0e6452c810f32b809079e562f8ead2522c6b7b")
KEY256 = h("603deb1015ca71be2b73aef0857d77811f352c073b6108d72d9810a30914dff4")
CBC_IV = h("000102030405060708090a0b0c0d0e0f")
NONCE = "n" * 12
COUNTER = h("f0f1f2f3f4f5f6f7f8f9fafbfcfdfeff")
[
  ["aes-128-cbc", KEY128, CBC_IV,
   "7649abac8119b246cee98e9b12e9197d 5086cb9b507219ee95db113a917678b2
    73bed6b8e3c1743b7116e69e22229516 3ff1caa1681fac09120eca307586e1a7"],
  ["aes-192-cbc", KEY192, CBC_IV,
   "4f021db243bc633d7178183a9fa071e8 b4d9ada9ad7dedf4e5e738763f69145a
    571b242012fb7ae07fa9baac3df102e0 08b0e27988598881d920a9e64f5615cd"],
  ["aes-256-cbc", KEY256, CBC_IV,
   "f58c4c04d6e5f1ba779eabfb5f7bfbd6 9cfc4e967edb808d679f777bc6702c7d
    39f23369a9d9bacfa530e26304231461 b2eb05e2c39be9fcda6c19078c6a9d1b"],
  ["aes-128-ctr", KEY128, COUNTER,
   "874d6191b620e3261bef6864990db6ce 9806f66b7970fdff8617187bb9fffdff
    5ae4df3edbd5d35e5b4f09020db03eab 1e031dda2fbe03d1792170a0f3009cee"],
  ["aes-192-ctr", KEY192, COUNTER,
   "1abc932417521ca24f2b0459fe7e6e0b 090339ec0aa6faefd5ccc2c6f4ce8e94
    1e36b26bd1ebc670d1bd1d665620abf7 4f78a7f6d29809585a97daec58c6b050"],
  ["aes-256-ctr", KEY256, COUNTER,
   "601ec313775789a5b7a7f504bbf3d228 f443e3ca4d62b59aca84e990cacaf5c5
    2b0930daa23de94ce87017ba2d84988d dfc9c58db67aada613c2dd08457941a6"],
].each do |name, key, iv, expected|
  vector "#{name} encrypt", expected, hex(run(cipher(name, :encrypt, key, iv, padding: 0), PLAIN))
  vector "#{name} decrypt", hex(PLAIN), hex(run(cipher(name, :decrypt, key, iv, padding: 0), h(expected)))
  c = cipher(name, :encrypt, key, iv, padding: 0)
  vector "#{name} by bytes", expected, hex(PLAIN.each_char.map { |b| c.update(b) }.join + c.final)
end

puts "== AES GCM (NIST's gcm-spec, Appendix B)"
GCM_KEY = h("feffe9928665731c6d6a8f9467308308")
GCM_PLAIN = h("d9313225f88406e5a55909c5aff5269a 86a7a9531534f7da2e4c303d8a318a72
               1c3c0c95956809532fcf0e2449a6b525 b16aedf5aa0de657ba637b39")
GCM_AAD = h("feedfacedeadbeeffeedfacedeadbeefabaddad2")
[
  ["case 1", "aes-128-gcm", "\0" * 16, "\0" * 12, nil, "", "", "58e2fccefa7e3061367f1d57a4e7455a"],
  ["case 2", "aes-128-gcm", "\0" * 16, "\0" * 12, nil, "\0" * 16,
   "0388dace60b6a392f328c2b971b2fe78", "ab6e47d42cec13bdf53a67b21257bddf"],
  ["case 4", "aes-128-gcm", GCM_KEY, h("cafebabefacedbaddecaf888"), GCM_AAD, GCM_PLAIN,
   "42831ec2217774244b7221b784d0d49c e3aa212f2c02a4e035c17e2329aca12e
    21d514b25466931c7d8f6a5aac84aa05 1ba30b396a0aac973d58e091", "5bc94fbc3221a5db94fae95ae7121a47"],
  ["case 5", "aes-128-gcm", GCM_KEY, h("cafebabefacedbad"), GCM_AAD, GCM_PLAIN,
   "61353b4c2806934a777ff51fa22a4755 699b2a714fcdc6f83766e5f97b6c7423
    73806900e49f24b22b097544d4896b42 4989b5e1ebac0f07c23f4598", "3612d2e79e3b0785561be14aaca2fccb"],
  ["case 13", "aes-256-gcm", "\0" * 32, "\0" * 12, nil, "", "", "530f8afbc74536b9a963b4f1c4cb738b"],
  ["case 16", "aes-256-gcm", GCM_KEY * 2, h("cafebabefacedbaddecaf888"), GCM_AAD, GCM_PLAIN,
   "522dc1f099567d07f47f37a32a84427d 643a8cdcbfe5c0c97598a2bd2555d1aa
    8cb08e48590dbb3da7b08b1056828838 c5f61e6393ba7a0abcc9f662", "76fc6ece0f4e1768cddf8853bb2d551b"],
].each do |label, name, key, iv, aad, plain, expected, tag|
  c = cipher(name, :encrypt, key, iv, aad: aad, iv_len: iv.bytesize)
  vector "#{label} encrypt", expected, hex(run(c, plain))
  vector "#{label} tag", tag, hex(c.auth_tag)
  d = cipher(name, :decrypt, key, iv, aad: aad, iv_len: iv.bytesize, tag: h(tag))
  vector "#{label} decrypt", hex(plain), hex(run(d, h(expected)))
end

puts "== ChaCha20-Poly1305 (RFC 8439, 2.8.2)"
SUNSCREEN = "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
key = h("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f")
c = cipher("chacha20-poly1305", :encrypt, key, h("070000004041424344454647"), aad: h("50515253c0c1c2c3c4c5c6c7"))
vector "encrypt", "d31a8d34648e60db7b86afbc53ef7ec2 a4aded51296e08fea9e2b5a736ee62d6
                   3dbea45e8ca9671282fafb69da92728b 1a71de0a9e060b2905d6a5b67ecd3b36
                   92ddbd7f2d778b8c9803aee328091b58 fab324e4fad675945585808b4831d7bc
                   3ff4def08e4b7a9de576d26586cec64b 6116", hex(sealed = run(c, SUNSCREEN))
vector "tag", "1ae10b594f09e26a7e902ecbd0600691", hex(c.auth_tag)
d = cipher("chacha20-poly1305", :decrypt, key, h("070000004041424344454647"), aad: h("50515253c0c1c2c3c4c5c6c7"), tag: c.auth_tag)
vector "decrypt", hex(SUNSCREEN), hex(run(d, sealed))

puts "== AES CCM (NIST SP 800-38C, example 1)"
def ccm(direction, tag: nil)
  c = Cipher.new("aes-128-ccm").__send__(direction)
  tag ? c.auth_tag = tag : c.auth_tag_len = 4
  c.iv_len = 7
  c.key = h("404142434445464748494a4b4c4d4e4f")
  c.iv = h("10111213141516")
  c.ccm_data_len = 4
  c.auth_data = h("0001020304050607")
  c
end
c = ccm(:encrypt)
vector "encrypt", "7162015b", hex(run(c, h("20212223")))
vector "tag", "4dac255d", hex(c.auth_tag)
vector "decrypt", "20212223", hex(ccm(:decrypt, tag: h("4dac255d")).update(h("7162015b")))
try("altered tag") { ccm(:decrypt, tag: h("4dac255e")).update(h("7162015b")) }

puts "== AES key wrap (RFC 3394, 4.1; RFC 5649, 6)"
kek = h("000102030405060708090a0b0c0d0e0f")
wrapped = run(cipher("id-aes128-wrap", :encrypt, kek), h("00112233445566778899aabbccddeeff"))
vector "wrap", "1fa68b0a8112b447aef34bd8fb5a7b829d3e862371d2cfe5", hex(wrapped)
vector "unwrap", "00112233445566778899aabbccddeeff", hex(cipher("id-aes128-wrap", :decrypt, kek).update(wrapped))
kek = h("5840df6e29b02af1ab493b705bf16ea1ae8338f4dcc176a8")
wrapped = run(cipher("id-aes192-wrap-pad", :encrypt, kek), h("466f7250617369"))
vector "wrap with padding", "afbeb0f07dfbf5419200f2ccb50bb24f", hex(wrapped)
vector "unwrap with padding", "466f7250617369", hex(cipher("id-aes192-wrap-pad", :decrypt, kek).update(wrapped))
[1, 7, 8, 9, 15, 16, 17, 100].each do |n|
  c = cipher("id-aes192-wrap-pad", :encrypt, kek)
  out = c.update("k" * n)
  back = cipher("id-aes192-wrap-pad", :decrypt, kek).update(out)
  puts "wrap #{n} bytes: #{out.bytesize}, #{back == "k" * n}"
end
try("altered wrap") { cipher("id-aes192-wrap-pad", :decrypt, kek).update(wrapped.succ) }

puts "== PBKDF2 (RFC 6070; RFC 7914, 11)"
[
  ["password", "salt", 1, 20, "sha1", "0c60c80f961f0e71f3a9b524af6012062fe037a6"],
  ["password", "salt", 2, 20, "sha1", "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957"],
  ["password", "salt", 4096, 20, "sha1", "4b007901b765489abead49d926f721d065a429c1"],
  ["passwordPASSWORDpassword", "saltSALTsaltSALTsaltSALTsaltSALTsalt", 4096, 25, "sha1",
   "3d2eec4fe41c849b80c8d83662c0e44a8b291a964cf2f07038"],
  ["pass\0word", "sa\0lt", 4096, 16, "sha1", "56fa6aa75548099dcc37d7f03425e0c3"],
  ["passwd", "salt", 1, 64, "sha256",
   "55ac046e56e3089fec1691c22544b605 f94185216dde0465e68b9d57c20dacbc
    49ca9cccf179b645991664b39d77ef31 7c71b845b1e30bd509112041d3a19783"],
].each do |pass, salt, iterations, length, hash, expected|
  actual = hex(KDF.pbkdf2_hmac(pass, salt: salt, iterations: iterations, length: length, hash: hash))
  vector "#{pass.inspect} #{iterations} #{hash}", expected, actual
end
vector "PKCS5.pbkdf2_hmac_sha1", "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957",
  hex(OpenSSL::PKCS5.pbkdf2_hmac_sha1("password", "salt", 2, 20))
vector "PKCS5.pbkdf2_hmac", "ea6c014dc72d6f8ccd1ed92ace1d41f0d8de8957",
  hex(OpenSSL::PKCS5.pbkdf2_hmac("password", "salt", 2, 20, OpenSSL::Digest.new("SHA1")))

puts "== scrypt (RFC 7914, 12)"
[
  ["", "", 16, 1, 1,
   "77d6576238657b203b19ca42c18a0497 f16b4844e3074ae8dfdffa3fede21442
    fcd0069ded0948f8326a753a0fc81f17 e8d3e0fb2e0d3628cf35e20c38d18906"],
  ["password", "NaCl", 1024, 8, 16,
   "fdbabe1c9d3472007856e7190d01e9fe 7c6ad7cbc8237830e77376634b373162
    2eaf30d92e22a3886ff109279d9830da c727afb94a83ee6d8360cbdfa2cc0640"],
  ["pleaseletmein", "SodiumChloride", 16384, 8, 1,
   "7023bdcb3afd7348461c06cd81fd38eb fda8fbba904f8e3ea9b543f6545da1f2
    d5432955613f0fcf62d49705242a9af9 e61e85dc0d651e40dfcf017b45575887"],
].each do |pass, salt, n, r, p, expected|
  vector "N=#{n}", expected, hex(KDF.scrypt(pass, salt: salt, N: n, r: r, p: p, length: 64))
end

puts "== HKDF (RFC 5869, A.1 and A.3)"
vector "case 1", "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
  hex(KDF.hkdf("\x0b" * 22, salt: h("000102030405060708090a0b0c"), info: h("f0f1f2f3f4f5f6f7f8f9"), length: 42, hash: "SHA256"))
vector "case 3", "8da4e775a563c18f715f802a063c5a31b8a11f5c5ee1879ec3454e5f3c738d2d9d201395faa4b61a96c8",
  hex(KDF.hkdf("\x0b" * 22, salt: "", info: "", length: 42, hash: "SHA256"))

puts "== the classes"
p Cipher::CipherError.ancestors.take(2), Cipher::AuthTagError.ancestors.take(3), KDF::KDFError.ancestors.take(2)
p Cipher.instance_methods(false).sort, KDF.singleton_methods.sort, OpenSSL::PKCS5.singleton_methods.sort
p %i[new ciphers].map { |m| Cipher.method(m).arity }, %i[update auth_tag pkcs5_keyivgen key= final].map { |m| Cipher.instance_method(m).arity }
p %i[pbkdf2_hmac scrypt hkdf].map { |m| KDF.method(m).arity }
p %w[aes-256-gcm aes-128-cbc chacha20-poly1305 id-aes256-wrap].map { |n| Cipher.ciphers.include?(n) }
p Cipher.ciphers == Cipher.ciphers.sort, Cipher.ciphers.map(&:encoding).uniq
p Cipher::AES.new(128, :CBC).name, Cipher::AES256.new(:GCM).name, Cipher::AES192.new.name, Cipher::DES.new("EDE3", "CBC").name
%w[aes-128-cbc aes-256-ctr aes-256-gcm aes-256-ecb chacha20 id-aes128-wrap aes-256-xts].each do |name|
  c = Cipher.new(name)
  p [c.name, c.name.encoding, c.key_len, c.iv_len, c.block_size, c.authenticated?]
end
p Cipher.new(Cipher.new("aes-128-cbc")).name

puts "== padding and buffers"
[0, 1, 15, 16, 17, 100].each do |n|
  c = cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV)
  parts = [c.update("x" * n), c.final]
  back = run(cipher("aes-256-cbc", :decrypt, KEY256, CBC_IV), parts.join)
  p [n, parts.map(&:bytesize), parts.map(&:encoding).uniq, back == "x" * n]
end
try("no padding") { run(cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV, padding: 0), "x") }
try("bad padding") { run(cipher("aes-256-cbc", :decrypt, KEY256, CBC_IV), "x" * 16) }
try("part of a block") { run(cipher("aes-256-cbc", :decrypt, KEY256, CBC_IV), "x" * 15) }
try("nothing") { cipher("aes-256-cbc", :decrypt, KEY256, CBC_IV).final }
c = cipher("aes-128-ctr", :encrypt, KEY128, COUNTER)
buffer = +"é"
p c.update(PLAIN, buffer).equal?(buffer), hex(buffer), buffer.encoding
long = +"z" * 1000
p c.update("", long).bytesize, long
same = PLAIN.dup
p cipher("aes-128-ctr", :encrypt, KEY128, COUNTER).update(same, same).equal?(same), hex(same)
kept = "literal".dup
other = kept.dup
c.update("abc", kept)
p other, kept.bytesize
subclass = Class.new(String).new("s")
p c.update("abc", subclass).equal?(subclass)
try("frozen buffer") { c.update("a", "frozen") }
try("buffer 1") { c.update("a", 1) }
try("data 1") { c.update(1) }
try("no data") { c.update }
try("three") { c.update("a", +"", 1) }
big = "0123456789abcdef" * 65_536
c = cipher("aes-256-gcm", :encrypt, KEY256, NONCE)
sealed = run(c, big)
p sealed.bytesize, OpenSSL::Digest.hexdigest("SHA256", sealed), hex(c.auth_tag)
p run(cipher("aes-256-gcm", :decrypt, KEY256, NONCE, tag: c.auth_tag), sealed) == big

puts "== what authentication refuses"
%w[aes-256-gcm chacha20-poly1305 aes-256-ocb].each do |name|
  seal = cipher(name, :encrypt, KEY256, NONCE, aad: "header")
  data = run(seal, "attack at dawn")
  tag = seal.auth_tag
  open = lambda do |key: KEY256, iv: NONCE, aad: "header", tag: seal.auth_tag, data: nil|
    c = cipher(name, :decrypt, key, iv, aad: aad, tag: tag)
    c.update(data)
    c.final
  end
  flip = ->(s) { s = s.dup; s.setbyte(-1, s.getbyte(-1) ^ 1); s }
  try("#{name} intact") { open.(data: data).encoding }
  try("#{name} altered data") { open.(data: flip.(data)) }
  try("#{name} altered tag") { open.(data: data, tag: flip.(tag)) }
  try("#{name} altered key") { open.(data: data, key: flip.(KEY256)) }
  try("#{name} altered iv") { open.(data: data, iv: flip.(NONCE)) }
  try("#{name} altered associated data") { open.(data: data, aad: "Header") }
  try("#{name} no associated data") { open.(data: data, aad: nil) }
  try("#{name} data cut short") { open.(data: data[0..-2]) }
  try("#{name} empty tag") { open.(data: data, tag: "") }
  try("#{name} tag of 17 bytes") { open.(data: data, tag: tag + "x") }
end
seal = cipher("aes-256-gcm", :encrypt, KEY256, NONCE)
data = run(seal, "attack at dawn")
try("no tag at all") { run(cipher("aes-256-gcm", :decrypt, KEY256, NONCE), data) }
p (0..17).map { |n| cipher("aes-256-gcm", :decrypt, KEY256, NONCE, tag: "t" * n) && n rescue $!.class }
p (0..17).map { |n| seal.auth_tag(n).bytesize rescue $!.class }
try("a prefix of the tag") { run(cipher("aes-256-gcm", :decrypt, KEY256, NONCE, tag: seal.auth_tag(4)), data) }
try("a negative tag") { seal.auth_tag(-1) }
%i[auth_tag authenticated?].each { |m| try("cbc #{m}") { Cipher.new("aes-128-cbc").__send__(m) } }
try("cbc auth_tag=") { Cipher.new("aes-128-cbc").auth_tag = "t" * 16 }
try("cbc auth_data=") { Cipher.new("aes-128-cbc").auth_data = "a" }
try("cbc auth_tag_len=") { Cipher.new("aes-128-cbc").auth_tag_len = 16 }
try("cbc iv_len=") { Cipher.new("aes-128-cbc").iv_len = 12 }

puts "== lengths"
c = Cipher.new("aes-256-gcm").encrypt
[0, 1, 31, 33, 64].each { |n| try("key #{n}") { c.key = "k" * n } }
[0, 11, 13].each { |n| try("iv #{n}") { c.iv = "i" * n } }
[-1, 0, 1, 16, 129, 2**31, 2**64, nil, "1", 1.9].each { |n| try("iv_len #{n.inspect}") { c.iv_len = n; c.iv_len } }
try("iv after iv_len") { c.iv = "i" * 12 }
[16, 32, -1].each { |n| try("key_len #{n}") { c.key_len = n; c.key_len } }
[-1, 2**31].each { |n| try("ccm_data_len #{n}") { c.ccm_data_len = n } }
try("random_key") { Cipher.new("aes-256-gcm").encrypt.random_key.bytesize }
try("random_iv") { Cipher.new("aes-256-gcm").encrypt.random_iv.bytesize }

puts "== order"
try("update before a key") { Cipher.new("aes-256-cbc").encrypt.update("x") }
try("update before a key, of no String") { Cipher.new("aes-256-cbc").encrypt.update(1) }
try("final before a key") { Cipher.new("aes-256-gcm").encrypt.final }
try("encrypt forgets the key") { cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV).encrypt.update("x") }
try("reset keeps it") { hex(run(cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV).tap { |x| x.update("junk") }.reset, "x")) }
c = cipher("aes-256-gcm", :encrypt, KEY256, NONCE)
run(c, "x")
try("gcm update after final") { c.update("x") }
try("gcm final after final") { c.final }
c = cipher("aes-256-gcm", :decrypt, KEY256, NONCE, tag: "t" * 16)
c.update("x")
2.times { try("gcm final after a failure") { c.final } }
try("gcm update after a failure") { c.update("x") }
c = cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV)
hex(run(c, "x"))
try("again with an iv") { c.iv = CBC_IV; hex(run(c, "x")) }
try("initialize twice") { c.__send__(:initialize, "aes-128-cbc") }
%i[final name reset encrypt key_len dup].each { |m| try("allocate.#{m}") { Cipher.allocate.__send__(m) } }
try("allocate.update") { Cipher.allocate.update("x") }
try("allocate.key=") { Cipher.allocate.key = "x" }
try("new of an allocate") { Cipher.new(Cipher.allocate) }

puts "== copies"
c = cipher("aes-256-gcm", :encrypt, KEY256, NONCE, aad: "a")
c.update("first")
d = c.dup
p hex(d.update("second") + d.final), hex(d.auth_tag)
p hex(c.update("second") + c.final), c.auth_tag == d.auth_tag, c == d
e = Cipher.new("aes-256-gcm").encrypt
e.iv_len = 20
p e.dup.iv_len, e.clone.iv_len
f = cipher("aes-256-cbc", :encrypt, KEY256, CBC_IV).freeze
p f.dup.frozen?, f.clone.frozen?, f.update("x" * 16).bytesize
try("frozen encrypt") { f.encrypt }
try("frozen key=") { f.key = KEY256 }
try("frozen iv=") { f.iv = CBC_IV }
try("frozen pkcs5_keyivgen") { f.pkcs5_keyivgen("p") }
try("Marshal") { Marshal.dump(c) }

puts "== a cipher that is not there"
try("no such name") { Cipher.new("no-such-cipher") }
try("a NUL") { Cipher.new("aes\0cbc") }
try("not a name") { Cipher.new(1) }
try("no name") { Cipher.new }

puts "== pkcs5_keyivgen"
def keyed(*args) = hex(run(Cipher.new("aes-256-cbc").encrypt.tap { |c| c.pkcs5_keyivgen(*args) }, "x"))
try("password") { keyed("password") }
try("salt") { keyed("password", "saltsalt") }
try("iterations") { keyed("password", "saltsalt", 3) }
try("digest") { keyed("password", "saltsalt", 3, "sha256") }
try("Digest") { keyed("password", "saltsalt", 3, OpenSSL::Digest.new("sha256")) }
try("short salt") { keyed("password", "salt") }
try("no iterations") { keyed("password", nil, 0) }
try("no such digest") { keyed("password", nil, 1, "no-such-digest") }
try("no password") { keyed }
try("no String") { keyed(1) }

puts "== KDF arguments"
PB = { salt: "s", iterations: 1, length: 4, hash: "sha1" }.freeze
SC = { salt: "s", N: 2, r: 1, p: 1, length: 4 }.freeze
HK = { salt: "s", info: "i", length: 4, hash: "sha1" }.freeze
try("nothing") { KDF.pbkdf2_hmac }
try("keywords alone") { KDF.pbkdf2_hmac(**PB) }
try("a Hash") { KDF.pbkdf2_hmac("a", PB) }
try("no keywords") { KDF.pbkdf2_hmac("a") }
try("one missing") { KDF.pbkdf2_hmac("a", iterations: 1, length: 4, hash: "sha1") }
try("one unknown") { KDF.pbkdf2_hmac("a", **PB, x: 1) }
try("two unknown") { KDF.pbkdf2_hmac("a", **PB, x: 1, "y" => 2) }
try("missing and unknown") { KDF.scrypt("a", salt: "s", x: 1) }
[-1, 0, 2**31, nil, 4.7].each { |n| try("pbkdf2 length #{n.inspect}") { KDF.pbkdf2_hmac("a", **PB, length: n).bytesize } }
[-1, 0, 2.9].each { |n| try("pbkdf2 iterations #{n}") { KDF.pbkdf2_hmac("a", **PB, iterations: n).bytesize } }
try("pbkdf2 hash") { KDF.pbkdf2_hmac("a", **PB, hash: "no-such-digest") }
try("pbkdf2 hash Symbol") { KDF.pbkdf2_hmac("a", **PB, hash: :sha1) }
try("pbkdf2 salt nil") { KDF.pbkdf2_hmac("a", **PB, salt: nil) }
[-1, 0, 1, 3, 2.5, -1.5, nil, "2", 2**64, -2**63 - 1, Float::NAN].each { |n| try("scrypt N #{n.inspect}") { hex(KDF.scrypt("a", **SC, N: n)) } }
[-1, 0].each { |n| try("scrypt r #{n}") { KDF.scrypt("a", **SC, r: n) } }
[-1, 0].each { |n| try("scrypt p #{n}") { KDF.scrypt("a", **SC, p: n) } }
[-1, 0, 2**63].each { |n| try("scrypt length #{n}") { KDF.scrypt("a", **SC, length: n) } }
try("scrypt past memory") { KDF.scrypt("a", **SC, length: 2**62) }
[-1, 20 * 255, 20 * 255 + 1, 2**63].each { |n| try("hkdf length #{n}") { KDF.hkdf("a", **HK, length: n).bytesize } }
try("hkdf past memory") { KDF.hkdf("a", **HK, length: 2**62) }
p KDF.hkdf("a", **HK).encoding

puts "== nothing secret is shown"
secret = "correct horse battery staple!!!!"
c = Cipher.new("aes-256-gcm").encrypt
c.key = secret
c.iv = "secret nonce"
c.auth_data = "secret header"
c.update("secret words")
shown = [c.inspect, c.to_s, c.instance_variables.inspect]
[-> { c.key = secret[0, 20] }, -> { c.iv = secret }, -> { c.auth_tag = secret }, -> { c.final; c.update(secret) },
 -> { c.pkcs5_keyivgen(secret, secret) }, -> { c.freeze; c.key = secret },
 -> { KDF.scrypt(secret, salt: secret, N: 3, r: 1, p: 1, length: 1) },
 -> { KDF.pbkdf2_hmac(secret, salt: secret, iterations: 0, length: 1, hash: "sha1") }].each do |bad|
  bad.call
  puts "no error"
rescue => e
  shown << e.message << e.inspect
  shown.concat(e.errors) if OpenSSL::OpenSSLError === e
end
p shown.size > 18, shown.grep(/correct|staple|secret/)
