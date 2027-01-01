# inject walks an Array by a program's own Array#each, and sum does not.
got = [[1, 2, 3].inject(:+)]
class Array
  alias each_as_it_was each
  def each
    yield 9
    yield 8
  end
end
got << [1, 2, 3].inject(:+) << [1, 2, 3].reduce(1, :+) << [1, 2, 3].sum << [1, 2, 3].inject { |a, b| a * b }
class Array
  alias each each_as_it_was
end
got << [1, 2, 3].inject(:+) << [1, 2, 3].sum
p got
