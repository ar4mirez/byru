# A block written in a string `eval` keeps the variables its own parameter
# list declares, whatever the scopes around the eval call theirs.
def t(name)
  shown = begin
    yield.inspect
  rescue Exception => e
    "#{e.class}: #{e.message.lines.first&.chomp}"
  end
  puts "#{name}: #{shown}"
end

# Every kind of parameter, by proc, lambda and yield.
LISTS = {
  "plain" => ["a", [1]],
  "optional" => ["a = 1", []],
  "optional reads another" => ["x, a = x", [4]],
  "rest" => ["*a", [1, 2]],
  "post" => ["*x, a", [1, 2]],
  "bracket" => ["(a, b)", [[1, 2]]],
  "bracket second" => ["(b, a)", [[1, 2]]],
  "bracket splat" => ["(x, *a)", [[1, 2]]],
  "bracket splat first" => ["(*a, x)", [[1, 2]]],
  "bracket after splat" => ["(*x, a)", [[1, 2]]],
  "bracket only splat" => ["(*), a", [[1, 2], 3]],
  "nested bracket" => ["x, (y, (b, a))", [1, [2, [3, 4]]]],
  "nested bracket splat" => ["x, (y, (b, *a))", [1, [2, [3, 4]]]],
  "post bracket" => ["*x, (b, a)", [1, [2, 3]]],
  "block-local" => ["x; a", [1]],
  "block-local alone" => ["; a", []],
  "two block-locals" => ["x; b, a", [1]],
  "bracket and block-local" => ["(x, b); a", [[1, 2]]],
}
KEYWORDS = {
  "keyword" => "a: 1",
  "required keyword" => "a:",
  "keyword rest" => "**a",
}
LISTS.each do |name, (list, args)|
  t("proc #{name}") { a = 7; b = 8; r = eval("proc { |#{list}| s = a; a = 2; b = 3; [s, a] }").call(*args); [r, a, b] }
  t("lambda #{name}") { a = 7; r = eval("->(#{list}) { s = a; a = 2; [s, a] }").call(*args); [r, a] }
  t("each #{name}") { a = 7; r = nil; eval("[args].each { |(#{list.sub(/;.*/, "")})#{list[/;.*/]}| r = a; a = 2 }") if list !~ /=|\A;/; [r, a] }
  t("unassigned #{name}") { a = 7; eval("proc { |#{list}| }").call(*args); a }
end
KEYWORDS.each do |name, list|
  t("proc #{name}") { a = 7; r = eval("proc { |#{list}| s = a; a = 2; s }").call(a: 5); [r, a] }
  t("lambda #{name}") { a = 7; r = eval("->(#{list}) { s = a; a = 2; s }").call(a: 5); [r, a] }
end
t("bracket beside a keyword") { a = 7; k = 8; eval("proc { |(a, b), k: 0| [a, b, k] }").call([1, 2], k: 3).then { |r| [r, a, k] } }
t("block") { a = 7; r = eval("proc { |&a| a.call }").call { 5 }; [r, a] }
t("lambda block") { a = 7; r = eval("->(x; a) { a = x }").call(5); [r, a] }

# Every way into an eval.
t("loop") { a = 7; eval("[5].each { |x; a| a = x }"); a }
t("starts nil") { a = 7; eval("[5, 6].map { |x; a| [a, a = x] }") }
t("Binding#eval") { a = 7; b = binding; b.eval("[5].each { |x; a| a = x }"); [a, b.local_variable_get(:a)] }
t("instance_eval") { a = 7; Object.new.instance_eval("[5].each { |x; a| a = x }"); a }
t("class_eval") { a = 7; Class.new.class_eval("[5].each { |x; a| a = x }"); a }
t("module_eval") { a = 7; Module.new.module_eval("[[5, 6]].each { |(b, a)| a += 1 }"); a }
t("eval in an eval") { a = 7; eval("eval('[5].each { |x; a| a = x }'); a") }
t("eval in such a block") { a = 7; r = eval("proc { |x; a| eval('a = x'); a }").call(5); [r, a] }
t("block in an eval in such a block") { a = 7; r = eval("proc { |x; a| a = 1; eval('[x].each { |y; a| a = y }'); a }").call(5); [r, a] }
t("eval in a block") { a = 7; [1].each { |x; a| eval("[5].each { |y; a| a = y }; a = x") }; a }
t("eval's own") { eval("zz = 1; [5].each { |x; zz| zz = x }; zz") }
t("caller's and eval's") { a = 7; eval("z = 1; [5].each { |x; a, z| a = z = x }; [a, z]") }
def in_method(a, b = 8) = (eval("[[5, 6]].each { |(a, b); c| c = a + b }"); [a, b])
t("a method's parameters") { in_method(7) }
def in_anonymous(*, **, &) = eval("proc { |x; a| a = x; a }").call(5)
t("a method's anonymous parameters") { in_anonymous(1, k: 2) { } }

