# The main thread loops in a method whose locals have taken the stack past the
# limit on its values, when the signal comes. `$late` ends the loop if no
# handler ever runs.
$got = 0
$deep = $late = false
trap(:USR1) { [1].each { |n| $got += n } }

def down(n) = n == 0 ? 0 : down(n - 1)

locals = (0..104).map { |n| "v#{n} = " }.join
eval <<~RUBY
  def f(n)
    #{locals}nil
    return f(n - 1) if n > 0
    $deep = true
    while $got == 0 && !$late; end
    :back
  end
RUBY

# A stack that has been this deep counts no values until it is again.
down(90_000)
sender = Thread.new do
  sleep 0.001 until $deep
  Process.kill(:USR1, Process.pid)
  500.times { $got == 0 ? sleep(0.01) : break }
  $late = true
end
p f(20_000), $got
sender.join
