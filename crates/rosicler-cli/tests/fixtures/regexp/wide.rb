# Every operation that matches, on UTF-16 and UTF-32 text in both byte orders,
# with odd bytes, lone surrogates and the encodings a pattern cannot meet. `wide.out` beside this file is what ruby
# 4.0.9 prints; regenerate it with
#
#   ruby -W0 crates/rosicler-cli/tests/fixtures/regexp/wide.rb > crates/rosicler-cli/tests/fixtures/regexp/wide.out
def t(label)
  r = yield
  r = r.inspect rescue r = "INSPECT #{$!.class}"
  puts "#{label}: #{r}"
rescue Exception => e
  puts "#{label}: #{e.class}: #{e.message.b.inspect}"
end
%w[UTF-16LE UTF-16BE UTF-32LE UTF-32BE].each do |n|
  puts "== #{n}"
  e = ->(s){ s.encode(n) }
  re = ->(s, o=0){ Regexp.new(e[s], o) }
  t("source"){ [re["a"].encoding, re["a"].fixed_encoding?, re["é"].fixed_encoding?, re["a"].options, re["a"].source.encoding] }
  t("to_s"){ re["aé"].to_s }
  t("inspect"){ re["aé"].inspect }
  t("match"){ m = re["(?<x>b+)(c)?"].match(e["aé😀bbd"]); [m.pre_match, m[0], m[e["x"]], m[2], m.post_match, m.begin(0), m.end(0), m.byteoffset(0), m.offset(e["x"]), m.names] }
  t("literal regexp"){ /a/ =~ e["a"] }
  t("literal regexp empty subj"){ /a/ =~ e[""] }
  t("literal emptysubj2"){ // =~ e[""] }
  t("wide re, utf8 subj"){ re["a"] =~ "a" }
  t("wide re, utf8 empty subj"){ re["a"] =~ "" }
  t("wide re ascii subj us"){ re["a"] =~ "a".force_encoding("US-ASCII") }
  t("odd"){ re["a"] =~ (e["ba"].b + "\x00".b).force_encoding(n) }
  t("odd match?"){ re["a"].match? (e["ba"].b + "\x00".b).force_encoding(n) }
  lone = n.start_with?("UTF-16") ? (n.end_with?("LE") ? "\x00\xd8" : "\xd8\x00") : (n.end_with?("LE") ? "\x00\xd8\0\0" : "\0\0\xd8\x00")
  t("lone hi"){ re["a"] =~ (e["b"].b + lone.b).force_encoding(n) }
  t("lone re"){ Regexp.new(lone.dup.force_encoding(n)) }
  t("scan"){ e["a1b22"].scan(re["\\d+"]) }
  t("scan str"){ e["a1b22"].scan(e["2"]) }
  t("gsub"){ e["a1b22"].gsub(re["\\d+"], e["X"]) }
  t("gsub backref"){ e["a1b22"].gsub(re["(\\d)"], e["<\\1>"]) }
  t("gsub backref0"){ e["a1b22"].gsub(re["(?<n>\\d)"], e["<\\k<n>\\0\\\\>"]) }
  t("gsub utf8 repl"){ e["a1b22"].gsub(re["\\d+"], "X") }
  t("gsub utf8 empty repl"){ e["a1b22"].gsub(re["\\d+"], "") }
  t("gsub blk"){ e["a1b22"].gsub(re["\\d+"]){ $&+$& } }
  t("gsub blk utf8"){ e["a1b22"].gsub(re["\\d+"]){ "z" } }
  t("gsub hash"){ e["a1b22"].gsub(re["\\d+"], {e["1"]=>e["one"]}) }
  t("gsub str"){ e["a1b22"].gsub(e["2"], e["X"]) }
  t("gsub empty"){ e["aé😀"].gsub(re[""], e["-"]) }
  t("sub"){ e["a1b22"].sub(re["\\d+"], e["X"]) }
  t("sub!"){ s=e["a1b22"]; s.sub!(re["\\d+"], e["X"]); s }
  t("split"){ e["a, b,c"].split(re[",\\s*"]) }
  t("split cap"){ e["a, b,c"].split(re["(,)\\s*"]) }
  t("split empty"){ e["aé😀b"].split(re[""]) }
  t("split sp re"){ e["a b  c"].split(re[" "]) }
  t("split lim"){ e["a, b,c"].split(re[",\\s*"], 2) }
  t("index"){ e["aé😀bab"].index(re["b"]) }
  t("index 4"){ e["aé😀bab"].index(re["b"], 4) }
  t("index -1"){ e["aé😀bab"].index(re["b"], -1) }
  t("byteindex"){ e["aé😀bab"].byteindex(re["b"]) }
  t("byteindex 4"){ e["aé😀bab"].byteindex(re["b"], 4) }
  t("byteindex 1"){ e["aé😀bab"].byteindex(re["b"], 1) }
  t("byteindex 6"){ e["aé😀bab"].byteindex(re["b"], 6) }
  t("rindex"){ e["aé😀bab"].rindex(re["b"]) }
  t("rindex 4"){ e["aé😀bab"].rindex(re["b"], 4) }
  t("rindex empty"){ e["aé😀bab"].rindex(re[""], 2) }
  t("byterindex"){ e["aé😀bab"].byterindex(re["b"]) }
  t("byterindex sur"){ e["aé😀bab"].byterindex(re[""], 8) }
  t("rindex emoji"){ e["aé😀b😀b"].rindex(re["."], 4) }
  t("slice"){ e["aé😀bab"][re["é(.)"], 1] }
  t("slice!"){ s=e["aé😀bab"]; [s.slice!(re["é."]), s] }
  t("[]="){ s=e["aé😀bab"]; s[re["é(.)"],1]=e["Z"]; s }
  t("start_with"){ [e["aéb"].start_with?(re["aé"]), e["aéb"].start_with?(re["é"]), $~] }
  t("partition"){ e["aé😀bab"].partition(re["b"]) }
  t("rpartition"){ e["aé😀bab"].rpartition(re["b"]) }
  t("=== "){ re["b"] === e["ab"] }
  t("str match str"){ e["ab"].match(e["b"]) }
  t("str match? str"){ e["ab"].match?(e["b"]) }
  t("match pos"){ re["b"].match(e["b😀b"],1).begin(0) }
  t("match pos neg"){ re["b"].match(e["b😀b"],-2).begin(0) }
  t("case"){ [re["É", 1]=~e["é"], re["é",1]=~e["É"], re["ß",1]=~e["ss"], re["ss",1]=~e["ß"], re["ß",1]=~e["ẞ"], re["s",1]=~e["ſ"], re["k",1]=~e["\u212a"], re["ﬁ",1]=~e["fi"], re["[ß]",1]=~e["ss"], re["\\A[^x]\\z",1]=~e["ß"]] }
  t("classes"){ [re["\\w+"]=~e["é"], re["[[:alpha:]]+"].match(e["1éa"])&.[](0), re["\\s"]=~e["\u3000"], re["[[:space:]]"]=~e["\u3000"], re["\\d"]=~e["٣"], re["[[:digit:]]"]=~e["٣"], re["\\h"]=~e["f"], re["\\p{Han}"]=~e["a漢"], re["\\p{L}+"].match(e["1éa"])&.[](0), re["[é-ü]"]=~e["ñ"], re["[😀-😎]"]=~e["a😃"], re["[^a]"]=~e["a😃"]] }
  t("bound"){ [re["\\b"]=~e[" é"], re["\\B"]=~e["é"], e["é a b"].gsub(re["\\b"], e["|"])] }
  t("anchors"){ [re["^b"]=~e["a\nb"], re["a$"]=~e["a\nb"], re["b\\Z"]=~e["ab\n"], re["b\\z"]=~e["ab\n"], re["\\Ab"]=~e["ab"], re["^"].match(e["a\n"],1), re["$"]=~e["ab\n"]]}
  t("newline like"){ [re["^b"]=~e["a\u0a00b"], re["^b"]=~e["a\u000ab"], re["a$"]=~e["a\u0a00b"], re["."]=~e["\u0a00"], re["."]=~e["\n"], re["."]=~e["\u000a"], re["a.b"]=~e["a\u0a0ab"]]}
  t("lookbehind"){ [re["(?<=é)😀"]=~e["é😀"], re["(?<!é)😀"]=~e["é😀"], re["(?<=ab|c)x"]=~e["abx"], re["(?<=ß)x",1]=~e["ßx"], re["(?<=ß)x",1]=~e["ssx"], re["(?<=ss)x",1]=~e["ßx"]]}
  t("backref"){ [re["(é)\\1"]=~e["éé"], re["(é)\\1",1]=~e["éÉ"], re["(ß)\\1",1]=~e["ßẞ"]]}
  t("\\X \\R"){ [re["\\X"].match(e["e\u0301x"])[0], re["\\R"].match(e["a\r\nb"])[0], re["\\X"].match(e["\r\n"])[0]] }
  t("escapes"){ [re["\\u00e9"]=~e["é"], re["\\u{1f600}"]=~e["a😀"], re["\\x61"]=~e["ba"]] }
  t("esc \\xe9"){ re["\\xe9"]=~e["é"] }
  t("esc \\n"){ re["\\n"]=~e["a\n"] }
  t("esc oct"){ re["\\141"]=~e["a"] }
  t("ext"){ Regexp.new(e["a b # c\n d"], Regexp::EXTENDED) =~ e["abd"] }
  t("named to_h"){ re["(?<y>\\d+)-(?<m>\\d+)"].match(e["2020-11"]).named_captures }
  t("values"){ re["(?<y>\\d+)-(?<m>\\d+)"].match(e["2020-11"]).then{|m| [m.to_a, m.captures, m.to_s, m.values_at(1,2), m.inspect] } }
  t("$~ specials"){ re["b"] =~ e["abc"]; [$`, $&, $', $+] }
  t("absent"){ re["(?~ab)"].match(e["xxab"])[0] }
  t("fold pos class"){ [re["[a-z]",1]=~e["K"], re["[a-z]",1]=~e["\u212a"], re["[[:upper:]]",1]=~e["é"], re["[[:lower:]]",1]=~e["ß"], re["\\A[[:lower:]]\\z",1]=~e["ss"]] }
end

# StringScanner, by its own positions, which are bytes.
require "strscan"
%w[UTF-16LE UTF-16BE UTF-32LE UTF-32BE].each do |n|
  e = ->(s) { s.encode(n) }
  re = ->(s) { Regexp.new(e[s]) }
  s = StringScanner.new(e["key: é😀 = 42"])
  t("strscan #{n}") { [s.scan(re["(?<k>\\w+):"]), s[1], s.pos, s.charpos, s.skip(re["\\s*"]), s.check(re["é."]), s.scan_until(re["="]), s.pre_match, s.rest, s.scan(re["x"]), s.exist?(re["\\d"]), s.getch, s.scan(re["\\d+"]), s.eos?] }
end

# UTF-16 and UTF-32 with no byte order are dummies: no pattern is in one, and
# none meets one.
def d(label)
  r = yield
  puts "#{label}: #{r.inspect[0, 150]}"
rescue Exception => e
  puts "#{label}: #{e.class}: #{e.message.b.inspect[0, 190]}"
end
%w[UTF-16 UTF-32].each { |n|
  a = "a".encode("#{n}LE").b.force_encoding(n); s = "\uFEFFa".encode("#{n}BE").b.force_encoding(n)
  d("#{n} new") { Regexp.new(a) }; d("#{n} new bom") { Regexp.new(s) }
  d("#{n} lit") { /a/ =~ s }; d("#{n} litne") { /a/n =~ s }; d("#{n} fixed") { /é/ =~ s }
  d("#{n} blank") { /\A[[:space:]]*\z/.match?(s) }; d("#{n} empty") { /a/ =~ "".b.force_encoding(n) }
  d("#{n} index") { s.index("a") }; d("#{n} idx") { s.index(s) }; d("#{n} split") { s.split(s) }; d("#{n} split ws") { s.split }; d("#{n} union") { Regexp.union(s) }; d("#{n} union2") { Regexp.union(s, "a") }; d("#{n} esc") { Regexp.escape(s) }
  d("#{n} scan") { s.scan(s) }; d("#{n} sub") { s.sub(s, "") }; d("#{n} start") { s.start_with?(/a/) }; d("#{n} valid") { [s.valid_encoding?, s.length] }; d("#{n} interp") { /#{s}/ } }
[0x7fffffff, 0x80000041, 0x110000, 0xffffffff, 0xd800, 0x10ffff].each { |c|
  %w[UTF-32LE UTF-32BE].each { |n| s = [c].pack(n == "UTF-32LE" ? "V" : "N").force_encoding(n)
    d("#{n} %x" % c) { [s.valid_encoding?, s.length] }
    any, neg, w, x = [".", "[^a]", "\\w", "\\X"].map { |r| Regexp.new(r.encode(n)) }
    d("  m") { [any =~ s, neg =~ s, w =~ s, x =~ s] } } }
