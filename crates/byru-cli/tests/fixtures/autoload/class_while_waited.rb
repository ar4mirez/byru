# `class M::C` in a file that another thread waits for, by a reference to an
# autoload registered before the load or by the file's own parent, with the
# path spelled in each way `require` resolves.
require "tmpdir"
require "timeout"
Thread.report_on_exception = false
Dir.mktmpdir do |dir|
  dir = File.realpath(dir)
  %w[lib lib/sub].each { |name| Dir.mkdir("#{dir}/#{name}") }
  File.symlink("#{dir}/lib", "#{dir}/link")
  ENV["HOME"] = "#{dir}/lib"
  $:.unshift("#{dir}/link")
  at = 0
  ["%s", "#{dir}/lib/sub/../%s", "#{dir}//lib/%s", "~/%s", "sub/../%s", "#{dir}/link/%s"].each do |spelling|
    [true, false].each do |before|
      [0, 1].each do |raises|
        name = "child#{at += 1}"
        Object.send(:remove_const, :M) if Object.const_defined?(:M)
        File.write("#{dir}/lib/parent#{at}.rb", "module M; autoload :C, '#{spelling % name}'; end")
        File.write("#{dir}/lib/#{name}.rb", <<~RUBY)
          run = ($runs += 1)
          require "parent#{at}"
          if run == 1
            $loading << 1
            $go.pop
          end
          class M::C; NAME = name unless const_defined?(:NAME, false); end
          $read = [M::C.name, M.const_get(:C)::NAME, M.autoload?(:C)]
          raise "x" if run <= #{raises}
        RUBY
        $loading = Queue.new
        $go = Queue.new
        $runs = 0
        require "parent#{at}" if before
        other = Thread.new { loop { sleep 0.01 } }
        got = begin
          Timeout.timeout(10) do
            loader = Thread.new { begin; require name; rescue RuntimeError => e; e.message; end }
            $loading.pop
            waiter = Thread.new { M::C.name }
            sleep 0.01 until waiter.status == "sleep" || !waiter.alive?
            $go << 1
            [loader.value, waiter.value, $read]
          end
        rescue Timeout::Error => e
          e.class
        end
        other.kill
        puts "#{spelling.sub(dir, "DIR")} #{before ? "before" : "while loading"}: #{got.inspect}"
      end
    end
  end
end
