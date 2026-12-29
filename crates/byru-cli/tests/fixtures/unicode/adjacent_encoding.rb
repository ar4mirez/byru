# coding: us-ascii
# The encoding of adjacent and interpolated literals: a part with a `\u` escape
# past ASCII makes the whole UTF-8, whatever the file is in.
def show(*literals) = puts(literals.map { |literal| literal.encoding.name }.join(" "))

show "a" "\u00e9", "\u00e9" "a", "" "\u00e9", "#{1}\u00e9", "\u00e9#{1}", "\u00e9" "#{1}" "a"
show "a" "b", "a" "\u0061", "#{1}\u0061", "#{1}a", "a" "\xff", "#{1}\xff"
show :"#{1}\u00e9", :"#{1}\u{e9}", :"#{1}a", `echo #{1}\u00e9`
show <<~ONE, <<~TWO
  a\u00e9
  b
ONE
  #{1}\u0061
  b
TWO

# The same in files of other encodings. Each line of `sources` is a literal,
# with `<E9>` for a byte; it prints the literal's encoding and its bytes. The
# command literal answers its own text.
def `(command) = command
def in_file(coding, sources)
  sources.each_line(chomp: true) do |source|
    code = source.b.gsub(/<(\h\h)>/) { $1.hex.chr }
    Array(eval("# coding: #{coding}\nx = 1\n".b + code)).each do |literal|
      text = literal.to_s
      puts "#{coding} #{source} #{literal.encoding} #{text.valid_encoding?} #{text.b.dump}"
    end
  end
end

# A `\u` past ASCII is an escape in each kind of literal, but CRuby leaves the
# elements of a `%I[]` in the file's encoding.
["iso-8859-1", "shift_jis"].each { |coding| in_file coding, <<~'SOURCES' }
  "a" "\u00e9"
  %Q(\u00e9) "a"
  "\u00e9#{x}"
  "#{x}\u00e9"
  <<~X<0A>  a<0A>  \u00e9 #{x}<0A>X
  `\u00e9#{x}`
  `#{x}\u00e9`
  <<~`X`<0A>  a<0A>  \u00e9 #{x}<0A>X
  :"\u00e9#{x}"
  :"#{x}\u00e9"
  {"\u00e9#{x}": 1}.keys
  %W[\u00e9#{x} #{x}\u00e9]
  %I[\u00e9#{x} #{x}\u00e9]
SOURCES

# A backslash and a `u` are no escape in a raw literal, nor after a backslash.
in_file "iso-8859-1", <<~'SOURCES'
  "C:" '\users\<E9>'
  %q(\users\<E9>) "C:"
  <<~'X'<0A>  a<0A>  \user <E9><0A>X
  "\\user<E9>#{x}"
  `\\user<E9>#{x}`
  :"\\user<E9>#{x}"
  :"#{x}\\user<E9>"
SOURCES

# Nor when the backslash is the second byte of a character.
["shift_jis", "windows-31j", "gbk", "gb18030"].each { |coding| in_file coding, <<~'SOURCES' }
  "<95><5C>user#{x}"
  "#{x}<95><5C>user"
  "" '<95><5C>user'
  <<~X<0A>  a<0A>  <95><5C>user #{x}<0A>X
  `<95><5C>user#{x}`
  :"<95><5C>user#{x}"
  :"#{x}<95><5C>user"
  %I[<95><5C>user#{x}]
SOURCES
