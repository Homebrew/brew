# typed: strict
# frozen_string_literal: true

require "utils/service"

RSpec.describe Utils::Service do
  describe "::running?" do
    sig { returns(Formula) }
    let(:f) { formula(url: "foo-1.0") }

    it "returns false when neither launchctl nor systemctl is available" do
      f = formula(url: "foo-1.0")
      allow(described_class).to receive_messages(launchctl: nil, systemctl?: false)
      expect(described_class.running?(f)).to be false
    end

    it "delegates to System.launchctl_service_running? on macOS" do
      f = formula(url: "foo-1.0")
      allow(described_class).to receive(:launchctl?).and_return(true)
      allow(Homebrew::Services::System).to receive(:launchctl_service_running?).with(f.plist_name).and_return(true)
      expect(described_class.running?(f)).to be true
    end

    context "when the current macOS label is not running" do
      before { allow(described_class).to receive(:launchctl?).and_return(true) }

      it "checks the compatible macOS label", :aggregate_failures do
        expect(Homebrew::Services::System).to receive(:launchctl_service_running?).with("sh.brew.formula_name")
                                                                                  .and_return(false)
        expect(Homebrew::Services::System).to receive(:launchctl_service_running?).with("homebrew.mxcl.formula_name")
                                                                                  .and_return(true)

        expect(described_class.running?(f)).to be true
      end
    end

    context "when systemctl is available" do
      sig { returns(Formula) }
      let!(:test_f) { formula(url: "foo-1.0") }

      it "uses systemctl is-active", :aggregate_failures do
        allow(described_class).to receive_messages(launchctl: nil, systemctl?: true,
                                                   systemctl: Pathname("/bin/systemctl"))
        expect(SystemCommand).to receive(:quiet_system)
          .with(instance_of(Pathname), "is-active", "--quiet", test_f.service_name)
          .and_return(true)
        expect(described_class.running?(test_f)).to be true
      end
    end

    context "when the current systemd label is not running" do
      sig { returns(Pathname) }
      let(:systemctl) { Pathname("/bin/systemctl") }

      before { allow(described_class).to receive_messages(launchctl: nil, systemctl?: true, systemctl:) }

      it "checks the compatible systemd label", :aggregate_failures do
        args = [systemctl, "is-active", "--quiet"]
        expect(SystemCommand).to receive(:quiet_system).with(*args, "sh.brew.formula_name").and_return(false)
        expect(SystemCommand).to receive(:quiet_system).with(*args, "homebrew.formula_name").and_return(true)
        expect(described_class.running?(f)).to be true
      end
    end
  end

  describe "::installed?" do
    it "finds a compatible macOS service file" do
      f = formula(url: "foo-1.0")
      allow(described_class).to receive(:launchctl?).and_return(true)
      allow(f).to receive(:launchd_service_paths).and_return([
        instance_double(Pathname, exist?: false),
        instance_double(Pathname, exist?: true),
      ])

      expect(described_class.installed?(f)).to be(true)
    end

    it "finds a compatible systemd service file" do
      f = formula(url: "foo-1.0")
      allow(described_class).to receive_messages(launchctl?: false, systemctl?: true)
      allow(f).to receive(:systemd_service_paths).and_return([
        instance_double(Pathname, exist?: false),
        instance_double(Pathname, exist?: true),
      ])

      expect(described_class.installed?(f)).to be(true)
    end
  end

  describe "::systemd_quote" do
    it "quotes empty strings correctly" do
      expect(described_class.systemd_quote("")).to eq '""'
    end

    it "quotes strings with special characters escaped correctly" do
      expect([described_class.systemd_quote("\a\b\f\n\r\t\v\\"), described_class.systemd_quote("\"' ")])
        .to eq(['"\\a\\b\\f\\n\\r\\t\\v\\\\"', "\"\\\"' \""])
    end

    test_each([
      ["daemon off;", '"daemon off;"'],
      ["--timeout=3", '"--timeout=3"'],
      ["--answer=foo bar", '"--answer=foo bar"'],
    ]) do |input, expected|
      it "does not escape characters that do not need escaping for #{input.inspect}" do
        expect(described_class.systemd_quote(input)).to eq(expected)
      end
    end
  end
end
