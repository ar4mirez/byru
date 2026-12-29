# A method that calls itself between its match and its reading of it (#130).
class S
  def go(syms)
    s, *rest = syms
    return p(:run) unless s
    send(s) { go(rest) }
  end
  def method_missing(sym, *)
    case sym.to_s
    when /^wrap_(.*)/
      p "wrap_#{$1}"; yield; p "unwrap_#{$1}"
    when /^double_(.*)/
      p "first_#{$1}"; yield; p "second_#{$1}"; yield; p "third_#{$1}"
    else super
    end
  end
  def respond_to_missing?(s, p = false) = true
end
S.new.go(%i[wrap_outer double_trouble wrap_inner])
def m(n)
  /(\d+)/ =~ "a#{n}"
  yield if block_given?
  p $1
end
m(1) { m(2) { m(3) } }
def r(n) = (("x#{n}" =~ /(\d)/); r(n - 1) if n > 0; p $1)
r(2)
"q9" =~ /(\d)/
pr = proc { "z8" =~ /(\d)/; p $1 }
pr.call
p $1
def yy = yield
"q7" =~ /(\d)/
yy { p $1; "w6" =~ /(\d)/ }
p $1
