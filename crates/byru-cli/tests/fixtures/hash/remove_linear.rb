# How the time taken to take pairs out of a Hash and store them again grows with
# the Hash: whichever pair is taken, the same one each time, as a queue, as a
# cache, and going over a Hash that was large and is nearly empty. Each does `n`
# steps on `n` pairs, and eight times both, and the ratio is printed: about 8
# where a step costs the same whatever the size, 64 where it costs the size.

def seconds
  started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
  yield
  Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
end

# The best of a few, so a pause elsewhere does not count as the Hash's.
def ratio(name, short, tries = 3)
  times = [short, short * 8].map do |count|
    (1..tries).map { yield(count) }.min
  end
  puts "#{name} #{(times[1] / times[0]).round(1)}"
end

def filled(n) = (0...n).to_h { |i| [i, i] }

ratio("delete", 1000) do |n|
  h = filled(n)
  seconds { i = 0; while i < n; k = i * 7 % n; h.delete(k); h[k] = i; i += 1; end }
end

ratio("same-key", 1000) do |n|
  h = filled(n)
  seconds { i = 0; while i < n; h.delete(5); h[5] = i; i += 1; end }
end

ratio("queue", 1000) do |n|
  h = filled(n)
  seconds { i = 0; while i < n; h.shift; h[n + i] = i; i += 1; end }
end

ratio("cache", 1000) do |n|
  h = filled(n)
  seconds do
    i = 0
    while i < n
      k = i * 7 % (n * 2)
      held = h.delete(k)
      h.shift unless held
      h[k] = held || i
      i += 1
    end
  end
end

ratio("emptied", 1000) do |n|
  h = filled(n)
  (n - 1).times { |i| h.delete(i) }
  seconds { i = 0; while i < n; h.each { |k, v| v }; i += 1; end }
end
