# The same calls collecting at every allocation, and where their errors say
# they were raised: a String nothing but the call holds, and the values made
# along the way.
def made(text, times = 1) = (text * times).dup

def under_stress
  GC.stress = true
  yield
ensure
  GC.stress = false
end

3.times do
  p under_stress { made("aé ", 9).chars }
  p under_stress { made("a", 30).chars.map(&:dup).join }
  p under_stress { [made(" é ", 2).strip, made("  x", 20).lstrip, made("x  ", 20).rstrip].map(&:size) }
  p under_stress { copy = made("  #{"é" * 30}\n"); [copy.strip!, copy.equal?(copy.strip!), copy.size] }
  p under_stress { made("\#{é}\n\x01", 5).dump }
  p under_stress { made("é", 30).force_encoding("BINARY").size }
  p under_stress { made("é", 30).force_encoding(Encoding::BINARY).chars.size }
  p under_stress { made("aBcD", 9).gsub(/(?<=[a-z])(?=[A-Z])/, made("_", 40)).size }
  p under_stress { made("éa", 4).gsub(//, made("-")) }
  p under_stress { copy = made("aBcD", 3); copy.gsub!(/(?=[A-Z])/, "_"); [copy, $~.begin(0), $~.pre_match] }
end

def lines(error) = error.backtrace.map { |line| line[/\d+:in .*/] }.first(2)
def failing(turn)
  case turn
  when 0 then " a".dup.freeze.strip!
  when 1 then "\xff ".rstrip
  when 2 then "a".dup.freeze.force_encoding("BINARY")
  when 3 then "a".dup.force_encoding("nope")
  when 4 then "a".dup.freeze.gsub!(//, "-")
  when 5 then "é".gsub(/(?=é)/, "\xE9".dup.force_encoding("ISO-8859-1"))
  end
end
6.times { |turn| 2.times { failing(turn) rescue puts "#{$!.class}: #{$!.message} #{lines($!)}" } }

def go(text) = [text.strip, text.chars, text.dump, text.dup.force_encoding("BINARY"), text.gsub(//, "-")]
p go("a ")

def deep(text, depth) = depth.zero? ? go(text) : deep(text, depth - 1)
p deep(" b", 500)
def endless(text) = [text.strip, text.chars, endless(text)]
begin
  endless(" c ")
rescue SystemStackError => e
  p e.class, go(" c ")
end
p Ractor.new(" é ") { |text| [text.strip, text.chars, text.dump, text.force_encoding("BINARY"), "aB".gsub(/(?=B)/, "_"), $~.begin(0)] }.value
p 4.times.map { |n| Thread.new { 200.times.map { made(" a#{n} ").strip + "aB".gsub(/(?=B)/, n.to_s) }.uniq } }.map(&:value)
