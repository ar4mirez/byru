# `Random.urandom` in threads, forked children and Ractors: no two are given
# the same bytes, and the bytes of each are whole.

def whole?(texts) = texts.all? { |text| text.bytesize == 24 && text.encoding == Encoding::BINARY }

threads = Array.new(8) { Thread.new { Array.new(200) { Random.urandom(24) } } }.flat_map(&:value)
p threads.size, threads.uniq.size, whole?(threads)

Random.urandom(24)
children = Array.new(4) do
  reader, writer = IO.pipe(binmode: true)
  pid = fork do
    reader.close
    writer.write(Array.new(50) { Random.urandom(24) }.join)
    writer.close
    exit!(0)
  end
  writer.close
  [pid, reader]
end
ours = Array.new(50) { Random.urandom(24) }
theirs = children.flat_map do |pid, reader|
  text = reader.read
  Process.wait(pid)
  text.unpack("a24" * (text.bytesize / 24))
end
p theirs.size, whole?(theirs), (ours + theirs).uniq.size

ractors = Array.new(4) { Ractor.new { Array.new(50) { Random.urandom(24) } } }.flat_map(&:value)
p ractors.size, whole?(ractors), (ractors + ours).uniq.size

p Ractor.new { Random.urandom(-1) rescue [$!.class, $!.message] }.value
p Ractor.new { Random.urandom(2_500_000).bytesize }.value
