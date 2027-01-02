# Array.
#
# `[]`, `[]=`, `size`, `length`, `push`, `append`, `pop` and `+` are primitives:
# they read or write a raw slot run, and grow it. Everything below is Ruby.
#
# The representation is two slots — storage and length — so that `<<` mutates
# the array the caller is holding rather than allocating a new one. See
# `interp.rs`, "Array".
#
# A subclass may override any public method, and CRuby's C calls almost none of
# them from another: `first` does not call `[]`, nor `sum` `each`. So a method
# here reaches the receiver, and an Array it is given, through `__size__`,
# `__aref__`, `__aset__` and the private names at the end of this file, and asks
# a class with `===`. What CRuby does call is written as the plain send it is:
# `sort_by` in `sort_by!`, `fetch` in `fetch_values`, `inspect` in a
# FrozenError, an element's `<=>`, `eql?` and `hash`, and `each` in every method
# that is Enumerable's own; an element's `==` is asked with `__equal__`. The
# calls CRuby 4.0.9 makes are in `crates/byru-vm/tests/overrides.txt`.
class Array
  include Enumerable

  # `Array.new`, `Array.new(3)`, `Array.new(3, :x)`, `Array.new(3) { |i| ... }`,
  # and `Array.new([1, 2])`, which copies. Reachable as `initialize` too, where
  # the receiver may already hold elements — hence the `clear`: Ruby *replaces*
  # the contents rather than appending to them.
  def initialize(*given)
    if given.size > 2
      raise ArgumentError, "wrong number of arguments (given " + given.size.to_s + ", expected 0..2)"
    end
    __check_frozen__
    if block_given?
      __warning__("given block not used", true) if given.empty?
      __warning__("block supersedes default value argument") if given.size == 2
    end
    size = given.size > 0 ? given[0] : 0
    default = given.size > 1 ? given[1] : nil
    # CRuby's `rb_ary_initialize`: a lone argument that converts with
    # `to_ary` is copied. Otherwise it is a size, through `to_int`, which is
    # why `Array.new([1, 2], :x)` is a TypeError rather than an arity error.
    if given.size == 1 && !(Integer === size)
      contents = Array.__check_array__(size)
      return __refill__(contents) unless contents.nil?
    end
    size = Array.__long__(size)
    raise ArgumentError, "negative array size" if size < 0
    raise ArgumentError, "array size too big" if size > ARY_MAX_SIZE
    __refill__([])
    i = 0
    while i < size
      __append__(block_given? ? yield(i) : default)
      i = i + 1
    end
    self
  end

  def <<(element)
    __append__(element)
  end

  # `ARY_MAX_SIZE`: the most elements CRuby's storage can address, one VALUE
  # each in a `long` of bytes.
  ARY_MAX_SIZE = 9223372036854775807 / 8
  private_constant :ARY_MAX_SIZE

  # The classes whose own instances are all the core library's, so that asking
  # one `==`, `eql?` or `hash` rather than not, or the other way, cannot be told.
  # A subclass's instance, or one with a singleton class, is not of them.
  EXACT = [Integer, String, Symbol, Float, NilClass, TrueClass, FalseClass].freeze
  ONLY_ARRAY = [Array].freeze
  private_constant :EXACT, :ONLY_ARRAY

  # `NUM2LONG`, which is how `array.c` reads every index and count: an
  # Integer, a Float truncated, or anything with `to_int`, and in every case
  # one that fits in a C long.
  def self.__long__(value)
    # Most are small, which is worth no more than this.
    return value if Integer === value && value < 1152921504606846976 && value > -1152921504606846976
    if Float === value
      if value.nan? || value >= 9223372036854775808.0 || value < -9223372036854775808.0
        raise RangeError, "float #{format("%-.10g", value)} out of range of integer"
      end
      return value.to_i
    end
    raise TypeError, "no implicit conversion from nil to integer" if nil.equal?(value)
    value = Integer.__to_int__(value)
    if value > 9223372036854775807 || value < -9223372036854775808
      raise RangeError, "bignum too big to convert into 'long'"
    end
    value
  end

  # `rb_check_array_type`: an Array, what a `to_ary` answers (a private one
  # counts), or nil when there is none or it declines. The call is
  # `rb_check_funcall`'s, so a `respond_to?` that says no is believed, a
  # `method_missing` is tried, and the value may be a `BasicObject`. A
  # `to_ary` that answers anything else is a TypeError naming both classes,
  # in CRuby 4.1's words (`into`, where 4.0 said `to`), which ruby/spec
  # checks; see `Integer.__to_int__`.
  def self.__check_array__(value)
    return value if Array === value
    converted = Kernel.__check_funcall__(value, :to_ary) { return nil }
    return converted if nil.equal?(converted) || Array === converted
    __to_ary_failed__(value, converted)
  end

  # `rb_convert_type` to Array: like `__check_array__`, but there has to be
  # an answer.
  def self.__to_ary__(value)
    return value if Array === value
    converted = Kernel.__check_funcall__(value, :to_ary) do
      shown = nil.equal?(value) || true.equal?(value) || false.equal?(value) ? value.inspect : Kernel.__class_of__(value).to_s
      raise TypeError, "no implicit conversion of " + shown + " into Array"
    end
    return converted if Array === converted
    __to_ary_failed__(value, converted)
  end

  def self.__to_ary_failed__(value, converted)
    klass = Kernel.__class_of__(value).to_s
    raise TypeError, "can't convert " + klass + " into Array (" + klass + "#to_ary gives " +
                     Kernel.__class_of__(converted).to_s + ")"
  end

  # The primitives `[]`, `at`, `[]=`, `pop` and `+` read Integers, Floats and
  # Ranges of them, and Arrays. Any other argument is converted with a send,
  # which a native cannot make, so they hand the call to these — which
  # convert, then call the primitive again with what it reads. They reach it
  # under its own name, so a subclass that overrides `[]` is not re-entered.
  alias __aref__ []
  alias __aset__ []=
  alias __at__ at
  alias __pop__ pop
  alias __size__ size
  alias __plus__ +

  # `rb_ary_aref1` and `rb_ary_aref2`.
  def __aref_other__(*given)
    if given.size == 2
      start = Array.__long__(given[0])
      return __subseq__(start, Array.__long__(given[1]))
    end
    unless given.size == 1
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 1..2)"
    end
    span = __sequence_span__(given[0])
    return nil if span.nil?
    return __subseq_step__(span[0], span[1], span[2]) unless span == false
    __entry__(Array.__long__(given[0]))
  end

  # `rb_ary_at`.
  def __at_other__(index)
    __entry__(Array.__long__(index))
  end

  # `rb_ary_entry`: one element by an index that fits a long, which may still
  # be too far out to be an immediate the primitive reads.
  def __entry__(index)
    index += __size__ if index < 0
    index >= 0 && index < __size__ ? __aref__(index) : nil
  end

  # `rb_ary_subseq`, after `rb_ary_aref2` has counted a negative start from
  # the end.
  def __subseq__(start, count)
    start += __size__ if start < 0
    return nil if start < 0 || start > __size__ || count < 0
    count = __size__ - start if count > __size__ - start
    __aref__(start, count)
  end

  # `rb_arithmetic_sequence_beg_len_step` for a read: `[start, count, step]`
  # for a Range or an `Enumerator::ArithmeticSequence`, nil when it starts
  # outside, false when the index is neither. A step other than 1 or -1 may
  # not reach past the end, which is a RangeError naming the sequence.
  def __sequence_span__(index)
    if Enumerator::ArithmeticSequence === index
      first = index.begin
      last = index.end
      exclusive = index.exclude_end?
      step = index.step.nil? ? 1 : Array.__long__(index.step)
    elsif Range === index
      first = index.begin
      last = index.end
      exclusive = index.exclude_end?
      step = 1
    else
      return false
    end
    if step < 0
      # The excluded end is excluded before the ends swap, so it is the
      # start, not the finish, that moves.
      if exclusive && !last.nil?
        last = Array.__long__(last) + 1
        exclusive = false
      end
      first, last = last, first
    end
    unless step < -1 || step > 1
      span = __range_span__(first, last, exclusive, false)
      return span && [span[0], span[1], step]
    end
    span = __range_span__(first, last, exclusive, true)
    if span.nil? || span[0] > __size__ || span[1] > __size__
      raise RangeError, "#{index.inspect} out of range"
    end
    [span[0], span[1], step]
  end

  # `rb_range_component_beg_len`: the start and count a range's ends select,
  # nil when it starts before the front. A read (`strict` false) is also nil
  # past the end and is clamped to it; a write or a stepped read is neither.
  def __range_span__(first, last, exclusive, strict)
    start = first.nil? ? 0 : Array.__long__(first)
    stop = last.nil? ? -1 : Array.__long__(last)
    exclusive = false if last.nil?
    if start < 0
      start += __size__
      return nil if start < 0
    end
    stop += __size__ if stop < 0
    stop += 1 unless exclusive
    unless strict
      return nil if start > __size__
      stop = __size__ if stop > __size__
    end
    count = stop - start
    [start, count < 0 ? 0 : count]
  end

  # `rb_ary_subseq_step`: every `step`th element of the window, from its
  # front for a positive step and from its back for a negative one.
  def __subseq_step__(start, count, step)
    return nil if start > __size__ || start < 0 || count < 0
    count = __size__ - start if __size__ < count || __size__ < start + count
    return [] if count == 0
    raise ArgumentError, "slice step cannot be zero" if step == 0
    return __aref__(start, count) if step == 1
    return [__aref__(start)] if step > 0 && step >= count
    step = -count if step < -count
    stride = step < 0 ? -step : step
    taken = (count + stride - 1) / stride
    at = step > 0 ? start : start + count - 1
    out = []
    while out.size < taken
      out.push(__aref__(at))
      at += step
    end
    out
  end

  # `rb_ary_aset`: the indexes converted first, then the replacement of a
  # splice with `to_ary`.
  def __aset_other__(*given)
    unless given.size == 2 || given.size == 3
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 2..3)"
    end
    __check_frozen__
    value = given[-1]
    if given.size == 3
      start = Array.__long__(given[0])
      count = Array.__long__(given[1])
    elsif Range === given[0]
      start, count = __strict_span__(given[0])
    else
      __aset__(__store_index__(Array.__long__(given[0])), value)
      return value
    end
    replacement = Array.__check_array__(value) || [value]
    raise IndexError, "negative length (#{count})" if count < 0
    start = __store_index__(start)
    # Past the end a splice keeps nothing of what it covers, so a count
    # larger than the array is the array's size.
    __aset__(start, count > __size__ ? __size__ : count, replacement)
    value
  end

  # `rb_ary_store`'s bounds: a negative index counts from the end, and may not
  # pass the front; one past `ARY_MAX_SIZE` is too big to grow to.
  def __store_index__(index)
    if index < 0
      at = index + __size__
      raise IndexError, "index #{index} too small for array; minimum: -#{__size__}" if at < 0
      return at
    end
    raise IndexError, "index #{index} too big" if index >= ARY_MAX_SIZE
    index
  end

  # `rb_ary_pop_m`.
  def __pop_other__(count)
    __check_frozen__
    count = Array.__long__(count)
    raise ArgumentError, "negative array size" if count < 0
    __pop__(count > __size__ ? __size__ : count)
  end

  # `rb_ary_plus`.
  def __plus_other__(other)
    __plus__(Array.__to_ary__(other))
  end

  def empty?
    __size__ == 0
  end

  # `first` and `last` answer one element; `first(n)` and `last(n)` answer a new
  # array of n. Which one is picked by whether an argument was *given*, not by
  # whether it was nil: `first(nil)` is a TypeError, not `first`.
  def first(count = (bare = true; nil))
    return __aref__(0) if bare
    __take__(0, __count__(count))
  end

  def last(count = (bare = true; nil))
    return __aref__(__size__ - 1) if bare
    wanted = __count__(count)
    from = __size__ - wanted
    from = 0 if from < 0
    __take__(from, wanted)
  end

  # The count of `first`, `last` and `shift`: `ary_take_first_or_last`'s.
  def __count__(count)
    count = Array.__long__(count)
    raise ArgumentError, "negative array size" if count < 0
    count
  end

  # The right-hand side of a multiple assignment, as an Array (#154), for a
  # value that may answer `to_ary`: the VM takes any other as it is.
  #
  # Ruby converts with `to_ary`, not `to_a`: an object that defines only `to_a`
  # is *not* spread, it becomes the single value. Anything without `to_ary` is
  # wrapped, which is why `a, b = nil` leaves both nil rather than raising.
  def self.__masgn_array__(value)
    # A private `to_ary` counts, and one that answers nil declines.
    __check_array__(value) || [value]
  end

  def __take__(from, wanted)
    __aref__(from, wanted) || []
  end

  def each
    # The size block is what makes `[1, 2].each.size` answer 2 rather than nil,
    # which is what `Enumerator::Chain#size` sums.
    return __sized_enum__(:each) unless block_given?
    i = 0
    while i < __size__
      yield __aref__(i)
      i = i + 1
    end
    self
  end

  # Enumerable's, which reads through `each`. An `each` that is Array's own
  # is not called, since nothing can tell and this is much used.
  def each_with_index(*given)
    return super unless block_given? && given.empty? && (__reflect_class_in__(self, ONLY_ARRAY) ||
                        !Kernel.__overrides__?(__reflect_class_of__(self), :each, Array))
    i = 0
    # Only what is false has to ask whether it is the end.
    while (element = __aref__(i)) || i < __size__
      yield element, i
      i = i + 1
    end
    self
  end

  def each_index
    return __sized_enum__(:each_index) unless block_given?
    i = 0
    while i < __size__
      yield i
      i = i + 1
    end
    self
  end

  def map
    return __sized_enum__(:collect.equal?(__callee__) ? :collect : :map) unless block_given?
    out = []
    i = 0
    while i < __size__
      out.push(yield(__aref__(i)))
      i = i + 1
    end
    out
  end
  alias collect map

  def select
    return __sized_enum__(:filter.equal?(__callee__) ? :filter : :select) unless block_given?
    out = []
    i = 0
    while i < __size__
      element = __aref__(i)
      out.push(element) if yield(element)
      i = i + 1
    end
    out
  end
  alias filter select

  def reject
    return __sized_enum__(:reject) unless block_given?
    out = []
    i = 0
    while i < __size__
      element = __aref__(i)
      out.push(element) unless yield(element)
      i = i + 1
    end
    out
  end

  # `find(ifnone)` calls `ifnone` when nothing matched. Ruby does not check that
  # it is callable up front, so a non-callable raises NoMethodError at the point
  # it would have been called — which is what `find_spec.rb` asserts. Without a
  # block it is an Enumerator of unknown size that keeps `ifnone`.
  def find(ifnone = (bare = true; nil))
    unless block_given?
      return __sized_enum__(:detect.equal?(__callee__) ? :detect : :find, bare ? [] : [ifnone], nil)
    end
    i = 0
    while i < __size__
      element = __aref__(i)
      return element if yield(element)
      i = i + 1
    end
    nil.equal?(ifnone) ? nil : ifnone.call
  end
  alias detect find

  def include?(wanted)
    i = 0
    while (element = __aref__(i)) || i < __size__
      return true if element.__equal__(wanted)
      i = i + 1
    end
    false
  end

  def index(*wanted)
    if wanted.size > 1
      raise ArgumentError, "wrong number of arguments (given #{wanted.size}, expected 0..1)"
    end
    i = 0
    if wanted.empty?
      return __sized_enum__(:find_index.equal?(__callee__) ? :find_index : :index, [], nil) unless block_given?
      while (element = __aref__(i)) || i < __size__
        return i if yield(element)
        i = i + 1
      end
      return nil
    end
    __warning__("given block not used") if block_given?
    wanted = wanted[0]
    while (element = __aref__(i)) || i < __size__
      return i if element.__equal__(wanted)
      i = i + 1
    end
    nil
  end

  alias find_index index

  def count(item = (bare = true; nil))
    return __size__ if bare && !block_given?
    __warning__("given block not used") if !bare && block_given?
    n = 0
    i = 0
    while (element = __aref__(i)) || i < __size__
      n = n + 1 if bare ? yield(element) : element.__equal__(item)
      i = i + 1
    end
    n
  end

  # What `sum`, a primitive for Integers and Floats, leaves to Ruby: the
  # elements from `i` on, of which there are some, added to `initial` or, where
  # it has come further than an Integer can say, to `state`. `exact` is for a
  # block's values, to be added to an Integer. CRuby's `rb_ary_sum`: numbers are
  # added as `__sum_add__` has it, whatever a program has made of their `+`, and
  # from the first value that is not one each is sent `+`.
  def __sum_slow__(initial, exact, state, i)
    if exact
      # As long as the block answers Integers there is no need of a state.
      while i < __size__
        value = yield(__aref__(i))
        i = i + 1
        unless Integer === value
          if Float === value && i == __size__
            # One addition has no error to carry, unless it overflows.
            total = initial + value
            return total if total - total == 0.0
          end
          state = [initial, nil, nil, nil]
          break
        end
        initial = initial + value
      end
      return initial unless state
    else
      value = __aref__(i)
      value = yield(value) if block_given?
      i = i + 1
      unless state
        # An initial Float waits for the first other one: Integers and
        # Rationals before that are added exactly.
        if Float === initial
          state = [0, nil, initial, nil]
        elsif Rational === initial
          state = [0, nil, nil, initial]
        elsif Rational === value && Integer === initial
          state = [initial, nil, nil, nil]
        else
          initial = initial.__send__(:+, value)
        end
      end
    end
    if state
      while true
        if state.__sum_add__(value)
          i = state.__sum_run__(self, i) unless block_given?
        elsif !state[1] && Rational === value
          # One is likely to be followed by more.
          held = state[3] ? state[3] + value : value
          another = false
          while i < __size__
            value = __aref__(i)
            value = yield(value) if block_given?
            i = i + 1
            unless Rational === value
              another = true
              break
            end
            held = held + value
          end
          state[3] = held
          next if another
        elsif !state.__sum_other__(value)
          break
        end
        return state.__sum_total__ unless i < __size__
        value = __aref__(i)
        value = yield(value) if block_given?
        i = i + 1
      end
      initial = state.__sum_left__.__send__(:+, value)
    end
    if block_given?
      while i < __size__
        initial = initial.__send__(:+, yield(__aref__(i)))
        i = i + 1
      end
    else
      while i < __size__
        initial = initial.__send__(:+, __aref__(i))
        i = i + 1
      end
    end
    initial
  end

  # The state of a sum, which `__sum_add__` and `__sum_run__` take further:
  #
  # 0. the Integers' total, or from the first Float on the running total
  # 1. nil, or from then on the compensation
  # 2. a Float to add when the first Float comes
  # 3. what only Ruby can add before that: the Rationals' total, or for
  #    Enumerable a Float that was no Float's addition

  # That of a sum that has come to `total`, or nil when that is no number.
  def self.__sum_state__(total)
    return [total, nil, nil, nil] if Integer === total
    [0, nil, nil, total] if Rational === total || Float === total
  end

  # Adds a number the primitive left: a Rational once there is a Float, or any
  # other after a Rational. False for anything else.
  def __sum_other__(value)
    if Rational === value
      __sum_add__(value.to_f)
    elsif Float === value
      first = self[2]
      self[0] = (self[3] + self[0]).to_f
      self[1] = 0.0
      self[2] = self[3] = nil
      __sum_add__(first) if first
      __sum_add__(value)
    elsif Integer === value
      self[3] = value + self[3]
    else
      return false
    end
    true
  end

  # The sum, when that was all.
  def __sum_total__
    return self[0] + self[1] if self[1]
    total = self[0]
    held = self[3]
    total = 0 == total ? held : held + total if held
    self[2] ? self[2] + total : total
  end

  # The sum so far, to which something that is no number is added. What
  # compensation there is, is lost, as it is in CRuby.
  def __sum_left__
    if self[2]
      first = self[2]
      self[2] = nil
      self[0] = __sum_total__.to_f
      self[1] = 0.0
      self[3] = nil
      __sum_add__(first)
    end
    self[1] ? self[0] : __sum_total__
  end

  # What `inject` and `reduce`, given the name of an operator, leave: the
  # elements from `i` on, when the operator is not the engine's own or the
  # product has become a long one.
  def __fold_rest__(operation, total, i)
    while i < __size__
      total = total.__public_send__(operation, __aref__(i))
      i = i + 1
    end
    total
  end

  # These are Array's own in CRuby too, and read it without `each`.
  def all?(pattern = (bare = true; nil))
    __warning__("given block not used") if !bare && block_given?
    i = 0
    while i < __size__
      element = __aref__(i)
      return false unless bare ? (block_given? ? yield(element) : element) : pattern === element
      i = i + 1
    end
    true
  end

  def any?(pattern = (bare = true; nil))
    __warning__("given block not used") if !bare && block_given?
    i = 0
    while i < __size__
      element = __aref__(i)
      return true if bare ? (block_given? ? yield(element) : element) : pattern === element
      i = i + 1
    end
    false
  end

  def none?(pattern = (bare = true; nil))
    __warning__("given block not used") if !bare && block_given?
    i = 0
    while i < __size__
      element = __aref__(i)
      return false if bare ? (block_given? ? yield(element) : element) : pattern === element
      i = i + 1
    end
    true
  end

  def one?(pattern = (bare = true; nil))
    __warning__("given block not used") if !bare && block_given?
    seen = false
    i = 0
    while i < __size__
      element = __aref__(i)
      if bare ? (block_given? ? yield(element) : element) : pattern === element
        return false if seen
        seen = true
      end
      i = i + 1
    end
    seen
  end

  def take(count)
    count = Array.__long__(count)
    raise ArgumentError, "attempt to take negative size" if count < 0
    __take__(0, count)
  end

  def drop(count)
    count = Array.__long__(count)
    raise ArgumentError, "attempt to drop negative size" if count < 0
    __take__(count, __size__)
  end

  def take_while
    return __sized_enum__(:take_while, [], nil) unless block_given?
    i = 0
    i = i + 1 while i < __size__ && yield(__aref__(i))
    __take__(0, i)
  end

  def drop_while
    return __sized_enum__(:drop_while, [], nil) unless block_given?
    i = 0
    i = i + 1 while i < __size__ && yield(__aref__(i))
    __take__(i, __size__)
  end

  def cycle(count = (bare = true; nil))
    unless block_given?
      return __sized_enum__(:cycle, bare ? [] : [count], lambda do
        next 0 if __size__ == 0
        next Float::INFINITY if nil.equal?(count)
        times = Array.__long__(count)
        times <= 0 ? 0 : __size__ * times
      end)
    end
    left = nil.equal?(count) ? nil : Array.__long__(count)
    while __size__ > 0 && (left.nil? || left > 0)
      i = 0
      while i < __size__
        yield __aref__(i)
        i = i + 1
      end
      left = left - 1 unless left.nil?
    end
    nil
  end

  def reverse
    out = []
    i = __size__ - 1
    while i >= 0
      out.push(__aref__(i))
      i = i - 1
    end
    out
  end

  # Element by element, then by length: the first pair that disagrees decides,
  # and two arrays that agree as far as the shorter one goes are ordered by size.
  # `nil` when the operand is not an array, or when any pair is not comparable —
  # `[1] <=> [:a]` is nil, not an error, because `<=>` reports "no opinion"
  # rather than raising. Measured on ruby 4.0.6. An operand that is not an
  # Array is converted as `rb_check_array_type` converts it. The primitive
  # `<=>` answers for two Arrays of plain numbers, Strings and Symbols, and
  # sends any other here.
  def __cmp_slow__(other)
    unless Array === other
      other = Array.__check_array__(other)
      return nil if nil.equal?(other)
    end
    return 0 if __identical__(other)
    shorter = __size__ < other.__size__ ? __size__ : other.__size__
    i = 0
    while i < shorter
      cmp = (__aref__(i) <=> other.__aref__(i))
      return cmp unless cmp == 0
      i = i + 1
    end
    __size__ <=> other.__size__
  end

  # Element by element with each element's own `eql?`, so `[1].eql?([1.0])` is
  # false where `==` is true. Same recursion rule as `==`.
  def eql?(other)
    return true if __identical__(other)
    return false unless Array === other && __size__ == other.__size__
    comparing = Array.__comparing__
    return true if comparing.__holds__?(self, other)
    comparing.push(self, other)
    begin
      i = 0
      while i < __size__
        element = __aref__(i)
        against = other.__aref__(i)
        return false unless element.__identical__(against) || element.eql?(against)
        i = i + 1
      end
    ensure
      comparing.pop(2)
    end
    true
  end

  # A fold of the elements' own `hash` (#22), so an Array holding a Hash, or a
  # key class with a custom `hash`, digests by content the way `eql?` compares.
  # The class is not in it: measured, a subclass hashes like a plain Array.
  def hash
    __recursive_hash__(__hash_combine__(:__byru_recursive_array__, __size__)) do
      digest = __hash_combine__(:__byru_array__, __size__)
      i = 0
      while i < __size__
        element = __aref__(i)
        digest = __hash_combine__(digest, __any_hash__(element) || __element_hash__(element))
        i = i + 1
      end
      digest
    end
  end

  # `min`, `max` and `minmax` are Array's own in Ruby, not Enumerable's:
  # `Array.instance_method(:min).owner` is Array. The primitives answer for
  # plain numbers, Strings and Symbols, and for Arrays of those, and send any
  # other call to these.
  def __min_slow__(count = nil, &block)
    __extremum__(count, block, -1)
  end

  def __max_slow__(count = nil, &block)
    __extremum__(count, block, 1)
  end

  # Goes on with a `min`, or a `max` when `most`, that the primitive stopped as
  # it does a sort (`__sort_on__`), from what it left.
  def __extreme_on__(most, state)
    until state.__size__ == 1
      if state.__size__ == 3
        sorted = state.__aref__(0).__sort__
        return most ? sorted.__reverse__ : sorted
      end
      Thread.__turn__
      count = state.__size__ == 4 ? state.__aref__(1) : nil
      state = __extreme_more__(most, state)
      return __extremum__(count, nil, most ? 1 : -1) if nil.equal?(state)
    end
    state.__aref__(0)
  end

  # Without a block the best so far is asked `<=>` the next; with one, the
  # block is given the next and then the best.
  def __extremum__(count, block, want)
    unless nil.equal?(count)
      converted = !(Integer === count)
      count = __extreme_count__(count, 1)
      # A count the primitive could not read, and can now.
      return want < 0 ? __min__(count) : __max__(count) if converted && block.nil?
      # Fewer than are held at once, so there is nothing to drop on the way.
      return __extremes__(count, want, block, nil, :__each__) if __size__ >= count * 4
      held = __copy__
      return __sort_extremes__(held, held, count, want, block)
    end
    best = __aref__(0)
    i = 1
    while i < __size__
      item = __aref__(i)
      if block.nil?
        cmp = best <=> item
        cmp = __compared__(cmp, best, item) unless Integer === cmp
        best = item if want > 0 ? cmp < 0 : cmp > 0
      else
        cmp = __compared__(block.call(item, best), item, best)
        best = item if want > 0 ? cmp > 0 : cmp < 0
      end
      i = i + 1
    end
    best
  end

  # With a block it is Enumerable's, which calls `each`.
  def minmax
    return super if block_given?
    # The greatest first, which is the order CRuby's compiler gives the two
    # calls: a program's own `<=>`, and a failure's message, can tell.
    most = __max__
    [__min__, most]
  end

  # Element by element, each compared with its own `==` — which is what lets an
  # Array of Hashes compare, now that `Hash#==` is Ruby (#22). Measured on ruby
  # 4.0.7: a non-Array that has `to_ary` is asked `other == self`, and two
  # Arrays that contain themselves compare equal rather than recursing forever.
  def ==(other)
    return true if __identical__(other)
    unless Array === other
      return false unless Hash.__responds__(other, :to_ary)
      return other.__equal__(self)
    end
    return false unless __size__ == other.__size__
    comparing = Array.__comparing__
    return true if comparing.__holds__?(self, other)
    comparing.push(self, other)
    begin
      i = 0
      while i < __size__
        element = __aref__(i)
        against = other.__aref__(i)
        return false unless element.__equal__(against)
        # An element's `==` may have changed either one. Measured.
        return false unless __size__ == other.__size__
        i = i + 1
      end
    ensure
      comparing.pop(2)
    end
    true
  end

  # What `==` is part-way through, innermost last, as one object and then the
  # other of each pair. Per heap, on `Array`.
  def self.__comparing__
    @__comparing__ ||= []
  end

  # A subclass's instance answers a plain Array copy. Measured.
  def to_a
    return self if Array.equal?(__reflect_class_of__(self)) || Array.equal?(Kernel.__class_of__(self))
    __copy__
  end

  # `ary_make_shared_copy`: a plain Array of the same elements.
  def __copy__
    __aref__(0, __size__)
  end

  # An Array is its own array pattern subject (#165).
  def deconstruct
    self
  end

  def to_ary
    self
  end

  # `shift` and `shift(n)` are a primitive, which moves where the array
  # starts in its storage rather than copying the rest down, so draining an
  # array from the front is linear overall (#733). It hands a count that is
  # not an Integer here, to be converted with `to_int`.
  def __shift_other__(count)
    __check_frozen__
    wanted = __count__(count)
    __shift__(wanted > __size__ ? __size__ : wanted)
  end

  def clear
    __check_frozen__
    __refill__([])
  end

  # `[a, *b, c]` (#157). Appends the elements of `other` to this array and
  # answers this array, so the compiler can chain one call per piece.
  #
  # The splat conversion lives here rather than in the lowering because it is
  # Ruby's rule, not the compiler's: CRuby's `splatarray`, which spreads what
  # `rb_check_to_array` makes of `x`. An Array, a subclass's included, is
  # spread as it is. `nil` spreads nothing, and CRuby 4.0 no longer asks its
  # `to_a` to say so. Anything else is asked for `to_a` the way
  # `rb_check_funcall` asks — a private one counts, a `respond_to?` that says
  # no is believed, and a `method_missing` may answer — and wrapped in a
  # one-element array when there is none or it answers nil. A `to_a` that
  # answers anything else is a TypeError naming both classes, in 4.0's words.
  # `Insn::SplatArray` sends this for a call's `*x` too (#835).
  def __concat_splat__(other)
    return self if nil.equal?(other)
    spread = other
    unless Array === other
      spread = Kernel.__check_funcall__(other, :to_a) { nil }
      if nil.equal?(spread)
        spread = [other]
      elsif !(Array === spread)
        klass = Kernel.__class_of__(other).to_s
        raise TypeError, "can't convert " + klass + " to Array (" + klass + "#to_a gives " +
                         Kernel.__class_of__(spread).to_s + ")"
      end
    end
    i = 0
    while i < spread.__size__
      push(spread.__aref__(i))
      i = i + 1
    end
    self
  end

  # A frozen Array refuses every mutator, including one that would not have
  # changed anything: `[1].freeze.concat([])` is a FrozenError. Measured.
  def __check_frozen__
    Kernel.__check_frozen__(self) if __frozen__
  end

  # `rb_ary_to_h`, which is not Enumerable's: each pair through `to_ary`, and
  # the errors name the index.
  def to_h
    out = {}
    i = 0
    while i < __size__
      element = __aref__(i)
      element = yield(element) if block_given?
      pair = Array.__check_array__(element)
      if pair.nil?
        raise TypeError, "wrong element type " + Kernel.__class_of__(element).to_s + " at " + i.to_s +
                         " (expected array)"
      end
      unless pair.__size__ == 2
        raise ArgumentError, "wrong array length at " + i.to_s + " (expected 2, was " + pair.__size__.to_s + ")"
      end
      out[pair.__aref__(0)] = pair.__aref__(1)
      i += 1
    end
    out
  end

  # `rb_ary_concat_multi`: every argument through `to_ary`, and with more than
  # one they are joined first, so `a.concat(a, a)` appends `a` as it was.
  def concat(*others)
    __check_frozen__
    if others.size == 1
      added = Array.__to_ary__(others[0])
    else
      added = []
      others.each { |other| added.__aset__(added.size, 0, Array.__to_ary__(other)) }
    end
    __aset__(__size__, 0, added)
    self
  end

  # Nested Arrays join flat, with the same separator; an Array that holds
  # itself is an ArgumentError. The result starts US-ASCII and takes each
  # part's encoding as `<<` negotiates it, so incompatible parts raise
  # `Encoding::CompatibilityError`. Measured.
  # `$,` is the default separator, nil for none. Measured.
  def join(separator = nil)
    if separator.nil? && !$,.nil?
      __warning__("$, is set to non-nil value", false, :deprecated)
      separator = $,
    end
    # An empty Array answers before the separator is converted, as
    # `rb_ary_join` does.
    return "".b.__force_encoding__(2) if __size__ == 0
    separator = String.__coerce__(separator) unless separator.nil?
    out = "".b.__force_encoding__(2)
    __join_into__(out, separator, [], [true])
    out
  end

  # `first` is a one-element flag: CRuby copies the first part's encoding
  # onto the result before appending, so an ASCII-only UTF-8 first part
  # makes the whole join UTF-8.
  def __join_into__(out, separator, seen, first)
    raise ArgumentError, "recursive array join" if seen.__holds__?(self)
    seen.push(self)
    asked = seen.size > 1
    i = 0
    while i < __size__
      out << separator if separator && i > 0
      # `ary_join_1`'s order: a String, an Array, then `to_str`, `to_ary`
      # and `to_s`, where a conversion that answers nil declines and the
      # next one is tried.
      part = __aref__(i)
      unless String === part
        item = part
        part = nil
        # `rb_ary_join` asks the first that is not a String for `to_str`, an
        # Array too, before `ary_join_1` begins again with it.
        String.try_convert(item) unless asked || __reflect_class_in__(item, EXACT) || __reflect_class_in__(item, ONLY_ARRAY)
        asked = true
        nested = Array === item ? item : nil
        # A number, a Symbol or nil converts to neither.
        unless nested || Integer === item || Symbol === item || Float === item || nil.equal?(item)
          part = String.try_convert(item)
          nested = Array.__check_array__(item) if part.nil?
        end
        if nested
          nested.__join_into__(out, separator, seen, first)
        elsif part.nil?
          part = Array.__as_string__(item.to_s, item)
        end
      end
      if part
        if first[0]
          out.__force_encoding__(part.__encoding_index__)
          first[0] = false
        end
        out << part
      end
      i += 1
    end
    seen.pop
  end

  # `rb_obj_as_string_result`: what a `to_s` answered if it is a String, and
  # `Kernel#to_s` if it is not.
  def self.__as_string__(answer, object)
    return answer if String === answer
    Kernel.instance_method(:to_s).bind_call(object)
  end

  # In the first element's `inspect` encoding, negotiating as it appends; an
  # empty Array is US-ASCII, and one that holds itself shows `[...]` there.
  # Measured.
  def inspect
    return "[]".b.__force_encoding__(2) if __size__ == 0
    Kernel.__inspect_guard__(self, "[...]") do
      # `rb_inspect`'s `rb_obj_as_string`: an `inspect` that answers
      # something else is sent `to_s`. The first element is taken out of the
      # loop, so the others pay for no test of which one they are.
      # Then `rb_inspect` escapes one that is in neither the default
      # encoding nor ASCII (`String.__inspect_target__`); the test is inline, so
      # the common element pays for no send.
      target = String.__inspect_target__
      part = __aref__(0).inspect
      part = Array.__as_string__(part.to_s, part) unless String === part
      part = String.__escape__(part) unless part.__encoding_index__ == target || part.ascii_only?
      out = "[".b.__force_encoding__(part.__encoding_index__)
      out << part
      i = 1
      while i < __size__
        out << ", "
        part = __aref__(i).inspect
        if String === part
          part = String.__escape__(part) if part.__encoding_index__ != target && !part.ascii_only?
        else
          part = Array.__as_string__(part.to_s, part)
          part = String.__escape__(part) unless part.__encoding_index__ == target || part.ascii_only?
        end
        out.__append_as_string__(part)
        i += 1
      end
      out << "]"
    end
  end

  # An alias, as in CRuby: a subclass's own `inspect` does not change `to_s`,
  # and the two are one method to `Method#==`.
  alias to_s inspect
