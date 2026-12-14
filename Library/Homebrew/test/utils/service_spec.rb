# typed: strict
# frozen_string_literal: true

require "utils/service"

RSpec.describe Utils::Service do
  describe "::running?" do
    it "returns false when neither launchctl nor systemctl is available" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(described_class).to receive_messages(launchctl: nil, systemctl?: false)
      expect(described_class.running?(f)).to be false
    end

    it "delegates to System.launchctl_service_running? on macOS" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(described_class).to receive(:launchctl?).and_return(true)
      allow(Homebrew::Services::System).to receive(:launchctl_service_running?)
        .with(f.plist_name)
        .and_return(true)
      expect(described_class.running?(f)).to be true
    end

    it "checks the compatible macOS label when the current label is not running", :aggregate_failures do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(described_class).to receive(:launchctl?).and_return(true)
      expect(Homebrew::Services::System).to receive(:launchctl_service_running?)
        .with("sh.brew.formula_name")
        .and_return(false)
      expect(Homebrew::Services::System).to receive(:launchctl_service_running?)
        .with("homebrew.mxcl.formula_name")
        .and_return(true)

      expect(described_class.running?(f)).to be true
    end

    it "uses systemctl is-active when systemctl is available", :aggregate_failures do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(described_class).to receive_messages(launchctl: nil, systemctl?: true,
                                                 systemctl: Pathname("/bin/systemctl"))
      expect(SystemCommand).to receive(:quiet_system)
        .with(instance_of(Pathname), "is-active", "--quiet", f.service_name)
        .and_return(true)
      expect(described_class.running?(f)).to be true
    end

    it "checks the compatible systemd label when the current label is not running", :aggregate_failures do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      systemctl = Pathname("/bin/systemctl")
      allow(described_class).to receive_messages(launchctl: nil, systemctl?: true, systemctl:)
      expect(SystemCommand).to receive(:quiet_system)
        .with(systemctl, "is-active", "--quiet", "sh.brew.formula_name")
        .and_return(false)
      expect(SystemCommand).to receive(:quiet_system)
        .with(systemctl, "is-active", "--quiet", "homebrew.formula_name")
        .and_return(true)

      expect(described_class.running?(f)).to be true
    end
  end

  describe "::installed?" do
    it "finds a compatible macOS service file" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
      allow(described_class).to receive(:launchctl?).and_return(true)
      allow(f).to receive(:launchd_service_paths).and_return([
        instance_double(Pathname, exist?: false),
        instance_double(Pathname, exist?: true),
      ])

      expect(described_class.installed?(f)).to be(true)
    end

    it "finds a compatible systemd service file" do
      f = formula do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
      end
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
