# Each Ractor, and each thread and fiber in one, has its own `$~` (#130).
def clobber = ("zz" =~ /(z)/)
def deep; [1].each { [1].each { return Ractor.new { "x1" =~ /(\d)/; clobber; [1].each { [2].each { "y2" =~ /(\d)/ } }; $1 } } }; end
p deep.value
p Ractor.new { Thread.new { "x3" =~ /(\d)/; clobber; $1 }.value }.value
p Ractor.new { "x1" =~ /(\d)/; f = Fiber.new { "x4" =~ /(\d)/; clobber; Fiber.yield $1; $1 }; [f.resume, $1, f.resume] }.value
def m; "x5" =~ /(\d)/; clobber; $1; end
p Ractor.new { m }.value
sp = Ractor.shareable_proc { "x6" =~ /(\d)/; $1 }
p sp.call, Ractor.shareable?(sp), Ractor.new(sp) { |q| q.call }.value, Ractor.shareable?(sp)
