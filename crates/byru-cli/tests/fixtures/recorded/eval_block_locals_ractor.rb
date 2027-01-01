# A proc made in a string `eval` and shared with a Ractor: what it may capture
# is judged by the variables it really shares with the scopes around the eval.
def t(name)
  shown = begin
    yield.inspect
  rescue Exception => e
    e.class.inspect
  end
  puts "#{name}: #{shown}"
end

t("own variable") { nil.instance_eval { a = 7; f = eval("Ractor.shareable_proc { |x; a| a = x }"); [f.call(5), Ractor.new(f) { |g| g.call(6) }.value, a] } }
t("bracket") { nil.instance_eval { a = 7; f = eval("Ractor.shareable_proc { |(a, b)| a += b }"); [Ractor.new(f) { |g| g.call([1, 2]) }.value, a] } }
t("lambda") { nil.instance_eval { a = 7; f = eval("Ractor.shareable_lambda { |x; a| a = x; [1].map { a } }"); [Ractor.new(f) { |g| g.call(3) }.value, a] } }
t("reads the caller's") { nil.instance_eval { a = 7; f = eval("Ractor.shareable_proc { |x| a + x }"); Ractor.new(f) { |g| g.call(3) }.value } }
t("own beside an unshareable one") { nil.instance_eval { a = [+"s"]; f = eval("Ractor.shareable_proc { |x; a| a = x }"); [f.call(1), a] } }
t("captures an unshareable one") { nil.instance_eval { a = [+"s"]; eval("Ractor.shareable_proc { |x| a }") } }
t("assigns the caller's") { nil.instance_eval { a = 7; eval("Ractor.shareable_proc { |x| a = x }") } }
t("captures the block's own") { nil.instance_eval { a = [+"s"]; eval("proc { |x; a| a = x; Ractor.shareable_proc { a } }").call(4).call } }
t("eval in a Ractor") { Ractor.new { a = 7; eval("[5].each { |x; a| a = x }; [[1, 2]].each { |(a, b)| }"); a }.value }
