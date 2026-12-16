# typed: true
# frozen_string_literal: true

require "download_strategy"
require "utils/svn"

RSpec.describe SubversionDownloadStrategy do
  subject(:strategy) { described_class.new(url, "foo", version, **specs) }

  let(:url) { "https://example.com/foo.tar.gz" }
  let(:version) { "1.2.3" }
  let(:specs) { {} }

  describe "#fetch" do
    before do
      allow(strategy).to receive(:repo_url).and_return("#{url}/old")
    end

    it "preserves the selected tool and original download error", :aggregate_failures do
      selection_cache = write_test_file(HOMEBREW_CACHE/"tool-selection/svn", "cached selection")
      error = ErrorDuringExecution.new(["svn", "checkout"], status: 1)
      allow(strategy).to receive(:system_command!).and_raise(error)

      expect { strategy.fetch }.to raise_error(error) { expect(selection_cache).to exist }
    end

    context "with :trust_cert set" do
      let(:specs) { { trust_cert: true } }

      before do
        allow(Utils::Svn).to receive(:version).and_return("1.14.5")
      end

      it "adds the appropriate svn args" do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: array_including("--trust-server-cert", "--non-interactive")))
          .and_return(instance_double(SystemCommand::Result))

        strategy.fetch
      end
    end

    context "with :revision set" do
      let(:specs) { { revision: "10" } }

      it "adds svn arguments for :revision" do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: array_including_cons("-r", "10")))
          .and_return(instance_double(SystemCommand::Result))

        strategy.fetch
      end
    end

    context "with :revisions set" do
      let(:specs) { { revisions: { trunk: "10", "external" => "11" } } }

      let(:command_call) do
        receive(:system_command!)
          .with("svn", hash_including(args: ["checkout", "--quiet", "-r", "11", "--ignore-externals", "--",
                                             external_url, strategy.cached_location/"external"]))
          .and_return(instance_double(SystemCommand::Result))
      end

      let(:external_url) { "-example" }

      before do
        allow(strategy).to receive(:silent_command)
          .with("svn", args: ["propget", "svn:externals", strategy.cached_location])
          .and_return(instance_double(SystemCommand::Result, stdout: "external #{external_url}\n"))
      end

      it "keeps checkout operands after options", :aggregate_failures do
        expect(strategy).to receive(:system_command!)
          .with("svn", hash_including(args: ["checkout", "--quiet", "-r", "10", "--ignore-externals", "--", url,
                                             strategy.cached_location]))
          .and_return(instance_double(SystemCommand::Result))
        expect(strategy).to command_call

        strategy.fetch
      end
    end
  end
end
