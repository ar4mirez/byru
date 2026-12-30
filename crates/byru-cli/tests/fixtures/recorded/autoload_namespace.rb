# Threads that read through a namespace Zeitwerk makes of a directory, which
# loads no file, while the first one is still making it.
$:.unshift(File.expand_path("../zeitwerk/app/lib", __dir__))
require "tmpdir"
require "timeout"
require "zeitwerk"
Thread.report_on_exception = false
def answer = (begin; yield; rescue Exception => e; "#{e.class}: #{e.message.lines.first&.chomp}"; end)
Dir.mktmpdir do |dir|
  dir = File.realpath(dir)
  %w[one two three].each do |name|
    Dir.mkdir("#{dir}/#{name}"); Dir.mkdir("#{dir}/#{name}/deep")
    File.write("#{dir}/#{name}/foo.rb", "module #{name.capitalize}::Foo; OK = 1; end")
    File.write("#{dir}/#{name}/deep/bar.rb", "class #{name.capitalize}::Deep::Bar; OK = 2; end")
  end
  loader = Zeitwerk::Loader.new
  loader.push_dir(dir)
  loader.logger = ->(_) { sleep 0.005 }
  loader.setup
  { "path" => -> { One::Foo::OK }, "const_get" => -> { Object.const_get(:Two).const_get(:Foo)::OK }, "deeper" => -> { Three::Deep::Bar::OK } }.each do |label, read|
    puts "#{label}: #{answer { Timeout.timeout(10) { 4.times.map { Thread.new { answer(&read) } }.map(&:value) } }.inspect}"
  end
end