# What still assigns the caller's variable.
t("assignment") { a = 7; eval("a = 2"); a }
t("assignment in a block") { a = 7; eval("[5].each { |x| a = x }"); a }
t("assignment in a bracketed block") { a = 7; eval("[[5, 6]].each { |(x, y); z| a = z = y }"); a }
t("for") { a = 7; eval("for a in [3]; end"); a }
t("for in a block") { a = 7; eval("[1].each { |x| for a in [3]; end }"); a }
t("for over two") { a = 7; b = 8; eval("for a, (b, c) in [[1, [2, 3]]]; end"); [a, b] }
t("for over a block-local") { a = 7; r = eval("proc { |x; a| for a in [3]; end; a }").call(1); [r, a] }
t("block-local in a for") { a = 7; eval("for i in [1]; [5].each { |x; a| a = x }; end"); a }
t("after the block") { a = 7; eval("[5].each { |x; a| a = x }; a += 1"); a }
t("while") { a = 7; eval("i = 0; while i < 2; [5].each { |x; a| a = x }; i += 1; a += 1; end"); a }

# Inner blocks.
t("inner block reads") { a = 7; r = eval("proc { |x; a| a = x; [1].map { a } }").call(5); [r, a] }
t("inner block assigns") { a = 7; r = eval("proc { |x; a| a = 2; [1].each { a += 1 }; a }").call(1); [r, a] }
t("inner bracket reads") { a = 7; r = eval("proc { |(a, b)| [1].map { [a, b] } }").call([1, 2]); [r, a] }
t("inner block declares it again") { a = 7; r = eval("proc { |(a, b)| [5].each { |x; a| a = x }; a }").call([1, 2]); [r, a] }
t("closure") { a = 7; r = eval("->(x; a) { a = x; [-> { a += 1 }, -> { a }] }").call(4); r[0].call; [r[1].call, a] }
t("two deep") { a = 7; r = eval("proc { |x; a| a = x; [1].map { [2].map { a += 1 } } }").call(4); [r, a] }

# What writes a variable other than `=`.
t("rescue") { a = 7; r = eval("proc { |x; a| begin; raise 'q'; rescue => a; end; a.message }").call(1); [r, a] }
t("pattern") { a = 7; r = eval("proc { |x; a| case x; in [a, *] then a; end }").call([3, 4]); [r, a] }
t("rightward") { a = 7; r = eval("proc { |x; a| x => { k: a }; a }").call({ k: 3 }); [r, a] }
t("pinned") { a = 7; r = eval("proc { |x; a| a = 3; x in ^a }").call(3); [r, a] }
t("multiple assignment") { a = 7; r = eval("proc { |x; a| a, b = x; [a, b] }").call([1, 2]); [r, a] }
t("named capture") { a = 7; r = eval('proc { |x; a| /(?<a>.)/ =~ x; a }').call("q"); [r, a] }
t("||=") { a = 7; r = eval("proc { |x; a| a ||= x }").call(3); [r, a] }
t("&&=") { a = 7; r = eval("proc { |x; a| a &&= x }").call(3); [r, a] }
t("+=") { a = 7; r = eval("proc { |(a, b)| a += b }").call([1, 2]); [r, a] }
t("named capture, the caller's") { a = 7; eval('proc { |x| /(?<a>.)/ =~ x }').call("q"); a }
t("rescue, the caller's") { a = 7; eval("proc { |x| begin; raise 'q'; rescue => a; end }").call(1); a.message }

