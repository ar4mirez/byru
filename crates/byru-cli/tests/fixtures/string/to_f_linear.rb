# Two hundred thousand digits, everywhere a number read as a Float can have them.
digits = "1234567891" * 20_000
[digits, "1.#{digits}", "#{digits}e-19000", "0.#{digits}e10", "#{digits}x", digits.gsub(/.{5}(?=.)/, '\0_'),
 "1e#{digits}", "0x#{digits}"].each do |text|
  text.to_f
  Float(text, exception: false)
end
"1.#{digits}+2.#{digits}i".to_c
puts "read"
