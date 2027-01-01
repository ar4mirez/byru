# The same in a Ractor.
inside = Ractor.new do
  takes = lambda { |a| a }
  caught = begin
    Fiber.new(&takes).resume
  rescue ArgumentError => e
    e.message
  end
  keyword = begin
    Fiber.new { |k:| k }.resume(z: 1)
  rescue ArgumentError => e
    e.message
  end
  threaded = Thread.new do
    Fiber.new(&takes).resume
  rescue ArgumentError => e
    e.message
  end
  [caught, keyword, threaded.value, Fiber.new(&takes).resume(5), Fiber.new { |k: 1, **o| [k, o] }.resume(k: 2, z: 3),
   Thread.new(1, k: 2) { |a, k: 1| [a, k] }.value]
end
p inside.value

out = Ractor.new do
  Thread.current.report_on_exception = false
  Fiber.new(&lambda { |a| a }).resume
end
begin
  out.value
rescue Ractor::RemoteError => e
  p e.cause.class, e.cause.message
end
