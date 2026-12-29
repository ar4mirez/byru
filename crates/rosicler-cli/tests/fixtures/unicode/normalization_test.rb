# Unicode's NormalizationTest.txt, whose path is the argument: every line's
# five columns in every form, and characters the first part does not list, which
# each form leaves alone: all of those near one it does, and one in 64 of the
# rest. Of the lines, the 11,172 Hangul syllables, which are arithmetic and not
# in a table, are read one in 19, a step that takes in every letter. A column is
# normalized as one text, of a line for each of the file's, since a newline
# joins with nothing.
FORMS = {nfc: [1, 1, 1, 3, 3], nfd: [2, 2, 2, 4, 4], nfkc: [3] * 5, nfkd: [4] * 5}.freeze

columns = Array.new(5) { "".dup }
listed = {}
part = nil
lines = 0
File.foreach(ARGV.fetch(0), encoding: "UTF-8") do |line|
  part = line[5] if line.start_with?("@Part")
  next if line.start_with?("#", "@")
  code = line.to_i(16)
  listed[code] = true if part == "1"
  next if (0xac00..0xd7a3).cover?(code) && line.index(";") == 4 && (code - 0xac00) % 19 != 0
  lines += 1
  line.split(";", 6).first(5).each_with_index do |column, at|
    text = columns[at]
    column.split.each { |code| text << code.hex }
    text << 10
  end
end

failures = 0
check = lambda do |form, given, wanted|
  got = given.unicode_normalize(form)
  unless got == wanted
    given.lines.zip(wanted.lines, got.lines) do |from, to, was|
      next if to == was
      failures += 1
      puts "#{form} of #{from.dump} is #{was&.dump}, not #{to.dump}" if failures <= 10
    end
  end
  failures += 1 unless got.unicode_normalized?(form)
end

FORMS.each do |form, wants|
  wants.each_with_index { |want, at| check.(form, columns[at], columns[want]) }
end
near = [0..0x33ff, 0xa000..0xabff, 0xf900..0x12fff, 0x1d000..0x1d3ff]
codes = near.flat_map(&:to_a) | (0..0x10ffff).step(64).to_a
others = codes.reject { |code| listed[code] || (0xd800..0xdfff).cover?(code) }
same = "".dup
others.each { |code| same << code << 10 }
FORMS.each_key { |form| check.(form, same, same) }
puts "#{lines} lines, #{others.size} other characters, #{failures} failures"
