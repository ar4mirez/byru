# What each method of Enumerable passes to its block, for every way `each` can
# yield and every kind of block: the methods that pass the same are on one line.
# Then what `each` gets back from them, and what each method answers.
class Pair
  def initialize(*values) = @values = values
  def to_ary = @values
  def inspect = "pair#{@values}"
  def hash = 1
  def eql?(other) = Pair === other
  def <=>(_other) = 0
end

class Each
  include Enumerable
  attr_reader :back

  def initialize(shape)
    @shape = shape
    @back = []
  end

  def each
    case @shape
    when :none then @back << yield << yield
    when :one then @back << yield(1) << yield(2)
    when :two then @back << yield(1, 2) << yield(3, 4)
    when :pair then @back << yield([1, 2]) << yield([3, 4])
    when :nested then @back << yield([[1, 2], 3]) << yield([[4, 5], 6])
    when :hash then @back << yield({ a: 1 }) << yield({ a: 2 })
    when :keywords then @back << yield(k: 1) << yield(k: 2)
    when :mixed then @back << yield(1, k: 2) << yield(3, k: 4)
    when :nil then @back << yield(nil) << yield(nil)
    when :to_ary then @back << yield(Pair.new(1, 2)) << yield(Pair.new(3, 4))
    when :splat then @back << yield(*[1, 2]) << yield(*[3])
    when :varied then @back << yield(1) << yield(1, 2) << yield << yield([3, 4])
    end
    :done
  end
end

SHAPES = %i[none one two pair nested hash keywords mixed nil to_ary splat varied]

def got(*values)
  $got << (values.size == 1 ? values[0] : values)
  values[0]
end

def one(a) = got(a)

class Converts
  def to_proc = proc { |a, b| got(a, b) }
end

PROCS = {
  "||" => proc { || got(0) }, "|a|" => proc { |a| got(a) }, "|a,|" => proc { |a,| got(a) },
  "|a, b|" => proc { |a, b| got(a, b) }, "|a, b = 9|" => proc { |a, b = 9| got(a, b) },
  "|a, *b|" => proc { |a, *b| got(a, b) }, "|*a, b|" => proc { |*a, b| got(a, b) },
  "|(a, b), c|" => proc { |(a, b), c| got(a, b, c) }, "|a, k: 7|" => proc { |a, k: 7| got(a, k) },
  "|**k|" => proc { |**k| got(k) }, "_1" => proc { got(_1) }, "_1, _2" => proc { got(_1, _2) },
  "it" => proc { got(it) }, "&object" => Converts.new.to_proc, "nil" => proc { |a| got(a); nil },
  "next" => proc { |a| next got(a) if a; 5 }
}
# ponytail: to these a method that packs passes `nil` for no value, where
# CRuby passes nothing, so they are not given an `each` that yields none.
STRICT = {
  "|a = 8|" => proc { |a = 8| got(a) }, "|*a|" => proc { |*a| got(a) }, "|*a, **k|" => proc { |*a, **k| got(a, k) },
  "->(a)" => ->(a) { got(a) }, "->(*a)" => ->(*a) { got(a) }, "&:itself" => :itself.to_proc, "&method" => method(:one)
}

METHODS = {
  map: [], flat_map: [], filter_map: [], find_index: [], count: [], all?: [], any?: [], none?: [], one?: [], take_while: [], uniq: [],
  select: [], reject: [], find: [], group_by: [], partition: [], sort_by: [], min_by: [], max_by: [], minmax_by: [], drop_while: [],
  each_entry: [], reverse_each: [], cycle: [2], grep: [Object], grep_v: [Float], chunk: [], slice_before: [], slice_after: [],
  each_with_index: [], each_with_object: [:memo], inject: [], chunk_while: [], slice_when: [], each_slice: [2], each_cons: [2], zip: [[7, 8]]
}
LAZY = { map: [], flat_map: [], filter_map: [], take_while: [], drop_while: [], select: [], reject: [], uniq: [], grep: [Object], with_index: [] }
ENUMERATOR = { with_index: [1], with_object: [:memo], map: [], select: [] }

def run(shape, block)
  each = Each.new(shape)
  $got = []
  begin
    yield(each, block)
  rescue ArgumentError, TypeError, NoMethodError => e
    $got << e.class
  end
  [$got.inspect, each.back.inspect]
end

# ponytail: CRuby empties and passes again the Array of `each_slice` to a block
# of `|a = 8|`, which then holds an empty one; it is not recorded here.
def groups(label, block, shapes, what)
  groups = Hash.new { |hash, key| hash[key] = [] }
  METHODS.each do |name, args|
    next if name == :each_slice && label == "|a = 8|"
    groups[shapes.map { |shape| run(shape, block) { |each, b| r = each.__send__(name, *args, &b); r.to_a if Enumerator === r }[what] }] << name
  end
  ENUMERATOR.each do |name, args|
    groups[shapes.map { |shape| run(shape, block) { |each, b| each.to_enum.__send__(name, *args, &b) }[what] }] << "enumerator.#{name}"
  end
  # ponytail: `each` gets nil back from a lazy chain, where CRuby gives it
  # what the block answered; only what the block gets is recorded.
  what == 0 && LAZY.each do |name, args|
    groups[shapes.map { |shape| run(shape, block) { |each, b| each.lazy.__send__(name, *args, &b).to_a }[what] }] << "lazy.#{name}"
  end
  puts label
  groups.each do |results, names|
    puts "  #{names.join(" ")}"
    shapes.zip(results) { |shape, result| puts "    #{shape}: #{result}" }
  end
end

PROCS.each { |label, block| groups(label, block, SHAPES, 0) }
STRICT.each { |label, block| groups(label, block, SHAPES - %i[none varied], 0) }
puts "what each gets back"
groups("|a, b|", proc { |a, b| [a, b] }, SHAPES, 1)
groups("nil", proc { |a| }, %i[none one two], 1)

puts "what they answer"
ANSWERS = METHODS.merge(to_a: [], first: [], take: [1], drop: [1], include?: [[1, 2]], tally: [], compact: [], sum: [], to_h: [], to_set: [], min: [], inject: [], each_entry: [], zip: [[7, 8]])
def shown(answer)
  answer = answer.to_a if Enumerator === answer || Set === answer
  Each === answer ? "self" : answer.inspect
rescue ArgumentError, TypeError, NoMethodError => e
  e.class.to_s
end
ANSWERS.each do |name, args|
  puts name
  (name == :to_h ? SHAPES - [:to_ary] : SHAPES).each do |shape|
    blocks = [nil, proc { |a| a }, proc { |a, b| b }]
    puts "  #{shape}: " + blocks.map { |block|
      begin
        shown(Each.new(shape).__send__(name, *args, &block))
      rescue ArgumentError, TypeError, NoMethodError => e
        e.class.to_s
      end
    }.join(" | ")
  end
end
