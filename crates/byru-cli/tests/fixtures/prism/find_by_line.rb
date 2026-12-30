require "prism"

def add(a) = a + 1

def frame
  add(1)
  caller_locations(0, 1).first
end

doubler = proc { |x| x * 2 }
tripler = ->(y) { y * 3 }

[method(:add), doubler, tripler, frame].each do |target|
  node = Prism.find(target)
  puts "#{node.class}: #{node&.slice}"
end
