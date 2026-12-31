#!/usr/bin/env ruby
# frozen_string_literal: true

# The oracle behind `crates/byru-vm/tests/overrides.txt`.
#
# A subclass of String, Hash or Array may override any method, and which of them
# a core method then calls is behaviour: CRuby's `Hash#merge` calls none of the
# receiver's, `Hash#[]` calls `default` on a miss, and `Hash#map` calls `each`. A
# method here that calls one more recurses without end in a subclass that defines
# the one through the other; one that calls one fewer ignores the override. No
# reference page says which are called, so each row is CRuby's answer, measured.
#
# What a core method asks of an argument that forwards its methods to another
# object is the same question from the other side: CRuby's C reads the argument's
# class and calls none of its methods to do it. Those rows are `== Forwarding`.
#
#   ruby scripts/overrides-oracle.rb --check      # CI: agree, or fail
#   ruby scripts/overrides-oracle.rb --generate   # rewrite the `#=>` results
#
# To add a row, write its snippet under the section of its class, `== Hash`, and
# generate. `crates/byru-vm/tests/fixtures/overrides.rb` says what a snippet
# may use and does the measuring, on both engines.
#
# CRuby seeds its hashes at random and asks `eql?` of two unequal keys only when
# a byte of theirs collides. A row that puts an `s`, `h` or `a` key beside a
# different one, and has no equal pair to call it anyway, fails now and then.

require_relative "../crates/byru-vm/tests/fixtures/overrides"

TABLE = File.expand_path("../crates/byru-vm/tests/overrides.txt", __dir__)

mode = ARGV[0] || "--check"
abort "usage: #{$0} [--check|--generate]" unless %w[--check --generate].include?(mode)

table = File.read(TABLE)
if mode == "--generate"
  lines = table.lines
  Overrides.each_row(table) do |number, section, source, _|
    lines[number - 1] = "#{source}  #=> #{Overrides.measure(section, source)}\n"
  end
  File.write(TABLE, lines.join)
  puts "#{TABLE}: regenerated"
  exit 0
end

wrong = Overrides.disagreements(table, "ruby")
abort "#{wrong.join("\n")}\n#{wrong.size} row(s) disagree with ruby #{RUBY_VERSION}" unless wrong.empty?
puts "#{TABLE}: agrees with ruby #{RUBY_VERSION}"
