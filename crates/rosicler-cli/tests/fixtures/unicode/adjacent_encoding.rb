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
