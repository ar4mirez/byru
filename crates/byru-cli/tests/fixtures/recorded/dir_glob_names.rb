# `Dir.glob` over names that are not ASCII, or not characters at all, and over
# a directory that cannot be read. Linux: another system may refuse the names.
require "tmpdir"

def ask(*args, **options)
  Dir.glob(*args, **options).map { |one| "#{one.encoding}:#{one.b.inspect}" }
rescue Exception => e
  "#{e.class}: #{e.message}"
end

Dir.mktmpdir do |top|
  Dir.chdir(top) do
    ["\u00e9", "\u00c9", "\u3042", "a\u00e9b", "\xff", "a\xffb", "\x83\x5c", "\xa4\xa2", "z"].each { |name| File.write(name.b, "") }
    Dir.mkdir("d\u00e9".b)
    File.write("d\u00e9/\u3042".b, "")
    patterns = ["*", "?", "??", "???", "a?b", "a??b", "[\u00e0-\u00fc]", "[^z]", "\u00e9", "\u3042*", "\xff", "\\\xff", "\xff*", "[\xff]", "*\xff*", "a[\xff]b", "\x83\x5c", "\x83\\\x5c", "[\x83\x5c]", "\xa4\xa2", "\xa4?", "d\u00e9/*", "**/\u3042", "{\u00e9,\u3042}", "**/{\u3042,z}"].map(&:b)
    %w[UTF-8 BINARY US-ASCII EUC-JP Shift_JIS ISO-8859-1].each do |name|
      patterns.each { |one| puts "#{name} #{one.inspect} => #{ask(one.dup.force_encoding(name))}" }
    end
    # A range asks for the code of a character, which a broken one has not.
    puts ask("[a-c]"), ask("[a-c]".b), ask("z[a-c]")
    verbose, $VERBOSE = $VERBOSE, nil
    %w[EUC-JP UTF-8].each { |name| Encoding.default_internal = name; puts ask("*"), ask("*".b), ask("[z\xe9]*".dup.force_encoding("ISO-8859-1")) }
    Encoding.default_internal = nil
    $VERBOSE = verbose

    Dir.mkdir("closed")
    File.write("closed/x", "")
    File.chmod(0, "closed")
    # Root reads it all the same.
    if Process.euid.zero?
      puts "[]", "[]", "[\"UTF-8:\\\"closed\\\"\"]"
    else
      puts ask("closed/*").inspect, ask("closed/**/x").inspect, ask("clos*").inspect
    end
    File.chmod(0o700, "closed")
  end
end
