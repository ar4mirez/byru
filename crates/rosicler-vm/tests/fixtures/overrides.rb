# Which overridable methods a core method calls, for `tests/overrides.txt`.
#
# Loaded by both sides: `scripts/overrides-oracle.rb` on CRuby, which writes the
# table, and `tests/overrides.rs` on Rosicler, which is held to it.
#
# `r` is a subclass of the section's class that overrides every method below,
# writes its name down and calls `super`. `rs`, `rh` and `ra` make another such
# String, Hash or Array. `s`, `h` and `a` make one that writes `a.` for an
# argument, a key or a value, where `r.` is the receiver.
#
# The `Forwarding` section has no `r`. Its arguments answer what they lack through
# `method_missing`: `f` makes one that is only a BasicObject, and `d` an Object
# that says it is what it holds. They write `f.` and `d.`.
module Overrides
  SHARED = %i[
    ! != == === =~ <=> eql? equal? hash dup clone freeze frozen? nil? is_a? kind_of?
    instance_of? class respond_to? to_s inspect to_enum enum_for itself then tap method
    instance_variables instance_variable_get instance_variable_set
  ]
  PRIVATE = %i[
    initialize initialize_copy initialize_dup initialize_clone respond_to_missing?
    method_missing
  ]
  NAMES = {
    String => %i[
      % * + +@ -@ < << <= <=> == === =~ > >= [] []= append_as_bytes ascii_only? b
      between? byteindex byterindex bytes bytesize byteslice bytesplice capitalize
      capitalize! casecmp casecmp? center chars chomp chomp! chop chop! chr clamp clear
      codepoints concat count crypt dedup delete delete! delete_prefix delete_prefix!
      delete_suffix delete_suffix! downcase downcase! dump dup each_byte each_char
      each_codepoint each_grapheme_cluster each_line empty? encode encode! encoding
      end_with? eql? force_encoding freeze getbyte grapheme_clusters gsub gsub! hash hex
      include? index insert inspect intern length lines ljust lstrip lstrip! match
      match? next next! oct ord partition prepend replace reverse reverse! rindex rjust
      rpartition rstrip rstrip! scan scrub scrub! setbyte size slice slice! split
      squeeze squeeze! start_with? strip strip! sub sub! succ succ! sum swapcase
      swapcase! to_c to_f to_i to_r to_s to_str to_sym tr tr! tr_s tr_s! undump
      unicode_normalize unicode_normalize! unicode_normalized? unpack unpack1 upcase
      upcase! upto valid_encoding?
    ],
    Hash => %i[
      < <= == > >= [] []= all? any? assoc chain chunk chunk_while clear collect
      collect_concat compact compact! compare_by_identity compare_by_identity? count
      cycle deconstruct_keys default default= default_proc default_proc= delete
      delete_if detect dig drop drop_while each each_cons each_entry each_key each_pair
      each_slice each_value each_with_index each_with_object empty? entries eql? except
      fetch fetch_values filter filter! filter_map find find_all find_index first
      flat_map flatten freeze grep grep_v group_by has_key? has_value? hash include?
      inject inspect invert keep_if key key? keys lazy length map max max_by member?
      merge merge! min min_by minmax minmax_by none? one? partition rassoc reduce rehash
      reject reject! replace reverse_each select select! shift size slice slice_after
      slice_before slice_when sort sort_by store sum take take_while tally to_a to_h
      to_hash to_proc to_s to_set transform_keys transform_keys! transform_values
      transform_values! uniq update value? values values_at zip
    ],
    Array => %i[
      & * + - << <=> == [] []= all? any? append assoc at bsearch bsearch_index chain
      chunk chunk_while clear collect collect! collect_concat combination compact
      compact! concat count cycle deconstruct delete delete_at delete_if detect
      difference dig drop drop_while each each_cons each_entry each_index each_slice
      each_with_index each_with_object empty? entries eql? fetch fetch_values fill
      filter filter! filter_map find find_all find_index first flat_map flatten flatten!
      freeze grep grep_v group_by hash include? index inject insert inspect intersect?
      intersection join keep_if last lazy length map map! max max_by member? min min_by
      minmax minmax_by none? one? pack partition permutation pop prepend product push
      rassoc reduce reject reject! repeated_combination repeated_permutation replace
      reverse reverse! reverse_each rfind rindex rotate rotate! sample select select!
      shift shuffle shuffle! size slice slice! slice_after slice_before slice_when sort
      sort! sort_by sort_by! sum take take_while tally to_a to_ary to_h to_s to_set
      transpose union uniq uniq! unshift values_at zip |
    ],
  }

  # What stops a method that reaches itself through an override: without it the
  # recursion has no end and takes the machine's memory.
  LIMIT = 1000

  @on = false
  @calls = []

  def self.note(name)
    return unless @on
    @calls << name
    return if @calls.size <= LIMIT
    @on = false
    raise "more than #{LIMIT} calls"
  end

  # Building the operands is not what a row measures.
  def self.quiet
    was = @on
    @on = false
    yield
  ensure
    @on = was
  end

  def self.recorder(base, tag)
    klass = Class.new(base)
    (NAMES[base] | SHARED | PRIVATE).each do |name|
      next unless base.method_defined?(name) || base.private_method_defined?(name)
      klass.class_eval "def #{name}(...); Overrides.note('#{tag}.#{name}'); super; end"
      klass.send(:private, name) if PRIVATE.include?(name)
    end
    klass
  end

  # Its class is never the class of what it holds, and only a test that asks the
  # object itself can take it for one.
  class Forwarder < BasicObject
    def initialize(held) = @held = held
    def ==(other) = (::Overrides.note("f.=="); @held == other)

    def respond_to?(name, all = false)
      ::Overrides.note("f.respond_to?")
      @held.respond_to?(name, all)
    end

    def method_missing(name, ...)
      ::Overrides.note("f.#{name}")
      @held.__send__(name, ...)
    end
  end

  class Disguised
    def initialize(held) = @held = held
    def respond_to_missing?(name, all) = @held.respond_to?(name, all)

    %i[is_a? kind_of? instance_of? class nil? == === != eql? <=> to_s].each do |name|
      define_method(name) do |*args|
        Overrides.note("d.#{name}")
        @held.__send__(name, *args)
      end
    end

    def method_missing(name, ...)
      Overrides.note("d.#{name}")
      @held.__send__(name, ...)
    end
  end

  # `calls | result`: each method called, once, in the order first reached.
  def self.measure(section, source)
    r = {"String" => :rs, "Hash" => :rh, "Array" => :ra, "Forwarding" => :itself}
        .fetch(section).then { send(_1) }
    @calls = []
    result = begin
      code = eval("proc { #{source} }", binding, "row", 1)
      @on = true
      value = code.call
      @on = false
      name = Kernel.instance_method(:class).bind_call(value).name
      "#{name} #{value.inspect}"
    rescue Exception => e
      @on = false
      "!#{e.class} #{e.message}"
    ensure
      @on = false
    end
    calls = @calls.uniq.join(" ")
    "#{calls} | #{result.gsub(/0x\h+/, "0xXX")}".strip
  end

  # Each row of `table` with its line number, its section and what it records.
  def self.each_row(table)
    section = nil
    table.each_line(chomp: true).with_index(1) do |line, number|
      next if line.empty? || line.start_with?("#")
      next section = line.delete_prefix("== ") if line.start_with?("== ")
      source, want = line.split("  #=> ", 2)
      yield number, section, source, want
    end
  end

  # The rows that do not measure as they are recorded, in words.
  def self.disagreements(table, engine)
    wrong = []
    each_row(table) do |number, section, source, want|
      got = measure(section, source)
      next if got == want
      wrong << "overrides.txt:#{number}: #{source}\n  table:  #{want}\n  #{engine}: #{got}"
    end
    wrong
  end
