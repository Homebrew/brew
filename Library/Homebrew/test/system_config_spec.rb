# typed: strict
# frozen_string_literal: true

require "system_config"
require "utils/curl"

RSpec.describe SystemConfig do
  describe ".dump_tap_config" do
    it "rejects taps other than the core taps" do
      expect { described_class.dump_tap_config(Tap.fetch("homebrew/foo"), StringIO.new) }
        .to raise_error(ArgumentError, "Unknown tap: homebrew/foo")
    end

    test_each_hash({ "Core tap" => CoreTap, "Core cask tap" => CoreCaskTap }) do |tap_name, tap_class|
      it "reports the #{tap_name.downcase} as N/A when it is not installed and has no cached API JSON" do
        tap = tap_class.instance
        allow(tap).to receive(:installed?).and_return(false)
        allow(Homebrew::API::Internal).to receive(:cached_packages_json_file_path).and_return(mktmpdir/"missing.json")
        out = StringIO.new

        described_class.dump_tap_config(tap, out)

        expect(out.string).to eq("#{tap_name}: N/A\n")
      end
    end
  end

  describe ".homebrew_env_config" do
    it "hides the values of sensitive environment variables" do
      ENV["HOMEBREW_GITHUB_API_TOKEN"] = "secret-token"
      ENV["HOMEBREW_USER_SET_VARS"] = "HOMEBREW_GITHUB_API_TOKEN"
      out = StringIO.new

      described_class.homebrew_env_config(out)

      expect(out.string.lines.grep(/GITHUB_API_TOKEN/)).to eq(["HOMEBREW_GITHUB_API_TOKEN: set\n"])
    end
  end

  describe ".config_sections" do
    it "ends with the section for macOS", :needs_macos do
      expect(described_class.config_sections).to end_with(:macos_config)
    end
  end

  describe ".describe_curl" do
    it "is N/A when curl does not report its version" do
      allow(Utils::Curl).to receive(:curl_executable).and_return("fake-curl")
      allow(SystemCommand).to receive(:run).with("fake-curl", hash_including(args: ["--version"]))
                                           .and_return(instance_double(SystemCommand::Result, stdout: "no version\n"))

      expect(described_class.describe_curl).to eq("N/A")
    end
  end

  describe ".describe_clang", :every_os do
    it "includes the build of clang" do
      allow(described_class).to receive_messages(clang:       Version.new("17.0.0"),
                                                 clang_build: Version.new("1700.6.3.2"))

      expect(described_class.describe_clang).to eq("17.0.0 build 1700.6.3.2")
    end

    it "is only the version of clang when it does not report a build, unless it always does as on macOS" do
      allow(described_class).to receive_messages(clang: Version.new("17.0.0"), clang_build: Version::NULL)

      expect(described_class.describe_clang).to eq(OS.mac? ? "17.0.0 build (parse error)" : "17.0.0")
    end
  end

  describe "::clang and ::clang_build", :integration_test do
    # They are memoised for the life of a process and only a generic OS lets a new one
    # replace `DevelopmentTools.installed?` and initialise `SystemConfig` again.
    sig { returns(T::Hash[String, T::Array[String]]) }
    def compiler_versions_in_new_process
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/system_config_compilers.rb",
                            env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR, "HOMEBREW_TEST_GENERIC_OS" => "1" })
      JSON.parse(stdout)
    end

    it "are null without developer tools" do
      expect(compiler_versions_in_new_process.fetch("without_developer_tools")).to eq(["", ""])
    end

    it "are detected afresh once `SystemConfig` is initialised again" do
      expect(compiler_versions_in_new_process.fetch("initialised_again")).to eq(["17.0.0", "1700.6.3.2"])
    end
  end
end
