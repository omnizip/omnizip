# frozen_string_literal: true

module FormulaSweep
  # Thread-safe progress reporting to stderr.
  class Progress
    REPORT_EVERY = 10

    def initialize(total)
      @total = total
      @done = 0
      @counts = Hash.new(0)
      @mutex = Mutex.new
      @started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    def record(status)
      @mutex.synchronize do
        @done += 1
        @counts[status.to_s] += 1
        warn line if (@done % REPORT_EVERY).zero? || @done == @total
      end
    end

    private

    def line
      format("[%d/%d] ok=%d loss=%d error=%d timeout=%d skipped=%d | %.0fs",
             @done, @total, @counts["ok"], @counts["suspected_loss"],
             @counts["error"], @counts["timeout"], @counts["skipped"],
             elapsed)
    end

    def elapsed
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - @started
    end
  end
end
