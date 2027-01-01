# A write bigger than a pipe holds, while another thread reads the other end:
# the write takes what fits and waits for the rest, so the reader runs. Then
# the same through the write buffer, whose flush waits too, and `syswrite`,
# which takes what fits of a full pipe once there is room.
r, w = IO.pipe
reader = Thread.new { r.read.bytesize }
w.write("x" * 1_000_000)
w.close
p reader.value

r, w = IO.pipe
w.sync = false
reader = Thread.new { r.read.bytesize }
w.write("x" * 1_000_000)
w.write("y" * 100)
w.flush
w.write("z" * 10)
w.close
p reader.value

# What a pipe holds is the system's to say: Linux makes them of a page or two
# for a user who has many. So the reader goes by what the first write took,
# and the second time round the pipe is one page (`F_SETPIPE_SZ`).
[nil, 4096].each do |size|
  r, w = IO.pipe
  w.fcntl(1031, size) if size && RUBY_PLATFORM.include?("linux")
  held = w.syswrite("x" * 1_000_000)
  p held.between?(1, 999_999)
  reader = Thread.new { sleep 0.2; [r.read(held / 4), r.read(held - held / 4 + 10)] }
  p w.syswrite("y" * 10)
  first, rest = reader.value
  p first == "x" * (held / 4), rest == "x" * (held - held / 4) + "y" * 10
end
