# typed: strict
# frozen_string_literal: true

require "utils/repology"

RSpec.describe Repology do
  before do
    allow(Utils::Curl).to receive(:curl_supports_tls13?).and_return(true)
    allow(Homebrew::EnvConfig).to receive(:developer?).and_return(false)
  end

  describe ".single_package_query" do
    sig {
      params(success: T::Boolean, stdout: String, stderr: String, exit_status: Integer)
        .returns(T.untyped)
    }
    def stub_curl(success:, stdout: "", stderr: "", exit_status: 0)
      instance_double(SystemCommand::Result, success?: success, stdout:, stderr:, exit_status:)
    end

    it "URL-encodes the project name and passes --fail", :aggregate_failures do
      expect(Utils::Curl).to receive(:curl_output) do |*args, **|
        expect(args).to include("--fail", "#{Repology::API_BASE}/project/gtk%2B3")
        stub_curl(success: true, stdout: "[]")
      end
      expect(described_class.single_package_query("gtk+3", repository: Repology::HOMEBREW_CORE))
        .to eq({ "gtk+3" => [] })
    end

    it "returns nil (rather than raising) on HTTP failure" do
      allow(Utils::Curl).to receive(:curl_output).and_return(
        stub_curl(success: false, exit_status: 22, stderr: "The requested URL returned error: 503"),
      )
      expect(described_class.single_package_query("curl", repository: Repology::HOMEBREW_CORE))
        .to be_nil
    end

    it "returns nil on invalid JSON" do
      allow(Utils::Curl).to receive(:curl_output).and_return(stub_curl(success: true, stdout: "not json"))
      expect(described_class.single_package_query("curl", repository: Repology::HOMEBREW_CORE))
        .to be_nil
    end

    it "shows the failure to developers" do
      allow(Homebrew::EnvConfig).to receive(:developer?).and_return(true)
      allow(Utils::Curl).to receive(:curl_output).and_return(
        stub_curl(success: false, exit_status: 22, stderr: "The requested URL returned error: 503"),
      )

      expect { described_class.single_package_query("curl", repository: Repology::HOMEBREW_CORE) }
        .to output(/RuntimeError: curl exit 22: The requested URL returned error: 503/).to_stderr
    end
  end

  describe ".query_api" do
    it "URL-encodes the pagination cursor", :aggregate_failures do
      expect(Utils::Curl).to receive(:curl_output) do |*args, **|
        expect(args.last).to eq "#{Repology::API_BASE}/projects/gtk%2B3/" \
                                "?inrepo=#{Repology::HOMEBREW_CORE}&outdated=1"
        instance_double(SystemCommand::Result, stdout: "{}")
      end
      described_class.query_api("gtk+3", repository: Repology::HOMEBREW_CORE)
    end

    context "when the response is not JSON" do
      before do
        allow(Utils::Curl).to receive(:curl_output)
          .and_return(instance_double(SystemCommand::Result, stdout: "not json", stderr: "curl: (22) error: 503"))
      end

      it "raises the parse error without showing curl's errors" do
        expect { described_class.query_api(repository: Repology::HOMEBREW_CORE) }
          .to raise_error(JSON::ParserError).and not_to_output.to_stderr
      end

      it "shows curl's errors to developers before raising the parse error" do
        allow(Homebrew::EnvConfig).to receive(:developer?).and_return(true)

        expect { described_class.query_api(repository: Repology::HOMEBREW_CORE) }
          .to raise_error(JSON::ParserError).and output("curl: (22) error: 503\n").to_stderr
      end
    end
  end

  describe ".latest_version" do
    it "is the version that Repology considers newest" do
      repositories = [{ "status" => "outdated", "version" => "1.0" }, { "status" => "newest", "version" => "1.2" }]

      expect(described_class.latest_version(repositories)).to eq(Version.new("1.2"))
    end

    it "says when the package is only in Homebrew" do
      repositories = [{ "status" => "unique", "version" => "1.0" }]

      expect(described_class.latest_version(repositories)).to eq("present only in Homebrew")
    end

    it "says when Repology knows no newest version" do
      repositories = [{ "status" => "outdated", "version" => "1.0" }]

      expect(described_class.latest_version(repositories)).to eq("no latest version")
    end
  end
end