# Bindings inside such a block.
t("local_variables") { a = 7; eval("proc { |x; a| binding.local_variables.count(:a) }").call(1) }
t("local_variables in a bracket") { a = 7; eval("proc { |(a, b), c; d| binding.local_variables.first(4).sort }").call([1, 2]) }
t("local_variable_get") { a = 7; r = eval("proc { |x; a| [binding.local_variable_get(:a), a = x, binding.local_variable_get(:a)] }").call(5); [r, a] }
t("local_variable_set") { a = 7; r = eval("proc { |x; a| binding.local_variable_set(:a, x); a }").call(5); [r, a] }
t("local_variable_defined?") { a = 7; eval("proc { |x; a| [binding.local_variable_defined?(:a), defined?(a)] }").call(5) }
t("a block's binding") { a = 7; l = eval("proc { |x; a| a = x; proc { } }").call(5); l.binding.local_variable_set(:a, 6); [l.binding.local_variable_get(:a), a] }
t("no renamed name") { a = 7; eval("proc { |(a, b); c| binding.local_variables.grep(/%/) }").call([1, 2]) }

# Around them.
t("parameters") { a = b = 7; eval("proc { |(a, b), c; d| }").parameters + [a, b] }
t("lambda parameters") { a = 7; eval("->(x, (a, *b), a2: 1, **k; c) { }").parameters }
t("arity") { a = 7; eval("proc { |(a, b), c; d| }").arity }
t("numbered") { a = 7; r = eval("proc { a = _1 + _2 }").call(3, 4); [r, a] }
t("it") { a = 7; r = eval("proc { a = it }").call(3); [r, a] }
t("numbered around one") { a = 7; r = eval("proc { [_1].each { |x; a| a = x }; a }").call(3); [r, a] }
t("def") { a = 7; r = eval("def bracketed((a, b)) = [a, b]; bracketed([1, 2])"); [r, a] }
t("def with a block") { a = 7; r = eval("def inner(a) = ([5].each { |x; a| a = x }; a); inner(3)"); [r, a] }
t("define_method") { a = 7; c = Class.new; c.class_eval("define_method(:m) { |(a, b)| a += b }"); [c.new.m([1, 2]), a] }
t("super") { a = 7; c = Class.new { def m(v) = [:up, v] }; d = Class.new(c); d.class_eval("def m(v) = [v].map { |x; v| v = 0; super(x) }"); [d.new.m(4), a] }
t("curry") { a = 7; r = eval("->((a, b), c; d) { d = a + b + c }").curry[[1, 2]][3]; [r, a] }
t("ensure and break") { a = 7; r = eval("[1, 2].each { |x; a| a = x; break a if x == 2 }"); [r, a] }
t("redefined each call") { a = 7; f = eval("proc { |x; a| a = (a || 0) + x }"); [f.call(1), f.call(1), a] }
t("recursion") { a = 7; r = eval("f = ->(n; a) { a = n; f.(n - 1) if n > 0; a }; f.(3)"); [r, a] }
t("many times") { a = 7; eval("3000.times { |x; a| a = x }"); eval("3000.times.each_slice(2) { |(a, b)| a += b }"); a }
t("fiber") { a = 7; r = eval("Fiber.new { |x; a| a = x; Fiber.yield(a); a }"); [r.resume(1), r.resume, a] }
t("thread") { a = 7; r = eval("Thread.new(5) { |x; a| a = x }.value"); [r, a] }
t("two evals, one binding") { b = binding; b.eval("q = 1"); b.eval("[5].each { |x; q| q = x }"); b.eval("q") }

GC.stress = true
t("under GC.stress") { a = "outer"; r = eval('proc { |(a, b), c; d| d = a + b + c; [1].map { d + a } }').call(%w[x y], "z"); [r, a] }
GC.stress = false