end

RS, RH, RA = [String, Hash, Array].map { Overrides.recorder(_1, "r") }
AS, AH, AA = [String, Hash, Array].map { Overrides.recorder(_1, "a") }
def rs(value = "hello world") = Overrides.quiet { RS.new(value) }
def rh(value = {b: 1, a: 2, c: 3}) = Overrides.quiet { RH[value] }
def ra(value = [3, 1, 2, 1]) = Overrides.quiet { RA[*value] }
def s(value) = Overrides.quiet { AS.new(value) }
def h(value) = Overrides.quiet { AH[value] }
def a(*values) = Overrides.quiet { AA[*values] }
def f(value) = Overrides::Forwarder.new(value)
def d(value) = Overrides::Disguised.new(value)

# A number of a program's own, and something that only compares.
class Num < Numeric
  def initialize(held = 5) = @held = held
  attr_reader :held
  def <=>(other) = Num === other ? held <=> other.held : nil
  def coerce(other) = [Num.new(other), self]
  def +(other) = Num.new(held + other.held)
  def -(other) = [:minus, other.class]
  def inspect = "Num"
end

class Cmp
  include Comparable
  def initialize(held = 5) = @held = held
  def <=>(other) = Integer === other ? @held <=> other : 0
  def inspect = "Cmp"
end
