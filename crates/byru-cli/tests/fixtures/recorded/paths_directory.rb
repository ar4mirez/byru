# A relative path made absolute in a working directory whose name is not in the
# filesystem's encoding, which macOS does not let one have.
require "tmpdir"

def show
  value = yield
  # The encoding of "." and "/" is not always the path's.
  "#{value.inspect} #{value.encoding if value != "." && value != "/"} #{value.class}"
rescue Exception => e
  "#{e.class}: #{e.message}"
end

Dir.mktmpdir do |top|
  top = File.realpath(top)
  strange = "#{top}/\xe9t\xe9".b
  Dir.mkdir(strange)
  Dir.chdir(strange) do
    ["a/b", "é", "é".b, "a".encode("US-ASCII"), "é".encode("ISO-8859-1")].each do |path|
      puts show { File.absolute_path(path) }.gsub(top, "TOP"), show { File.expand_path(path) }.gsub(top, "TOP")
    end
  end
end
