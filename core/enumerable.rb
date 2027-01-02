# Enumerable — every method written against `each` alone.
#
# That constraint is the module's whole contract: a class supplies `each` and
# gets the other sixty. It is also what `core/enumerable/` actually tests, since
# its fixtures are classes whose only method is `each`.
#
# Two yield conventions, and they are not interchangeable. A block passed to
# `map` sees the values `each` yielded, with their original arity; a block
# passed to `select` sees them packed into one value. Measured on ruby 4.0.6 by
# `scripts/enumerable-oracle.rb`, which prints what the block received for each
# method — the table below is that output, not a reading of the docs.
#
#   pass-through   map flat_map filter_map find_index all? any? none? one?
#                  count take_while uniq to_h
#   packed         select reject find group_by partition sort_by min_by max_by
#                  each_with_object each_with_index drop_while inject sum
#                  each_entry reverse_each cycle chunk chunk_while slice_when
#
# A method with no block returns an Enumerator over itself, so `each_slice(2)`
# without a block is `to_enum(:each_slice, 2)` and the caller can chain.
module Enumerable
  # `yield 1, 2` reaches a collecting method as `[1, 2]`; `yield 6` as `6`.
  # This is CRuby's `rb_enum_values_pack`, and getting it wrong is the
  # difference between `[[1, 2], 6]` and `[1, 6]`.
  #
  # `|*__item__|` is that, in the core library alone: the name makes the
  # parameter hold one value as it is, `nil` for none, and an Array of several,
  # so that an element costs no Array. `yield(*__item__)` and
  # `block.call(*__item__)` still pass on what `each` yielded, none, one or
  # several. A block answers `nil` to `each` where CRuby's does.

  # --- the collectors -------------------------------------------------------

  def to_a(*args)
    out = []
    # The block answers nil, as CRuby's C collector does: a producer reading
    # `y.yield`'s value sees nil, measured, not the Array being built.
    each(*args) do |*__item__|
      out.push(__item__)
      nil
    end
    out
  end

  def entries(*args)
    to_a(*args)
  end

  def count(*item)
    if item.size > 1
      raise ArgumentError, "wrong number of arguments (given #{item.size}, expected 0..1)"
    end
    n = 0
    if item.size == 1
      __warning__("given block not used") if block_given?
      wanted = item[0]
      each { |*__item__| n = n + 1 if __item__.__equal__(wanted); nil }
    elsif block_given?
      each { |*__item__| n = n + 1 if yield(*__item__); nil }
    else
      each { |*__item__| n = n + 1; nil }
    end
    n
  end

  def first(*count)
    if count.size > 1
      raise ArgumentError, "wrong number of arguments (given #{count.size}, expected 0..1)"
    end
    if count.empty?
      each { |*__item__| return __item__ }
      return nil
    end
    wanted = count[0]
    raise ArgumentError, "negative array size" if wanted < 0
    out = []
    return out if wanted == 0
    each do |*__item__|
      out.push(__item__)
      return out if out.size >= wanted
    end
    out
  end

  # The element is the receiver of `==`, as CRuby's `rb_equal(element, obj)`
  # has it: an element whose `==` is its own decides. Measured.
  def include?(wanted)
    each { |*__item__| return true if __item__.__equal__(wanted) }
    false
  end

  def member?(wanted)
    include?(wanted)
  end

  # `each_slice(3.3)` is legal: a non-Integer size is converted with `to_int`.
  def __to_int__(n)
    return n if n.is_a?(Integer)
    unless n.respond_to?(:to_int)
      raise TypeError, "no implicit conversion of #{n.class} into Integer"
    end
    converted = n.to_int
    unless converted.is_a?(Integer)
      raise TypeError, "can't convert #{n.class} to Integer"
    end
    converted
  end

  # An enumerable that answers `size` with an Integer knows its length without
  # iterating, which is what lets `each_slice` hand its enumerator a size.
  # `cycle`'s size: the receiver's times the count, none for a count of zero
  # or less, and endless without one. Measured.
  def __cycle_size__(count)
    known = __known_size__
    return nil if known.nil?
    return known == 0 ? 0 : Float::INFINITY if count.nil?
    count = __to_int__(count)
    count <= 0 ? 0 : known * count
  end

  def __known_size__
    return nil unless respond_to?(:size)
    total = size
    total.is_a?(Integer) ? total : nil
  end

  # `lazy` starts a chain that defers every link until something forces it.
  # The root passes the yielded values through untouched, so a multi-value
  # `each` still reaches the first link with its original arity.
  # Its size is the receiver's, asked when the lazy is, and whatever it is —
  # an endless Range's is `Float::INFINITY`.
  def lazy
    source = self
    size = -> { source.respond_to?(:size) ? source.size : nil }
    Enumerator::Lazy.__over__(self, :each, [], size, nil, nil)
  end

  # `chain` reads several enumerables end to end without copying any of them.
  def chain(*others)
    Enumerator::Chain.new(self, *others)
  end

  # --- mapping --------------------------------------------------------------

  def map
    return to_enum(:map) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(yield(*__item__)); nil }
    out
  end

  def collect
    return to_enum(:collect) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(yield(*__item__)); nil }
    out
  end

  def flat_map
    return to_enum(:flat_map) { __known_size__ } unless block_given?
    out = []
    each do |*__item__|
      value = yield(*__item__)
      # What converts with `to_ary` is spread like an Array; a `to_ary` that
      # answers nil leaves the object as it is.
      spread = value.is_a?(Array) ? value : (value.respond_to?(:to_ary) ? value.to_ary : nil)
      if spread.is_a?(Array)
        spread.each { |element| out.push(element) }
      else
        out.push(value)
      end
      nil
    end
    out
  end

  def collect_concat
    return to_enum(:collect_concat) { __known_size__ } unless block_given?
    out = []
    each do |*__item__|
      value = yield(*__item__)
      if value.is_a?(Array)
        value.each { |element| out.push(element) }
      else
        out.push(value)
      end
      nil
    end
    out
  end

  def filter_map
    return to_enum(:filter_map) { __known_size__ } unless block_given?
    out = []
    each do |*__item__|
      value = yield(*__item__)
      out.push(value) if value
      nil
    end
    out
  end

  # --- filtering ------------------------------------------------------------

  def select
    return to_enum(:select) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(__item__) if yield(__item__); nil }
    out
  end

  def filter
    return to_enum(:filter) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(__item__) if yield(__item__); nil }
    out
  end

  def find_all
    return to_enum(:find_all) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(__item__) if yield(__item__); nil }
    out
  end

  def reject
    return to_enum(:reject) { __known_size__ } unless block_given?
    out = []
    each { |*__item__| out.push(__item__) unless yield(__item__); nil }
    out
  end

  # `find(ifnone)` calls `ifnone` only when nothing matched, and does not check
  # up front that it is callable — so a non-callable raises NoMethodError at the
  # point it would have been called.
  def find(ifnone = nil)
    return to_enum(:find, ifnone) unless block_given?
    each { |*__item__| return __item__ if yield(__item__); nil }
    ifnone.nil? ? nil : ifnone.call
  end

  def detect(ifnone = nil)
    return to_enum(:detect, ifnone) unless block_given?
    each { |*__item__| return __item__ if yield(__item__); nil }
    ifnone.nil? ? nil : ifnone.call
  end

  def find_index(*wanted)
    if wanted.size > 1
      raise ArgumentError, "wrong number of arguments (given #{wanted.size}, expected 0..1)"
    end
    return to_enum(:find_index) if wanted.empty? && !block_given?
    i = 0
    if wanted.size == 1
      __warning__("given block not used") if block_given?
      target = wanted[0]
      each do |*__item__|
        return i if __item__.__equal__(target)
        i = i + 1
        nil
      end
    else
      each do |*__item__|
        return i if yield(*__item__)
        i = i + 1
        nil
      end
    end
    nil
  end

  # Without a block a Regexp pattern is matched as `match?` is, leaving `$~`
  # alone — CRuby's shortcut, which ruby/spec asserts.
  def grep(pattern)
    out = []
    quiet = !block_given? && Regexp.__quiet__?(pattern)
    each do |*__item__|
      next unless quiet ? __grep_match__(pattern, __item__) : pattern === __item__
      out.push(block_given? ? yield(__item__) : __item__)
      nil
    end
    out
  end

  def grep_v(pattern)
    out = []
    quiet = !block_given? && Regexp.__quiet__?(pattern)
    each do |*__item__|
      next if quiet ? __grep_match__(pattern, __item__) : pattern === __item__
      out.push(block_given? ? yield(__item__) : __item__)
      nil
    end
    out
  end

  def __grep_match__(regexp, item)
    text = regexp.__case_text__(item)
    !text.nil? && regexp.match?(text)
  end

  def compact
    out = []
    each { |*__item__| out.push(__item__) unless __item__.nil?; nil }
    out
  end

  # Keyed by a Hash, so `eql?`/`hash` decide sameness rather than `==`. The
  # difference is observable: `[1.0, 1].uniq` keeps both, because `1.0.eql?(1)`
  # is false while `1.0 == 1` is true.
  def uniq
    out = []
    seen = {}
    each do |*__item__|
      key = block_given? ? yield(*__item__) : __item__
      next if seen.key?(key)
      seen[key] = true
      out.push(__item__)
      nil
    end
    out
  end

  # --- predicates -----------------------------------------------------------

  def all?(*pattern)
    if pattern.size > 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0..1)"
    end
    if pattern.size == 1
      __warning__("given block not used") if block_given?
      matcher = pattern[0]
      each { |*__item__| return false unless matcher === __item__; nil }
    elsif block_given?
      each { |*__item__| return false unless yield(*__item__); nil }
    else
      each { |*__item__| return false unless __item__; nil }
    end
    true
  end

  def any?(*pattern)
    if pattern.size > 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0..1)"
    end
    if pattern.size == 1
      __warning__("given block not used") if block_given?
      matcher = pattern[0]
      each { |*__item__| return true if matcher === __item__; nil }
    elsif block_given?
      each { |*__item__| return true if yield(*__item__); nil }
    else
      each { |*__item__| return true if __item__; nil }
    end
    false
  end

  def none?(*pattern)
    if pattern.size > 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0..1)"
    end
    if pattern.size == 1
      __warning__("given block not used") if block_given?
      matcher = pattern[0]
      each { |*__item__| return false if matcher === __item__; nil }
    elsif block_given?
      each { |*__item__| return false if yield(*__item__); nil }
    else
      each { |*__item__| return false if __item__; nil }
    end
    true
  end

  def one?(*pattern)
    if pattern.size > 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0..1)"
    end
    seen = 0
    if pattern.size == 1
      __warning__("given block not used") if block_given?
      matcher = pattern[0]
      each { |*__item__| seen = seen + 1 if matcher === __item__; return false if seen > 1; nil }
    elsif block_given?
      each { |*__item__| seen = seen + 1 if yield(*__item__); return false if seen > 1; nil }
    else
      each { |*__item__| seen = seen + 1 if __item__; return false if seen > 1; nil }
    end
    seen == 1
  end

  # --- folding --------------------------------------------------------------

  # `inject` and `reduce`, a primitive for an Array and an operator's name, are
  # this for everything else: `inject { }`, `inject(init) { }`, `inject(:sym)`
  # and `inject(init, :sym)`. The symbol forms take no block.
  def __inject_slow__(*given)
    if block_given? && given.size < 2
      started = given.size == 1
      accumulator = given[0]
      each do |*__item__|
        if started
          accumulator = yield(accumulator, __item__)
        else
          accumulator = __item__
          started = true
        end
        nil
      end
      return accumulator
    end
    if given.size > 2 || given.empty?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected #{block_given? ? 0 : 1}..2)"
    end
    __warning__("given block not used", true) if block_given?
    operation = given[-1]
    unless Symbol === operation
      unless String === operation
        name = operation
        operation = Kernel.__check_funcall__(name, :to_str) { nil }
        raise TypeError, "#{name.inspect} is not a symbol nor a string" unless String === operation
      end
      given[-1] = operation.to_sym
      return __inject__(*given)
    end
    return __inject__(*given) if block_given?
    started = given.size == 2
    accumulator = given[0] if started
    each do |*__item__|
      if started
        accumulator = accumulator.__public_send__(operation, __item__)
      else
        accumulator = __item__
        started = true
      end
      nil
    end
    accumulator
  end

  # CRuby's `enum_sum`, which adds numbers as `Array#sum` does: `__sum_add__`
  # and its state are described there. Unlike that one it starts from an
  # initial Float, and goes back to adding numbers when something else's `+`
  # answers one.
  #
  # A Range of Integers is not walked: CRuby's `int_range_sum` computes the
  # answer from the ends, and not even a subclass's own `each` is asked.
  def sum(initial = 0)
    unless block_given?
      if Range === self && Integer === initial
        from, to, exclude = __values__
        if Integer === from && Integer === to
          to = to - 1 if exclude
          return to < from ? initial : initial + (to - from + 1) * (to + from) / 2
        end
      end
    end
    total = initial
    state = Float === initial ? [initial, 0.0, nil, nil] : Array.__sum_state__(initial)
    # The Rationals' total while one follows another, which is `state`'s own.
    held = nil
    each do |*__item__|
      __item__ = yield(__item__) if block_given?
      if held
        if Rational === __item__
          held = held + __item__
          next
        end
        state[3] = held
        held = nil
      end
      next if state && state.__sum_add__(__item__)
      if state && !state[1] && Rational === __item__
        held = state[3] ? state[3] + __item__ : __item__
      elsif !state || !state.__sum_other__(__item__)
        total = (state ? state.__sum_left__ : total).__send__(:+, __item__)
        state = Array.__sum_state__(total)
      end
      nil
    end
    state[3] = held if held
    state ? state.__sum_total__ : total
  end

  # --- grouping -------------------------------------------------------------

  def group_by
    return to_enum(:group_by) { __known_size__ } unless block_given?
    out = {}
    each do |*__item__|
      key = yield(__item__)
      bucket = out[key]
      if bucket
        bucket.push(__item__)
      else
        out[key] = [__item__]
      end
      nil
    end
    out
  end

  def partition
    return to_enum(:partition) { __known_size__ } unless block_given?
    yes = []
    no = []
    each do |*__item__|
      if yield(__item__)
        yes.push(__item__)
      else
        no.push(__item__)
      end
      nil
    end
    [yes, no]
  end

  # `tally(hash)` counts into the hash it was given and returns that same hash,
  # so an existing count is added to rather than replaced.
  def tally(*given)
    if given.size > 1
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0..1)"
    end
    out = {}
    if given.size == 1
      out = given[0]
      unless out.is_a?(Hash)
        unless out.respond_to?(:to_hash)
          raise TypeError, "no implicit conversion of #{out.class} into Hash"
        end
        out = out.to_hash
      end
    end
    each do |*__item__|
      # `fetch`, not `[]`: the hash's default value or proc is not a count,
      # measured — `tally(Hash.new(100))` starts every key at 1.
      out[__item__] = out.fetch(__item__, 0) + 1
      nil
    end
    out
  end

  def to_h(*args)
    out = {}
    each(*args) do |*__item__|
      pair = block_given? ? yield(*__item__) : __item__
      unless pair.is_a?(Array)
        raise TypeError, "wrong element type #{pair.class} (expected array)"
      end
      unless pair.size == 2
        raise ArgumentError, "element has wrong array length (expected 2, was #{pair.size})"
      end
      out[pair[0]] = pair[1]
    end
    out
  end

  # --- ordering -------------------------------------------------------------

  # Merge sort: O(n log n) with no quadratic worst case, and short enough to
  # read. Ruby's own sort is an unstable quicksort, so a program may not rely on
  # order among equal elements either way.
  #
  # ponytail: a Ruby-level merge sort allocates one array per merge. If sorting
  # shows up in a benchmark, the upgrade path is a primitive on the Array
  # storage, not a cleverer algorithm here.
  def sort(&block)
    list = to_a
    if block.nil?
      # All numbers, all plain Strings, all Symbols, or Arrays of those: a
      # primitive sorts them.
      plain = list.__sort_plain__
      return plain unless plain.nil?
    end
    # A new Array even with nothing to order: `to_a` is the receiver itself,
    # and `sort!` refills the receiver from what this returns.
    return list.dup if list.size <= 1
    __merge_sort__(list, block)
  end

  def sort_by
    return to_enum(:sort_by) { __known_size__ } unless block_given?
    keys = []
    items = []
    each { |*__item__| keys.push(yield(__item__)); items.push(__item__); nil }
    __sort_keyed__(keys, items)
  end

  # The items in the order of their keys, which are two Arrays side by side.
  def __sort_keyed__(keys, items)
    # Keys a primitive can sort: it orders the items by them.
    plain = items.__sort_plain__(keys)
    return plain unless plain.nil?
    __merge_keyed__(keys, items)
  end

  def __merge_keyed__(keys, items)
    keyed = []
    index = 0
    while index < items.size
      keyed.push([keys[index], items[index]])
      index = index + 1
    end
    # The keys are what is compared, and what a failure names.
    sorted = __merge_sort__(keyed, proc { |x, y| (x[0] <=> y[0]) || __sort_failed__(x[0], y[0]) })
    out = []
    sorted.each { |pair| out.push(pair[1]) }
    out
  end

  # `rb_cmpint`: the sign of what a `<=>` answered, which for anything but an
  # Integer is asked `> 0` and then `< 0`. An answer of nil is the two not
  # comparing.
  def __compared__(cmp, a, b)
    return cmp if Integer === cmp
    __sort_failed__(a, b) if nil.equal?(cmp)
    cmp > 0 ? 1 : (cmp < 0 ? -1 : 0)
  end

  # `rb_cmperr`, which is Comparable's: any Integer has it.
  def __sort_failed__(a, b)
    0.__cmp_failed__(b, a)
  end

  def __merge_sort__(list, comparator)
    size = list.size
    return list if size <= 1
    middle = size / 2
    size = size - middle
    left = __merge_sort__(list.__take__(0, middle), comparator)
    right = __merge_sort__(list.__take__(middle, size), comparator)
    out = []
    i = 0
    j = 0
    a = left[0]
    b = right[0]
    while true
      cmp = comparator.nil? ? (a <=> b) : comparator.call(a, b)
      cmp = __compared__(cmp, a, b) unless Integer === cmp
      if cmp <= 0
        out.push(a)
        i = i + 1
        break if i == middle
        a = left[i]
      else
        out.push(b)
        j = j + 1
        break if j == size
        b = right[j]
      end
    end
    while i < middle
      out.push(left[i])
      i = i + 1
    end
    while j < size
      out.push(right[j])
      j = j + 1
    end
    out
  end

  def min(*count, &block)
    __extreme__(count, block, -1)
  end

  def max(*count, &block)
    __extreme__(count, block, 1)
  end

  # `min` and `max` differ only in the sign they keep.
  def __extreme__(count, block, want)
    __extreme_arity__(count)
    unless nil.equal?(count[0])
      return __extremes__(__extreme_count__(count[0], 1), want, block, nil, :each)
    end
    best = nil
    seen = false
    each do |*__item__|
      if !seen
        best = __item__
        seen = true
        next
      end
      cmp = block.nil? ? (__item__ <=> best) : block.call(__item__, best)
      cmp = __compared__(cmp, __item__, best) unless Integer === cmp
      best = __item__ if want > 0 ? cmp > 0 : cmp < 0
      nil
    end
    best
  end

  def min_by(*count, &block)
    __extreme_by__(:min_by, count, -1, &block)
  end

  def max_by(*count, &block)
    __extreme_by__(:max_by, count, 1, &block)
  end

  # One walk, holding the best item so far and its key. The new key is asked
  # `<=>` the held one, and a tie keeps the one held.
  def __extreme_by__(name, count, want, &block)
    __extreme_arity__(count)
    return to_enum(name, *count) { __known_size__ } if block.nil?
    unless nil.equal?(count[0])
      return __extremes__(__extreme_count__(count[0], 2), want, nil, block, :each)
    end
    best = best_key = nil
    seen = false
    each do |*__item__|
      key = yield(__item__)
      if seen
        cmp = key <=> best_key
        cmp = __compared__(cmp, key, best_key) unless Integer === cmp
        next unless want > 0 ? cmp > 0 : cmp < 0
      else
        seen = true
      end
      best_key = key
      best = __item__
      nil
    end
    best
  end

  def __extreme_arity__(count)
    return if count.size <= 1
    raise ArgumentError, "wrong number of arguments (given #{count.size}, expected 0..1)"
  end

  # How many to keep, refused as `rb_nmin_run` refuses it: it makes room for
  # four times as many, of `width` values each.
  def __extreme_count__(count, width)
    count = Array.__long__(count)
    raise ArgumentError, "negative size (#{count})" if count < 0
    if count > 288230376151711743 / width
      raise ArgumentError, count > 2305843009213693951 / width ? "too big size" : "array size too big"
    end
    count
  end

  # CRuby's `rb_nmin_run`: the `count` least, in order, or the greatest when
  # `want` is 1, in one walk by the method `walk`. `order` is a block that
  # compares two items, `by` one that gives an item's key.
  #
  # Only what can still be in the answer is held. Each time there is four times
  # `count` of it, `__keep_extremes__` drops all but `count`, and answers a key
  # that a later one has to beat. Which of two equal keys is kept, and in which
  # order, is up to the order of the comparisons, so that is CRuby's too.
  def __extremes__(count, want, order, by, walk)
    return [] if count == 0
    keys = []
    items = by.nil? ? keys : []
    room = count * 4
    limited = false
    limit = nil
    __send__(walk) do |*__item__|
      key = by.nil? ? __item__ : by.call(__item__)
      if limited
        cmp = order.nil? ? (key <=> limit) : order.call(key, limit)
        cmp = __compared__(cmp, key, limit) unless Integer === cmp
        next unless want > 0 ? cmp > 0 : cmp < 0
      end
      keys.push(key)
      items.push(__item__) unless by.nil?
      if keys.size == room
        limit = __keep_extremes__(keys, items, count, want, order)
        limited = true
      end
      nil
    end
    __sort_extremes__(keys, items, count, want, order)
  end

  # The answer, from all that is still held.
  def __sort_extremes__(keys, items, count, want, order)
    __keep_extremes__(keys, items, count, want, order) if keys.size > count
    if !items.equal?(keys)
      sorted = __sort_keyed__(keys, items)
    elsif order.nil?
      sorted = keys.__sort__
    else
      sorted = __merge_sort__(keys, order)
    end
    want > 0 ? sorted.__reverse__ : sorted
  end

  # `nmin_filter`: a quickselect that leaves the `count` best of `keys`, and
  # the `items` beside them, in no order. Answers the last pivot. `items` is
  # `keys` itself when an item is its own key.
  def __keep_extremes__(keys, items, count, want, order)
    keyed = !items.equal?(keys)
    left = 0
    right = keys.size - 1
    while true
      middle = left + (right - left) / 2
      __swap__(keys, middle, right)
      __swap__(items, middle, right) if keyed
      pivot = keys[right]
      # Keys equal to the pivot are gathered at the right end: after `last`.
      last = right - 1
      store = i = left
      while i <= last
        key = keys[i]
        cmp = order.nil? ? (key <=> pivot) : order.call(key, pivot)
        cmp = __compared__(cmp, key, pivot) unless Integer === cmp
        if cmp == 0
          keys[i] = keys[last]
          keys[last] = key
          __swap__(items, i, last) if keyed
          last = last - 1
          next
        end
        if want > 0 ? cmp > 0 : cmp < 0
          if i != store
            keys[i] = keys[store]
            keys[store] = key
            __swap__(items, i, store) if keyed
          end
          store = store + 1
        end
        i = i + 1
      end
      # And then moved to where the pivot belongs.
      i = right
      j = store
      while i > j && i > last
        __swap__(keys, j, i)
        __swap__(items, j, i) if keyed
        i = i - 1
        j = j + 1
      end
      past = store + right - last
      break if store <= count && count <= past
      if count < store
        right = store - 1
      else
        left = past
      end
    end
    limit = keys[store]
    extra = keys.size - count
    keys.pop(extra)
    items.pop(extra) if keyed
    limit
  end

  def __swap__(list, i, j)
    item = list[i]
    list[i] = list[j]
    list[j] = item
  end

  def minmax(&block)
    return __minmax__(nil, block) unless block.nil?
    items = []
    each { |*__item__| items.push(__item__); nil }
    [items.min, items.max]
  end

  def minmax_by(&block)
    return to_enum(:minmax_by) { __known_size__ } if block.nil?
    __minmax__(block, nil)
  end

  # CRuby's `minmax_i`: the items are taken two at a time and compared with
  # each other first, so that only the lesser is compared with the least so far
  # and only the greater with the greatest. `order` and `by` are as in
  # `__extremes__`.
  def __minmax__(by, order)
    min = min_key = max = max_key = nil
    first = first_key = nil
    seen = paired = false
    update = proc do |low_key, low, high_key, high|
      if seen
        cmp = order.nil? ? (low_key <=> min_key) : order.call(low_key, min_key)
        cmp = __compared__(cmp, low_key, min_key) unless Integer === cmp
        if cmp < 0
          min_key = low_key
          min = low
        end
        cmp = order.nil? ? (high_key <=> max_key) : order.call(high_key, max_key)
        cmp = __compared__(cmp, high_key, max_key) unless Integer === cmp
        if cmp > 0
          max_key = high_key
          max = high
        end
      else
        seen = true
        min_key = low_key
        min = low
        max_key = high_key
        max = high
      end
    end
    each do |*__item__|
      key = by.nil? ? __item__ : by.call(__item__)
      unless paired
        paired = true
        first_key = key
        first = __item__
        next
      end
      paired = false
      cmp = order.nil? ? (first_key <=> key) : order.call(first_key, key)
      cmp = __compared__(cmp, first_key, key) unless Integer === cmp
      if cmp < 0
        update.call(first_key, first, key, __item__)
      elsif cmp > 0
        update.call(key, __item__, first_key, first)
      else
        update.call(first_key, first, first_key, first)
      end
      nil
    end
    update.call(first_key, first, first_key, first) if paired
    [min, max]
  end

  # --- slicing --------------------------------------------------------------

  def take(n)
    n = __to_int__(n)
    raise ArgumentError, "attempt to take negative size" if n < 0
    out = []
    return out if n == 0
    each do |*__item__|
      out.push(__item__)
      return out if out.size >= n
      nil
    end
    out
  end

  def take_while
    return to_enum(:take_while) unless block_given?
    out = []
    each do |*__item__|
      return out unless yield(*__item__)
      out.push(__item__)
      nil
    end
    out
  end

  def drop(n)
    n = __to_int__(n)
    raise ArgumentError, "attempt to drop negative size" if n < 0
    out = []
    i = 0
    each do |*__item__|
      out.push(__item__) if i >= n
      i = i + 1
      nil
    end
    out
  end

  def drop_while
    return to_enum(:drop_while) unless block_given?
    out = []
    dropping = true
    each do |*__item__|
      dropping = false if dropping && !yield(__item__)
      out.push(__item__) unless dropping
      nil
    end
    out
  end

  def each_slice(n)
    n = __to_int__(n)
    raise ArgumentError, "invalid slice size" if n <= 0
    unless block_given?
      total = __known_size__
      slices = total.nil? ? nil : (total + n - 1) / n
      return Enumerator.__for__(self, :each_slice, [n], slices)
    end
    slice = []
    each do |*__item__|
      slice.push(__item__)
      if slice.size == n
        answer = yield(slice)
        slice = []
        answer
      end
    end
    yield slice unless slice.empty?
    self
  end

  def each_cons(n)
    n = __to_int__(n)
    raise ArgumentError, "invalid size" if n <= 0
    unless block_given?
      total = __known_size__
      windows = nil
      unless total.nil?
        windows = total - n + 1
        windows = 0 if windows < 0
      end
      return Enumerator.__for__(self, :each_cons, [n], windows)
    end
    window = []
    each do |*__item__|
      window.push(__item__)
      window.shift if window.size > n
      yield window.dup if window.size == n
    end
    self
  end

  def each_with_index(*args)
    return to_enum(:each_with_index, *args) { __known_size__ } unless block_given?
    i = 0
    each(*args) do |*__item__|
      answer = yield(__item__, i)
      i = i + 1
      answer
    end
    self
  end

  def each_with_object(memo)
    return to_enum(:each_with_object, memo) { __known_size__ } unless block_given?
    each { |*__item__| yield __item__, memo }
    memo
  end

  def each_entry(*args)
    return to_enum(:each_entry, *args) { __known_size__ } unless block_given?
    each(*args) { |*__item__| yield __item__; nil }
    self
  end

  def reverse_each(*args)
    unless block_given?
      return Enumerator.__for__(self, :reverse_each, args, __known_size__)
    end
    to_a(*args).reverse.each { |item| yield item }
    self
  end

  # `cycle` with no count repeats forever, which is a legal thing to ask for:
  # the block is expected to break out.
  def cycle(count = nil)
    return to_enum(:cycle, count) { __cycle_size__(count) } unless block_given?
    unless count.nil?
      count = __to_int__(count)
      return nil if count <= 0
    end
    # The first pass drives `each` directly and fills the cache as it goes, so a
    # block that breaks part way through leaves the rest of the enumerable
    # un-iterated. Building the cache with `to_a` first would yield to `each`
    # for every element before the block saw any of them, which the spec
    # measures by counting yields.
    cached = []
    each do |*__item__|
      cached.push(__item__)
      yield __item__
      nil
    end
    return nil if cached.empty?
    if count.nil?
      while true
        cached.each { |item| yield item }
      end
    else
      i = 1
      while i < count
        cached.each { |item| yield item }
        i = i + 1
      end
    end
    nil
  end

  # Arrays, and what converts to one, are indexed; anything else is read with
  # `next`, so an endless argument is fine, and a finished one answers nil.
  def zip(*others)
    lists = others.map { |other| Array.try_convert(other) }
    unless lists.all?
      lists = others.map do |other|
        unless other.respond_to?(:each)
          raise TypeError, "wrong argument type #{other.class} (must respond to :each)"
        end
        other.to_enum(:each)
      end
    end
    out = []
    i = 0
    each do |*__item__|
      row = [__item__]
      lists.each do |list|
        if list.is_a?(Array)
          row.push(list[i])
        else
          begin
            row.push(list.next)
          rescue StopIteration
            row.push(nil)
          end
        end
      end
      if block_given?
        yield row
      else
        out.push(row)
      end
      i = i + 1
      nil
    end
    block_given? ? nil : out
  end

  # --- run-splitting --------------------------------------------------------
  #
  # All five return an Enumerator, not an Array, so `size` answers nil and the
  # run is recomputed on each `each`. Measured on ruby 4.0.6; returning an Array
  # is invisible to `.to_a` and wrong for everything else.

  def chunk_while(*given)
    unless given.empty?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0)"
    end
    unless block_given?
      raise ArgumentError, "tried to create Proc object without a block"
    end
    Enumerator.new do |collector|
      run = []
      previous = nil
      each do |*__item__|
        if run.empty?
          run = [__item__]
        elsif yield(previous, __item__)
          run.push(__item__)
        else
          collector << run
          run = [__item__]
        end
        previous = __item__
        nil
      end
      collector << run unless run.empty?
    end
  end

  def slice_when(*given)
    unless given.empty?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0)"
    end
    unless block_given?
      raise ArgumentError, "tried to create Proc object without a block"
    end
    Enumerator.new do |collector|
      run = []
      previous = nil
      each do |*__item__|
        if run.empty?
          run = [__item__]
        elsif yield(previous, __item__)
          collector << run
          run = [__item__]
        else
          run.push(__item__)
        end
        previous = __item__
        nil
      end
      collector << run unless run.empty?
    end
  end

  # Three reserved keys, measured: `nil` and `:_separator` drop the element and
  # break the run, `:_alone` puts every element in a chunk of its own, and any
  # other symbol beginning with an underscore is an error rather than a key.
  def chunk(*given)
    unless given.empty?
      raise ArgumentError, "wrong number of arguments (given #{given.size}, expected 0)"
    end
    return to_enum(:chunk) { respond_to?(:size) ? size : nil } unless block_given?
    Enumerator.new do |collector|
      run = nil
      key = nil
      each do |*__item__|
        this_key = yield(__item__)
        __check_chunk_key__(this_key)
        if this_key.nil? || this_key == :_separator
          collector << [key, run] unless run.nil?
          run = nil
          key = nil
        elsif this_key == :_alone
          collector << [key, run] unless run.nil?
          collector << [:_alone, [__item__]]
          run = nil
          key = nil
        elsif run.nil?
          key = this_key
          run = [__item__]
        elsif this_key == key
          run.push(__item__)
        else
          collector << [key, run]
          key = this_key
          run = [__item__]
        end
        nil
      end
      collector << [key, run] unless run.nil?
    end
  end

  def __check_chunk_key__(key)
    return unless key.is_a?(Symbol)
    return if key == :_alone || key == :_separator
    name = key.to_s
    return unless name.start_with?("_")
    raise RuntimeError, "symbols beginning with an underscore are reserved"
  end

  def slice_before(*pattern)
    if block_given?
      unless pattern.empty?
        raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 0)"
      end
    elsif pattern.size != 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 1)"
    end
    matcher = pattern.empty? ? nil : pattern[0]
    Enumerator.new do |collector|
      run = []
      quiet = Regexp.__quiet__?(matcher)
      each do |*__item__|
        starts =
          if pattern.empty?
            yield(__item__)
          else
            quiet ? __grep_match__(matcher, __item__) : matcher === __item__
          end
        if starts && !run.empty?
          collector << run
          run = []
        end
        run.push(__item__)
        nil
      end
      collector << run unless run.empty?
    end
  end

  def slice_after(*pattern)
    if block_given?
      raise ArgumentError, "both pattern and block are given" unless pattern.empty?
    elsif pattern.size != 1
      raise ArgumentError, "wrong number of arguments (given #{pattern.size}, expected 1)"
    end
    matcher = pattern.empty? ? nil : pattern[0]
    Enumerator.new do |collector|
      run = []
      quiet = Regexp.__quiet__?(matcher)
      each do |*__item__|
        run.push(__item__)
        ends =
          if pattern.empty?
            yield(__item__)
          else
            quiet ? __grep_match__(matcher, __item__) : matcher === __item__
          end
        if ends
          collector << run
          run = []
        end
        nil
      end
      collector << run unless run.empty?
    end
  end
end
