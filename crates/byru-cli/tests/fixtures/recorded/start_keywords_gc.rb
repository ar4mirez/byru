# What a Fiber or a Thread is started with, and the error when it cannot be,
# while every allocation collects.
def round(n)
  out = []
  out << Fiber.new { |a, k:, **o| ["y".dup, a, k, o] }.resume("a#{n}", k: "k#{n}", z: ["z#{n}"])
  out << Fiber.new { |*a| ["y".dup, a] }.resume("a#{n}", k: "k#{n}")
  started = Fiber.new { Fiber.yield("x".dup) }
  out << started.resume << started.resume("a#{n}", k: "k#{n}")
  begin
    Fiber.new(&lambda { |a, b| "y".dup }).resume("a#{n}")
  rescue ArgumentError => e
    out << e.message << e.backtrace.size
  end
  begin
    Fiber.new { |k: 1| "y".dup }.resume("z#{n}": "v#{n}")
  rescue ArgumentError => e
    out << e.message << e.backtrace.size
  end
  out << Thread.new("a#{n}", k: "k#{n}") { |a, k:, **o| ["y".dup, a, k, o] }.value
  out
end

GC.stress = true
made = 2.times.map { |n| round(n) }
GC.stress = false
made.each { |one| p one }
