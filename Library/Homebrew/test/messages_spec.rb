# typed: true
# frozen_string_literal: true

require "messages"
require "spec_helper"

RSpec.describe Messages do
  let(:messages) { described_class.new }
  let(:test_formula) do
    formula("foo") do
      T.bind(self, T.class_of(Formula))
      url("https://brew.sh/foo-0.1.tgz")
    end
  end
  let(:elapsed_time) { 1.1 }

  describe "Homebrew.messages", order: :defined do
    it "keeps messages within an example" do
      Homebrew.messages.record_caveats("foo", "Zsh completions were installed")
      Homebrew.messages.package_installed("foo", elapsed_time)

      expect(Homebrew.messages.caveats).to eq([{ package: "foo", caveats: "Zsh completions were installed" }])
    end

    it "does not leak messages from an earlier example" do
      expect([Homebrew.messages.caveats, Homebrew.messages.package_count, Homebrew.messages.install_times])
        .to eq([[], 0, []])
    end
  end

  describe "#record_caveats" do
    it "adds a caveat" do
      expect do
        messages.record_caveats(test_formula.name, "Zsh completions were installed")
      end.to change(messages.caveats, :count).by(1)
    end
  end

  describe "#package_installed" do
    it "increases the package count" do
      expect do
        messages.package_installed(test_formula.name, elapsed_time)
      end.to change(messages, :package_count).by(1)
    end

    it "adds to install_times" do
      expect do
        messages.package_installed(test_formula.name, elapsed_time)
      end.to change(messages.install_times, :count).by(1)
    end
  end

  describe "#display_messages" do
    context "when package_count is less than two" do
      before do
        messages.record_caveats(test_formula.name, "Zsh completions were installed")
        messages.package_installed(test_formula.name, elapsed_time)
      end

      it "doesn't print caveat details" do
        expect { messages.display_messages }.not_to output.to_stdout
      end
    end

    context "when caveats is empty" do
      before do
        messages.package_installed(test_formula.name, elapsed_time)
      end

      it "doesn't print caveat details" do
        expect { messages.display_messages }.not_to output.to_stdout
      end
    end

    context "when package_count is greater than one and caveats are present" do
      let(:test_formula2) do
        formula("bar") do
          T.bind(self, T.class_of(Formula))
          url("https://brew.sh/bar-0.1.tgz")
        end
      end

      before do
        messages.record_caveats(test_formula.name, "Zsh completions were installed")
        messages.package_installed(test_formula.name, elapsed_time)
        messages.package_installed(test_formula2.name, elapsed_time)
      end

      it "prints caveat details" do
        expect { messages.display_messages }.to output(
          <<~EOS,
            ==> Caveats
            ==> foo
            Zsh completions were installed
          EOS
        ).to_stdout
      end
    end

    context "when the `display_times` argument is true" do
      it "doesn't print anything when `install_times` is empty" do
        expect { messages.display_messages(display_times: true) }.not_to output.to_stdout
      end

      it "prints installation times when `install_times` is present" do
        messages.package_installed(test_formula.name, elapsed_time)

        expect { messages.display_messages(display_times: true) }.to output(
          <<~EOS,
            ==> Installation times
            foo                       1.100 s
          EOS
        ).to_stdout
      end
    end

    context "when the `display_times` argument isn't specified" do
      it "doesn't print installation times" do
        expect { messages.display_messages }.not_to output.to_stdout
      end
    end
  end
end
