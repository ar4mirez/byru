# Two hundred thousand digits, everywhere a String is read as a whole number.
require "bigdecimal"
digits = "1234567123" * 20_000
[digits, "-#{digits}", "#{digits}x", digits.gsub(/.{5}(?=.)/, '\0_'), "0" * 200_000 + digits].each do |text|
  text.to_i
  text.to_i(36)
  text.hex
  text.oct
  Integer(text, 10, exception: false)
end
Rational(digits)
"1.#{digits}".to_r
BigDecimal(digits)
BigDecimal("1.#{digits}")
puts "read"
