# A multiple assignment and a bracketed parameter read an Array itself: no
# method of Array is called, whatever a program has redefined (#131).

$hit = {}

class Array
  %i[[] at length first last push << dig slice to_a to_ary each].each do |name|
    old = instance_method(name)
    alias_method :"plain_#{name}", name
    class_eval <<~RUBY
      def #{name}(...)
        $hit[:"#{name}"] = true if $on
        send(:"plain_#{name}", ...)
      end
    RUBY
  end

  # With no `...`, which takes the size of an Array to forward.
  alias_method :plain_size, :size
  def size
    $hit[:size] = true if $on
    plain_size
  end
end

def bracketed((a, *b), c) = $seen = b

list = [1, 2, 3, 4, 5]
pair = [1, [2, 3]]
$on = true
a, b = list
c, *d, e = list
f, (g, h) = pair
@i, $j = pair
bracketed(list, 1)
$on = false

p [a, b, c, d, e, f, g, h, @i, $j, $seen]
p $hit.keys
