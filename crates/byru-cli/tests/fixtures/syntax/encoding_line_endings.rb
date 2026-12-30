# The line endings Emacs writes after an encoding's name, for encodings that
# are not UTF-8. Ruby 4.0's two parsers differ: `--parser=parse.y` reads the
# name, and the default one, an older Prism, refuses the file. Byru reads the
# name, so the `.out` beside this is `ruby --parser=parse.y`'s.
require "tmpdir"

Dir.mktmpdir do |dir|
  %w[euc-jp-unix EUC-JP-DOS euc-jp-mac shift_jis-unix binary-dos big5-mac iso-8859-1-unix].each do |name|
    file = File.join(dir, "f.rb")
    File.binwrite(file, "# -*- coding: #{name} -*-\n$seen = [__ENCODING__, '\xA4\xA2'.encoding, '\xA4\xA2'.size]\n".b)
    load file
    puts "#{name}: #{$seen.join(" ")}"
  end
end
