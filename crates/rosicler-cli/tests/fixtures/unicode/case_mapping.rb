# Case mapping in the encodings that change ASCII letters alone.
def show(x) = x.is_a?(String) ? "#{x.encoding}:#{x.unpack1("H*")}" : x.inspect
def try = (yield rescue "#{$!.class}: #{$!.message}")
NAMES = %w[GB18030 GBK EUC-JP Shift_JIS Windows-31J Big5 EUC-KR EUC-TW CP949 KOI8-R IBM437 ISO-8859-6]
NAMES.each do |n|
  # A letter, a two-byte character whose second byte is an ASCII letter's in
  # some of these, and a character cut short.
  ["aZ", "\x81\x61\x81\x5aZa", "\xb0\xa1bC", "bC\x81", ""].each do |t|
    s = t.b.force_encoding(n)
    row = [:upcase, :downcase, :swapcase, :capitalize].flat_map { |m| [show(try { s.send(m) }), show(try { s.send(m, :ascii) })] }
    puts "#{n} #{t.b.dump} #{row.join(" ")} #{show(try { s.downcase(:fold) })} #{show(try { s.casecmp?(s.dup) })}"
  end
end
%w[ISO-8859-1 Windows-1252].each { |n| puts "#{n} #{show("aZ".encode(n).swapcase)} #{show("\xe9Z".b.force_encoding(n).downcase(:ascii))}" }
# `casecmp` compares a broken String's bytes, and a second byte as it is.
%w[GB18030 EUC-JP].each do |n|
  a, b, c, d, e = ["bC\x81", "Bc\x81", "Bc\x82", "\x81a", "\x81A"].map { |t| t.b.force_encoding(n) }
  puts "#{n} #{a.casecmp(b)} #{a.casecmp(c)} #{d.casecmp(e)}"
end
