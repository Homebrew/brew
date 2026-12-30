# typed: true
# frozen_string_literal: true

require "utils/profiling"

# $times is shared with wrappers installed by `inject_stats!`.
# rubocop:disable Style/GlobalVars
RSpec.describe Utils::Profiling do
  before { $times = {} }
  after { $times = nil }

  describe ".inject_stats!" do
    it "wraps matching methods with timing" do
      klass = Class.new do
        def check_something = "result"
      end

      described_class.inject_stats!(klass, /^check_/)

      expect([klass.new.check_something, $times]).to match(["result", have_key(:check_something)])
    end

    it "does not recurse when a prepended module calls super" do
      klass = Class.new do
        def check_example = "base"
      end
      extension = Module.new do
        def check_example = "#{super}_extended"
      end
      klass.prepend(extension)

      described_class.inject_stats!(klass, /^check_/)

      expect([klass.new.check_example, $times]).to match(["base_extended", have_key(:check_example)])
    end

    it "prints the time spent in each wrapped method when the process exits" do
      $times = nil
      print_stats = T.let(nil, T.nilable(Proc))
      allow(Kernel).to receive(:at_exit) { |&block| print_stats = block }
      klass = Class.new do
        def check_something = "result"
      end
      described_class.inject_stats!(klass, /^check_/)
      klass.new.check_something

      expect { print_stats&.call }.to output(/\Acheck_something:  \d+\.\d{4} sec\n\z/).to_stdout
    end
  end
end
# rubocop:enable Style/GlobalVars