end

# The rest of `Array` (#21), all Ruby over `[]`, `[]=` and their slice forms.
# Every rule below was measured against ruby 4.0.7; the ones that are not
# obvious say so where they are applied.
class Array
  # `Array[1, 2]`, and `MyArray[1, 2]`, which answers an instance of the
  # subclass.
  def self.[](*items)
    allocate.__refill__(items)
  end

  # `rb_check_array_type`, which is all CRuby's `try_convert` is.
  def self.try_convert(value)
    __check_array__(value)
  end

  # An operand that has to be an Array: itself, or its `to_ary`.
  def self.__coerce__(value)
    __to_ary__(value)
  end

  # --- set arithmetic -------------------------------------------------------
  # Membership is `hash` and `eql?`, a Hash's rule, which is what keeps `1` and
  # `1.0` apart here as they are as keys.
  #
  # Up to `SMALL_ARRAY_LEN` elements are compared one by one with `eql?`, and
  # more through a Hash, which asks for `hash` first. A Hash is the quicker here
  # for few too, so it serves wherever the elements cannot tell (`EXACT`).
  SMALL_ARRAY_LEN = 16
  private_constant :SMALL_ARRAY_LEN

  # `ary_make_hash`: the elements as keys. Nil if `few` and one can tell.
  def __member_table__(few)
    table = {}
    i = 0
    while (element = __aref__(i)) || i < __size__
      return nil if few && !__reflect_class_in__(element, EXACT)
      table[element] = true
      i = i + 1
    end
    table
  end

  # `rb_ary_includes_by_eql`.
  def __include_eql__(item)
    i = 0
    while (element = __aref__(i)) || i < __size__
      return true if item.__identical__(element) || item.eql?(element)
      i = i + 1
    end
    false
  end

  def -(other)
    other = Array.__to_ary__(other)
    few = __size__ <= SMALL_ARRAY_LEN || other.__size__ <= SMALL_ARRAY_LEN
    table = other.__member_table__(few)
    out = []
    i = 0
    while (element = __aref__(i)) || i < __size__
      i = i + 1
      next if table && (!few || __reflect_class_in__(element, EXACT)) ? table.key?(element) : other.__include_eql__(element)
      out.push(element)
    end
    out
  end

  def difference(*others)
    others = others.map { |other| Array.__to_ary__(other) }
    out = __copy__
    others.each { |other| out = out - other }
    out
  end

  def &(other)
    other = Array.__to_ary__(other)
    few = __size__ <= SMALL_ARRAY_LEN && other.__size__ <= SMALL_ARRAY_LEN
    table = other.__member_table__(few)
    out = []
    i = 0
    while (element = __aref__(i)) || i < __size__
      i = i + 1
      table = nil if few && table && !__reflect_class_in__(element, EXACT)
      if table
        next unless table[element]
        table[element] = false
      else
        next unless other.__include_eql__(element) && !out.__include_eql__(element)
      end
      out.push(element)
    end
    out
  end

  def intersection(*others)
    out = __copy__
    others.each { |other| out = out & other }
    out
  end

  def intersect?(other)
    longer = self
    shorter = Array.__to_ary__(other)
    few = __size__ <= SMALL_ARRAY_LEN && shorter.__size__ <= SMALL_ARRAY_LEN
    longer, shorter = shorter, longer if !few && __size__ <= shorter.__size__
    table = shorter.__member_table__(few)
    i = 0
    while (element = longer.__aref__(i)) || i < longer.__size__
      i = i + 1
      if table && (!few || __reflect_class_in__(element, EXACT)) ? table.key?(element) : shorter.__include_eql__(element)
        return true
      end
    end
    false
  end

  def |(other)
    __union__([self, Array.__to_ary__(other)])
  end

  def union(*others)
    __union__([self] + others.map { |other| Array.__to_ary__(other) })
  end

  def __union__(arrays)
    total = 0
    arrays.each { |array| total = total + array.__size__ }
    few = total <= SMALL_ARRAY_LEN
    seen = {}
    out = []
    arrays.each do |array|
      i = 0
      while (element = array.__aref__(i)) || i < array.__size__
        i = i + 1
        # From the first that can tell on, one by one against all so far.
        seen = nil if few && seen && !__reflect_class_in__(element, EXACT)
        if seen
          next if seen.key?(element)
          seen[element] = true
        elsif out.__include_eql__(element)
          next
        end
        out.push(element)
      end
    end
    out
  end

  # Through a Hash, whatever the size, so `eql?`/`hash` decide sameness.
  def uniq
    return __copy__ if __size__ <= 1
    out = []
    seen = {}
    i = 0
    while i < __size__
      element = __aref__(i)
      i = i + 1
      key = block_given? ? yield(element) : element
      next if seen.key?(key)
      seen[key] = true
      out.push(element)
    end
    out
  end

  # A String joins, an Integer repeats; nothing else, and a negative count is
  # an ArgumentError. Either way the answer is a plain Array.
  def *(operand)
    text = Integer === operand ? nil : String.try_convert(operand)
    return __join__(text) unless text.nil?
    count = Array.__long__(operand)
    raise ArgumentError, "negative argument" if count < 0
    raise ArgumentError, "argument too big" if count > 0 && ARY_MAX_SIZE / count < __size__
    out = []
    while count > 0
      i = 0
      while i < __size__
        out.push(__aref__(i))
        i = i + 1
      end
      count = count - 1
    end
    out
  end

  # --- rewriting in place ---------------------------------------------------

  # Put `elements` where this array's contents were, keeping the object.
  def __refill__(elements)
    __aset__(0, __size__, elements)
    self
  end

  def replace(other)
    __check_frozen__
    other = Array.__to_ary__(other)
    __identical__(other) ? self : __refill__(other)
  end

  # What `dup` and `clone` call on the copy, which arrives empty: `Kernel#dup`
  # copies the cell, and an Array's cell holds a *pointer* to its storage, so
  # the primitive hands over a copy with storage of its own and this fills it.
  alias initialize_copy replace
  private :initialize_copy

  def map!
    return __sized_enum__(:collect!.equal?(__callee__) ? :collect! : :map!) unless block_given?
    __check_frozen__
    i = 0
    while i < __size__
      __aset__(i, yield(__aref__(i)))
      i = i + 1
    end
    self
  end
  alias collect! map!

  # Keep what the block says to keep. `select!`/`filter!` and `reject!` answer
  # nil when nothing changed; `keep_if` and `delete_if` always answer self.
  #
  # In place and as it goes, as CRuby's `ary_reject_bang` is: if the block
  # raises part-way, what was already dropped stays dropped and the rest —
  # the element that raised included — stays. Measured.
  def __keep__(keep)
    before = __size__
    read = 0
    write = 0
    begin
      while read < __size__
        element = __aref__(read)
        verdict = yield(element) ? true : false
        read = read + 1
        if verdict == keep
          __aset__(write, element)
          write = write + 1
        end
      end
    ensure
      __aset__(write, __size__ - write, __take__(read, __size__ - read))
    end
    __size__ != before
  end

  def select!(&block)
    return __sized_enum__(:filter!.equal?(__callee__) ? :filter! : :select!) if block.nil?
    __check_frozen__
    __keep__(true, &block) ? self : nil
  end
  alias filter! select!

  def keep_if(&block)
    return __sized_enum__(:keep_if) if block.nil?
    __check_frozen__
    __keep__(true, &block)
    self
  end

  def reject!(&block)
    return __sized_enum__(:reject!) if block.nil?
    __check_frozen__
    __keep__(false, &block) ? self : nil
  end

  def delete_if(&block)
    return __sized_enum__(:delete_if) if block.nil?
    __check_frozen__
    __keep__(false, &block)
    self
  end

  # Every element `==` to `value` goes. The answer is the last element that
  # went — the array's own, not the argument — or the block's value, or nil.
  def delete(value)
    found = nil
    hit = false
    kept = []
    i = 0
    while (element = __aref__(i)) || i < __size__
      if element.__equal__(value)
        found = element
        hit = true
      else
        kept.push(element)
      end
      i = i + 1
    end
    unless hit
      return yield(value) if block_given?
      return nil
    end
    __check_frozen__
    __refill__(kept)
    found
  end

  def delete_at(index)
    index = Array.__long__(index)
    index = index + __size__ if index < 0
    return nil if index < 0 || index >= __size__
    __check_frozen__
    found = __aref__(index)
    __aset__(index, 1, [])
    found
  end

  def compact
    out = []
    i = 0
    while i < __size__
      element = __aref__(i)
      out.push(element) unless nil.equal?(element)
      i = i + 1
    end
    out
  end

  def compact!
    __check_frozen__
    __keep__(false) { |element| nil.equal?(element) } ? self : nil
  end

  def uniq!(&block)
    __check_frozen__
    kept = __uniq__(&block)
    return nil if kept.size == __size__
    __refill__(kept)
  end

  def reverse!
    __check_frozen__
    __refill__(__reverse__)
  end

  def sort(&block)
    if block.nil?
      # All numbers, all plain Strings, all Symbols, or Arrays of those: a
      # primitive sorts them.
      plain = __sort_plain__
      return plain unless plain.nil?
    end
    __merge_sort__(__copy__, block)
  end

  # Goes on with a sort the primitive stopped, each time something waited for
  # the thread: another's turn, or a signal to handle. `state` is the elements
  # so far, their keys or nil, and the ends of the runs in order. What runs in
  # between may change the receiver, as in CRuby, which sorts a copy too.
  def __sort_on__(state)
    while state.__size__ == 3
      Thread.__turn__
      state = __sort_more__(state)
    end
    items = state.__aref__(0)
    return items if state.__size__ == 1
    # A `<=>` was replaced in between: Ruby asks that one.
    keys = state.__aref__(1)
    nil.equal?(keys) ? __merge_sort__(items, nil) : __merge_keyed__(keys, items)
  end

  def sort!(&block)
    __check_frozen__
    __refill__(__sort__(&block))
  end

  # `sort_by` is sent, as CRuby's `rb_ary_sort_by_bang` sends it.
  def sort_by!(&block)
    return __sized_enum__(:sort_by!) if block.nil?
    __check_frozen__
    __size__ > 1 ? __replace__(sort_by(&block)) : self
  end

  def rotate(count = 1)
    count = Array.__long__(count)
    return [] if __size__ == 0
    shift = count % __size__
    __take__(shift, __size__) + __take__(0, shift)
  end

  def rotate!(count = 1)
    __check_frozen__
    __refill__(__rotate__(count))
  end

  # `-1` is after the last element and a negative index counts from there, so
  # the smallest allowed is `-(size + 1)`. Past the end pads with nil.
  def insert(index, *items)
    __check_frozen__
    index = Array.__long__(index)
    return self if items.empty?
    if index < 0
      at = index + __size__ + 1
      if at < 0
        raise IndexError, "index #{index} too small for array; minimum: -#{__size__ + 1}"
      end
      index = at
    end
    __aset__(index, 0, items)
    self
  end

  # `fill(value)`, `fill(value, start, length)`, `fill(value, range)` and the
  # same three with a block taking the index instead of a value. A start before
  # the front clamps to 0; a range starting before it is a RangeError.
  def fill(*given)
    if block_given?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0..2)" if given.size > 2
      value = nil
      bounds = given
    else
      raise ArgumentError, "wrong number of arguments (given 0, expected 1..3)" if given.empty?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 1..3)" if given.size > 3
      value = given[0]
      bounds = given.__take__(1, 2)
    end
    if bounds.size == 1 && Range === bounds[0]
      start, count = __strict_span__(bounds[0])
    else
      start = bounds.empty? || bounds[0].nil? ? 0 : Array.__long__(bounds[0])
      start = start + __size__ if start < 0
      start = 0 if start < 0
      count = bounds.size > 1 && !bounds[1].nil? ? Array.__long__(bounds[1]) : __size__ - start
    end
    __check_frozen__
    return self if count < 0
    # `rb_ary_fill`'s guard: the end has to be addressable.
    raise ArgumentError, "argument too big" if start >= ARY_MAX_SIZE || count > ARY_MAX_SIZE - start
    i = start
    stop = start + count
    while i < stop
      __aset__(i, block_given? ? yield(i) : value)
      i = i + 1
    end
    self
  end

  # The span of a Range that is written through or padded: one that starts
  # before the front is a RangeError.
  def __strict_span__(range)
    __range_span__(range.begin, range.end, range.exclude_end?, true) ||
      raise(RangeError, "#{range.inspect} out of range")
  end

  # --- reading --------------------------------------------------------------

  def values_at(*selectors)
    out = []
    n = 0
    while n < selectors.size
      selector = selectors[n]
      n = n + 1
      if Range === selector
        i, count = __strict_span__(selector)
        stop = i + count
        while i < stop
          out.push(__aref__(i))
          i = i + 1
        end
      else
        out.push(__at__(selector))
      end
    end
    out
  end

  def fetch(*given)
    if given.empty? || given.size > 2
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 1..2)"
    end
    __warning__("block supersedes default value argument") if given.size == 2 && block_given?
    index = Array.__long__(given[0])
    at = index < 0 ? index + __size__ : index
    return __aref__(at) if at >= 0 && at < __size__
    # The block gets the argument as given, not its `to_int`.
    return yield(given[0]) if block_given?
    return given[1] if given.size == 2
    raise IndexError, "index #{index} outside of array bounds: #{-__size__}...#{__size__}"
  end

  def fetch_values(*indexes, &block)
    indexes.map { |index| block.nil? ? fetch(index) : fetch(index, &block) }
  end

  # The rest of the path goes to the element in one call, as `rb_obj_dig` makes it.
  def dig(index, *rest)
    value = __at__(index)
    return value if rest.empty?
    return value.dig(*rest) if __reflect_class_in__(value, ONLY_ARRAY) || Hash.equal?(__reflect_class_of__(value))
    return nil if nil.equal?(value)
    Kernel.__check_funcall__(value, :dig, *rest) do
      raise TypeError, "#{__reflect_class_of__(value)} does not have #dig method"
    end
  end

  def assoc(key)
    __pair_with__(0, key)
  end

  def rassoc(value)
    __pair_with__(1, value)
  end

  def __pair_with__(at, wanted)
    i = 0
    while i < __size__
      pair = Array.__check_array__(__aref__(i))
      if !nil.equal?(pair) && pair.__size__ > at
        element = pair.__aref__(at)
        return pair if element.__equal__(wanted)
      end
      i = i + 1
    end
    nil
  end

  def rindex(*wanted)
    if wanted.size > 1
      raise ArgumentError, "wrong number of arguments (given #{wanted.size}, expected 0..1)"
    end
    i = __size__ - 1
    if wanted.empty?
      return __sized_enum__(:rindex, [], nil) unless block_given?
      while i >= 0
        return i if yield(__aref__(i))
        i = i - 1
        i = __size__ - 1 if i >= __size__
      end
      return nil
    end
    __warning__("given block not used") if block_given?
    wanted = wanted[0]
    while i >= 0
      element = __aref__(i)
      return i if element.__equal__(wanted)
      i = i - 1
      i = __size__ - 1 if i >= __size__
    end
    nil
  end

  # `find` from the end (Ruby 4.0).
  #
  # The index is clamped to the array after every yield, so a block that
  # shrinks the array ends the walk rather than reading past it. Measured.
  def rfind(ifnone = (bare = true; nil))
    return __sized_enum__(:rfind, bare ? [] : [ifnone], nil) unless block_given?
    i = __size__ - 1
    while i >= 0
      element = __aref__(i)
      return element if yield(element)
      i = i - 1
      i = __size__ - 1 if i >= __size__
    end
    nil.equal?(ifnone) ? nil : ifnone.call
  end

  # From the end, CRuby's way: the position counts down and is clamped to the
  # array after each yield, so one that grows keeps its place and one that
  # shrinks is not read past.
  def reverse_each
    return __sized_enum__(:reverse_each) unless block_given?
    i = __size__
    while i > 0
      i = i - 1
      yield __aref__(i)
      i = __size__ if __size__ < i
    end
    self
  end

  # Each argument gives only as many items as the receiver has, read with
  # `each` and broken off — `take_items` — so an endless one is fine.
  # ponytail: an empty receiver takes nothing, where `take_items` counts down
  # past zero and reads the argument to its end, endlessly for an endless one.
  def zip(*others)
    wanted = __size__
    lists = others.map do |other|
      list = Array.__check_array__(other)
      next list.__take__(0, wanted) unless list.nil?
      unless Hash.__responds__(other, :each)
        raise TypeError, "wrong argument type #{Kernel.__class_of__(other)} (must respond to :each)"
      end
      taken = []
      if wanted > 0
        other.each do |*__item__|
          taken.push(__item__)
          break if taken.size >= wanted
        end
      end
      taken
    end
    rows = []
    i = 0
    while i < __size__
      row = [__aref__(i)]
      lists.each { |list| row.push(list[i]) }
      if block_given?
        yield row
      else
        rows.push(row)
      end
      i = i + 1
    end
    block_given? ? nil : rows
  end

  def transpose
    rows = __map__ { |row| Array.__to_ary__(row) }
    return [] if rows.empty?
    width = rows[0].__size__
    rows.each do |row|
      unless row.__size__ == width
        raise IndexError, "element size differs (#{row.__size__} should be #{width})"
      end
    end
    out = []
    width.times { |column| out.push(rows.map { |row| row.__aref__(column) }) }
    out
  end

  # `level` deep, or all the way with a negative or no level. An Array that
  # contains itself cannot be flattened all the way: ArgumentError, measured.
  # With a level it can, as deep as the level says: `a = [1]; a << a;
  # a.flatten(2)` is `[1, 1, 1, [1, [...]]]`, measured.
  def flatten(level = nil)
    out = []
    __flatten_into__(out, self, nil.equal?(level) ? -1 : Array.__long__(level))
    out
  end

  def flatten!(level = nil)
    __check_frozen__
    out = []
    __flatten_into__(out, self, nil.equal?(level) ? -1 : Array.__long__(level)) ? __refill__(out) : nil
  end

  # CRuby's `flatten()`, a loop over an explicit stack rather than a call per
  # level, so 10,000 levels cost what 10,000 elements do (#741).
  #
  # Each element is `rb_check_array_type`'s, and only above `level`: one at
  # the bottom is kept without being asked for `to_ary`. `plain` holds the
  # classes this call has found nothing to ask in, so a leaf of a class seen
  # before costs one native identity scan rather than `rb_check_funcall`'s
  # reflection.
  #
  # Only an unlimited flatten looks for recursion, as CRuby's does. `path` is
  # the arrays open from the top down. The first `scan` of them are compared
  # one by one, which is all most walks ever open; past those, `open` files
  # each under where it sits in `path`. An entry left by
  # an array since closed points at a slot that is gone or holds another
  # array, so nothing is ever deleted, and the check costs one lookup however
  # deep the walk is.
  #
  # Answers whether it met an Array, which is what `flatten!` answers nil for.
  def __flatten_into__(out, array, level)
    plain = []
    path = [array]
    check = level < 0
    scan = 16
    open = nil
    indices = []
    index = 0
    met = false
    while true
      while index < array.__size__
        element = array.__aref__(index)
        index += 1
        nested = nil
        if level < 0 || indices.size < level
          if Array === element
            nested = element
          elsif !__reflect_class_in__(element, plain)
            klass = __reflect_class_of__(element)
            if Kernel.__funcall_plain__?(klass, :to_ary)
              plain.push(klass)
            else
              nested = Array.__check_array__(element)
            end
          end
        end
        if nested.nil?
          out.push(element)
          next
        end
        if check
          depth = path.size
          scanned = depth < scan ? depth : scan
          at = 0
          while at < scanned
            raise ArgumentError, "tried to flatten recursive array" if path[at].__identical__(nested)
            at += 1
          end
          if depth > scan
            at = open[nested]
            if !at.nil? && at < depth && path[at].__identical__(nested)
              raise ArgumentError, "tried to flatten recursive array"
            end
          end
          if depth >= scan
            open ||= {}.compare_by_identity
            open[nested] = depth
          end
        end
        met = true
        path.push(nested)
        indices.push(index)
        array = nested
        index = 0
      end
      break if indices.empty?
      path.pop
      array = path[-1]
      index = indices.pop
    end
    met
  end

  # `slice!` is `slice`, and the part it answers is removed.
  def slice!(*given)
    __check_frozen__
    if given.size == 2
      start = Array.__long__(given[0])
      count = Array.__long__(given[1])
    elsif given.size != 1
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 1..2)"
    elsif Range === given[0]
      range = given[0]
      start, count = __range_span__(range.begin, range.end, range.exclude_end?, false)
      return nil if start.nil?
    else
      return __delete_at__(given[0])
    end
    part = __subseq__(start, count)
    return nil if part.nil?
    __aset__(start < 0 ? start + __size__ : start, part.size, [])
    part
  end

  # --- search ---------------------------------------------------------------

  # Find-minimum mode when the block answers true/false/nil, find-any mode
  # when it answers a number; anything else is a TypeError. Measured wording.
  def bsearch(&block)
    return __sized_enum__(:bsearch, [], nil) if block.nil?
    at = __bsearch_index__(&block)
    at.nil? ? nil : __aref__(at)
  end

  def bsearch_index
    return __sized_enum__(:bsearch_index, [], nil) unless block_given?
    low = 0
    high = __size__
    found = nil
    while low < high
      mid = low + (high - low) / 2
      verdict = yield(__aref__(mid))
      if true == verdict
        found = mid
        high = mid
      elsif verdict
        unless Numeric === verdict
          raise TypeError, "wrong argument type #{Kernel.__class_of__(verdict)} (must be numeric, true, false or nil)"
        end
        order = Integer === verdict ? verdict : __compared__(verdict <=> 0, verdict, 0)
        return mid if order == 0
        if order < 0
          high = mid
        else
          low = mid + 1
        end
      else
        low = mid + 1
      end
    end
    found
  end

  # --- random order ---------------------------------------------------------
  # CRuby's `array.c`, draw for draw, so a seeded generator answers the order
  # CRuby does: `%w[a b c].shuffle(random: Random.new(1))` is `%w[a c b]` in
  # both. `random:` is the `Random` class — the default generator — a
  # `Random`, or anything with a public `rand`.

  # A uniform index in 0..limit: CRuby's `rb_random_ulong_limited`. A Random
  # draws it itself; anything else is asked for `rand(limit + 1)`, and its
  # answer converted with `to_int` and checked. Measured wording.
  def __random_upto__(random, limit)
    return Random.__default__.__limited__(limit) if Random.equal?(random)
    return random.__limited__(limit) if Random === random
    value = Integer.__index__(random.rand(limit + 1))
    raise RangeError, "random number too small #{value}" if value < 0
    raise RangeError, "random number too big #{value}" if value > limit
    value
  end

  # The Random that draws for `random:`, or nil for anything else.
  def __generator_for__(random)
    return Random.__default__ if Random.equal?(random)
    return random if Random === random
    nil
  end

  # `count` draws of `__random_upto__`, under `top`, `top - 1`, ... in turn.
  # A Random answers them in one call: a draw from one runs no Ruby, so
  # nothing can change between them, and a send per draw was most of the
  # cost of a long `sample` (#697). Anything else is asked once per draw.
  def __random_draws__(random, top, count)
    return [] if count == 0
    generator = __generator_for__(random)
    return generator.__limited_down__(top, count) unless generator.nil?
    Array.new(count) { |k| __random_upto__(random, top - k) }
  end

  # Fisher-Yates from the end, as `rb_ary_shuffle_bang`.
  def shuffle!(random: Random)
    __check_frozen__
    length = __size__
    # A Random's draws are taken at once; anything else's one at a time, so
    # a `rand` that changes the array is caught at the next draw.
    draws = __generator_for__(random).nil? ? nil : __random_draws__(random, length - 1, length)
    i = length
    while i > 0
      j = draws.nil? ? __random_upto__(random, i - 1) : draws[length - i]
      raise RuntimeError, "modified during shuffle" unless __size__ == length
      i = i - 1
      swap = __aref__(i)
      __aset__(i, __aref__(j))
      __aset__(j, swap)
    end
    self
  end

  def shuffle(random: Random)
    __copy__.shuffle!(random: random)
  end

  # `sample` answers one element, `sample(n)` an Array of up to n distinct
  # positions. CRuby picks the positions three ways by n — up to ten drawn and
  # placed among each other, a sparse swap for a small n of a big array, a
  # partial shuffle otherwise — and each consumes the generator differently,
  # so all three are here. The array may change under a `rand` that is not a
  # Random's; what is read after the draws is re-measured, as CRuby does.
  def sample(*count, random: Random)
    if count.size > 1
      raise ArgumentError, "wrong number of arguments (given #{count.size}, expected 0..1)"
    end
    length = __size__
    if count.empty?
      return __aref__(0) if length < 2
      return __aref__(__random_upto__(random, length - 1))
    end
    n = Integer.__index__(count[0])
    raise ArgumentError, "negative sample number" if n < 0
    n = length if n > length
    draws = n <= 10 ? __random_draws__(random, length - 1, n) : nil
    drawn_from = length
    length = __size__
    if length < drawn_from && !draws.nil?
      draws.each { |draw| return [] if draw >= length }
    end
    n = length if n > length
    case n
    when 0
      return []
    when 1
      return [__aref__(draws[0])]
    when 2
      first, second = draws
      second = second + 1 if second >= first
      return [__aref__(first), __aref__(second)]
    when 3
      first, second, third = draws
      low = second
      high = first
      if second >= first
        low = first
        second = second + 1
        high = second
      end
      if third >= low
        third = third + 1
        third = third + 1 if third >= high
      end
      return [__aref__(first), __aref__(second), __aref__(third)]
    end
    unless draws.nil?
      # Each draw counts among the positions not yet taken: step past every
      # taken one at or below it, in order.
      sorted = []
      picked = []
      draws.first(n).each do |draw|
        j = 0
        while j < sorted.size && draw >= sorted[j]
          draw = draw + 1
          j = j + 1
        end
        sorted.insert(j, draw)
        picked.push(draw)
      end
      return picked.map { |at| __aref__(at) }
    end
    threshold =
      if length < 2560 then length / 128
      elsif length < 5120 then length / 64
      elsif length < 10240 then length / 32
      else length / 16
      end
    if n <= threshold / 2
      # The partial shuffle below, with the swaps kept in a Hash rather than
      # a copy of the whole array.
      draws = __random_draws__(random, length - 1, n)
      picks = Array.new(n) { |i| draws[i] + i }
      length = __size__
      if length <= picks.max
        n = 0
      elsif n > length
        n = length
      end
      moved = {}
      return Array.new(n) do |i|
        j = picks[i]
        from = moved.fetch(j, j)
        moved[j] = moved.fetch(i, i)
        __aref__(from)
      end
    end
    out = __copy__
    draws = __random_draws__(random, length - 1, n)
    i = 0
    while i < n
      j = draws[i] + i
      swap = out[i]
      out[i] = out[j]
      out[j] = swap
      i = i + 1
    end
    out[0, n]
  end

  # --- combinatorics ----------------------------------------------------------
  # Each takes a block or answers an Enumerator with its size, and iterates a
  # snapshot: measured, changing the array inside the block does not change
  # what is yielded.

  def permutation(*given, &block)
    if given.size > 1
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0..1)"
    end
    # Measured: `size` converts a nil count, and the walk reads it as none.
    if block.nil?
      return __sized_enum__(:permutation, given, lambda do
        __permutation_size__(given.empty? ? __size__ : Array.__long__(given[0]))
      end)
    end
    count = given.empty? || nil.equal?(given[0]) ? __size__ : Array.__long__(given[0])
    items = __copy__
    __permute__(items, count, [], Array.new(items.size, false), block) if count >= 0 && count <= items.size
    self
  end

  def __permutation_size__(count)
    return 0 if count < 0 || count > __size__
    total = 1
    i = 0
    while i < count
      total = total * (__size__ - i)
      i = i + 1
    end
    total
  end

  def __permute__(items, count, chosen, used, block)
    if chosen.size == count
      block.call(chosen.dup)
      return
    end
    i = 0
    while i < items.size
      unless used[i]
        used[i] = true
        chosen.push(items[i])
        __permute__(items, count, chosen, used, block)
        chosen.pop
        used[i] = false
      end
      i = i + 1
    end
  end

  def combination(count, &block)
    chosen = Array.__long__(count)
    return __sized_enum__(:combination, [count], -> { __choose__(__size__, chosen) }) if block.nil?
    items = __copy__
    __combine__(items, chosen, 0, [], block) if chosen >= 0 && chosen <= items.size
    self
  end

  def __choose__(n, k)
    return 0 if k < 0 || k > n
    total = 1
    i = 0
    while i < k
      total = total * (n - i) / (i + 1)
      i = i + 1
    end
    total
  end

  def __combine__(items, count, from, chosen, block)
    if chosen.size == count
      block.call(chosen.dup)
      return
    end
    i = from
    while i < items.size
      chosen.push(items[i])
      __combine__(items, count, i + 1, chosen, block)
      chosen.pop
      i = i + 1
    end
  end

  def repeated_combination(count, &block)
    chosen = Array.__long__(count)
    if block.nil?
      return __sized_enum__(:repeated_combination, [count], lambda do
        chosen < 0 ? 0 : (chosen == 0 ? 1 : __choose__(__size__ + chosen - 1, chosen))
      end)
    end
    items = __copy__
    if chosen == 0
      block.call([])
    elsif chosen > 0 && !items.empty?
      __combine_again__(items, chosen, 0, [], block)
    end
    self
  end

  def __combine_again__(items, count, from, chosen, block)
    if chosen.size == count
      block.call(chosen.dup)
      return
    end
    i = from
    while i < items.size
      chosen.push(items[i])
      __combine_again__(items, count, i, chosen, block)
      chosen.pop
      i = i + 1
    end
  end

  def repeated_permutation(count, &block)
    if block.nil?
      return __sized_enum__(:repeated_permutation, [count], lambda do
        chosen = Array.__long__(count)
        chosen < 0 ? 0 : __size__**chosen
      end)
    end
    chosen = Array.__long__(count)
    items = __copy__
    if chosen == 0
      block.call([])
    elsif chosen > 0 && !items.empty?
      __permute_again__(items, chosen, [], block)
    end
    self
  end

  def __permute_again__(items, count, chosen, block)
    if chosen.size == count
      block.call(chosen.dup)
      return
    end
    items.each do |item|
      chosen.push(item)
      __permute_again__(items, count, chosen, block)
      chosen.pop
    end
  end

  # With a block, each combination is yielded and the receiver answered;
  # without one, all of them as an Array.
  def product(*others, &block)
    lists = [__copy__] + others.map { |other| Array.__to_ary__(other).__copy__ }
    # `rb_ary_product`'s guard on the result it would build: its length has
    # to fit in a C long, unless a list met on the way there is empty. With
    # a block there is no result, and CRuby yields however many there are.
    if block.nil?
      length = 1
      lists.each do |list|
        break if list.empty?
        raise RangeError, "too big to product" if length * list.size > 9223372036854775807
        length *= list.size
      end
    end
    out = block.nil? ? [] : nil
    __product_into__(lists, 0, [], out, block)
    block.nil? ? out : self
  end

  def __product_into__(lists, depth, chosen, out, block)
    if depth == lists.size
      block.nil? ? out.push(chosen.dup) : block.call(chosen.dup)
      return
    end
    lists[depth].each do |item|
      chosen.push(item)
      __product_into__(lists, depth + 1, chosen, out, block)
      chosen.pop
    end
  end

  # `to_enum` for a method given no block, with the length for its size unless
  # it has another or none. CRuby's `RETURN_SIZED_ENUMERATOR` calls neither
  # `to_enum` nor `size`.
  def __sized_enum__(method, arguments = [], size = -> { __size__ })
    Enumerator.allocate.__init_for__(self, method, arguments, size)
  end

  # The public methods the ones above call on an Array, under names a subclass
  # does not override.
  alias __bsearch_index__ bsearch_index
  alias __delete_at__ delete_at
  alias __each__ each
  alias __join__ join
  alias __map__ map
  alias __replace__ replace
  alias __reverse__ reverse
  alias __rotate__ rotate
  alias __sort__ sort
  alias __uniq__ uniq
  alias prepend unshift
end
