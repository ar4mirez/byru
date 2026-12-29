# Unicode's GraphemeBreakTest.txt, whose path is the argument: every line's
# text split as it says, by the String methods and by `\X`, in UTF-8 and in
# UTF-16 and UTF-32.
lines = failures = 0
File.foreach(ARGV.fetch(0), encoding: "UTF-8") do |line|
  spelled = line[/\A[^#]*/].strip
  next if spelled.empty?
  lines += 1
  want = spelled.split("÷").map { |cluster| cluster.scan(/\h+/).map(&:hex).pack("U*") }.reject(&:empty?)
  text = want.join
  got = {"UTF-8" => text.grapheme_clusters, "\\X" => text.scan(/\X/)}
  %w[UTF-16LE UTF-16BE UTF-32LE UTF-32BE].each do |name|
    got[name] = text.encode(name).each_grapheme_cluster.map { |cluster| cluster.encode("UTF-8") }
  end
  got.each do |how, clusters|
    next if clusters == want
    failures += 1
    puts "#{how}: #{spelled} is #{clusters.map(&:dump)}"
  end
end
puts "#{lines} lines, #{failures} failures"
