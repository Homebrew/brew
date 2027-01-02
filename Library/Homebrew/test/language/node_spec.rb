# typed: true
# frozen_string_literal: true

require "language/node"

RSpec.describe Language::Node do
  let(:npm_pack_cmd) { ["npm", "pack", "--ignore-scripts"] }

  describe "#setup_npm_environment" do
    before do
      described_class.env_set = false
    end

    context "when node formula exists only during the first call" do
      before do
        node = formula("node", url: "node-test-v1.0")
        stub_formula_loader(node)
      end

      it "calls prepend_path", :aggregate_failures do
        without_partial_double_verification { expect(ENV).to receive(:prepend_path) }
        described_class.setup_npm_environment

        expect(described_class.env_set).to be(true)
        without_partial_double_verification { expect(ENV).not_to receive(:prepend_path) }
        described_class.setup_npm_environment
      end
    end

    it "does not call prepend_path when node formula does not exist" do
      allow(Formula).to receive(:[]).with("node").and_raise(FormulaUnavailableError.new("node"))
      without_partial_double_verification do
        expect(ENV).not_to receive(:prepend_path)
      end
      described_class.setup_npm_environment
    end
  end

  describe "#std_pack_for_installation" do
    it "removes prepare and prepack scripts" do
      mktmpdir.cd do
        path = Pathname("package.json")
        path.atomic_write("{\"scripts\":{\"prepare\": \"ls\", \"prepack\": \"ls\", \"test\": \"ls\"}}")
        system "true"
        allow(Utils).to receive(:popen_read).with(*npm_pack_cmd).and_return("pack.tgz\n")
        described_class.pack_for_installation
        expect(path.read).to exclude("prepare").and exclude("prepack").and include("test")
      end
    end

    it "warns and raises without packing when package.json is not valid JSON", :aggregate_failures do
      mktmpdir.cd do
        Pathname("package.json").write("{")
        expect(Utils).not_to receive(:popen_read)

        expect { described_class.pack_for_installation }
          .to raise_error(JSON::ParserError)
          .and output(/Could not parse package\.json/).to_stderr
      end
    end
  end

  describe "#std_npm_install_args" do
    let(:npm_install_arg) { Pathname("libexec") }

    before do
      allow(described_class).to receive(:setup_npm_environment)
    end

    it "raises error with non zero exitstatus" do
      system "false"
      allow(Utils).to receive(:popen_read).with(*npm_pack_cmd).and_return("")
      expect { described_class.std_npm_install_args(npm_install_arg) }.to raise_error("npm failed to pack #{Dir.pwd}")
    end

    it "raises error with empty npm pack output" do
      system "true"
      allow(Utils).to receive(:popen_read).with(*npm_pack_cmd).and_return("")
      expect { described_class.std_npm_install_args(npm_install_arg) }.to raise_error("npm failed to pack #{Dir.pwd}")
    end

    it "does not raise error with a zero exitstatus" do
      system "true"
      allow(Utils).to receive(:popen_read).with(*npm_pack_cmd).and_return("pack.tgz\n")
      resp = described_class.std_npm_install_args(npm_install_arg)
      expect(resp).to include("--min-release-age=1", "--prefix=#{npm_install_arg}", "#{Dir.pwd}/pack.tgz")
    end
  end

  describe "#npm_install_security_args" do
    it "includes only npm install security arguments" do
      expect(described_class.npm_install_security_args).to eq([
        "--min-release-age=1",
        "--cache=#{HOMEBREW_CACHE}/npm_cache",
        "--ignore-scripts",
      ])
    end

    it "uses a fixed cutoff when the cooldown time is pinned" do
      ENV["HOMEBREW_RELEASE_COOLDOWN_NOW"] = "2026-04-04T12:00:00Z"

      expect(described_class.npm_install_security_args).to eq([
        "--before=2026-04-03T12:00:00Z",
        "--cache=#{HOMEBREW_CACHE}/npm_cache",
        "--ignore-scripts",
      ])
    end

    it "reads a pinned cooldown time without an offset as UTC" do
      with_env(TZ: "EST5", HOMEBREW_RELEASE_COOLDOWN_NOW: "2026-04-04T12:00:00") do
        expect(described_class.npm_install_security_args).to include("--before=2026-04-03T12:00:00Z")
      end
    end

    it "never shortens the cooldown when the pinned time is in the future" do
      allow(Time).to receive(:now).and_return(Time.utc(2026, 4, 4, 12, 0, 0))
      ENV["HOMEBREW_RELEASE_COOLDOWN_NOW"] = "2026-04-10T12:00:00Z"

      expect(described_class.npm_install_security_args).to include("--before=2026-04-03T12:00:00Z")
    end
  end

  describe "#local_npm_install_args" do
    before do
      allow(described_class).to receive(:setup_npm_environment)
    end

    it "includes the default npm install arguments" do
      resp = described_class.local_npm_install_args
      expect(resp).to include("--loglevel=silly", "--build-from-source", "--cache=#{HOMEBREW_CACHE}/npm_cache",
                              "--min-release-age=1")
    end
  end
end
