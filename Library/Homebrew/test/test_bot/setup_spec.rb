# typed: true
# frozen_string_literal: true

require "dev-cmd/test-bot"

RSpec.describe Homebrew::TestBot::Setup do
  subject(:setup) { described_class.new }

  describe "#run!" do
    it "is successful", :aggregate_failures do
      expect(setup).to receive(:test)
        .exactly(3)
        .times
        .and_return(instance_double(Homebrew::TestBot::Step, passed?: true))

      expect(setup.run!(args: instance_double(Homebrew::Cmd::TestBotCmd::Args)).passed?).to be(true)
    end

    context "when requested" do
      let(:ignore_doctor_failures) { [] }

      before do
        step = instance_double(Homebrew::TestBot::Step, passed?: true)
        allow(setup).to receive(:test) do |*arguments, **options|
          ignore_doctor_failures << options[:ignore_failures] if arguments == %w[brew doctor]
          step
        end

        setup.run!(args: instance_double(Homebrew::Cmd::TestBotCmd::Args))
      end

      it "only ignores a doctor failure" do
        ENV["HOMEBREW_TEST_BOT_IGNORE_DOCTOR_FAILURE"] = "1"
        setup.run!(args: instance_double(Homebrew::Cmd::TestBotCmd::Args))

        expect(ignore_doctor_failures).to eq [false, true]
      end
    end
  end
end
