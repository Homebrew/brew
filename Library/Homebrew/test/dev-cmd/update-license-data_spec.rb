# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/update-license-data"

RSpec.describe Homebrew::DevCmd::UpdateLicenseData do
  it_behaves_like "parseable arguments"

  describe "#run" do
    sig { params(changed: T::Boolean).void }
    def stub_license_data(changed:)
      diff = instance_double(SystemCommand::Result, status: instance_double(Process::Status, success?: !changed))
      allow(SPDX).to receive(:download_latest_license_data!)
      allow(SystemCommand).to receive(:run)
        .with("git", hash_including(args: ["-C", HOMEBREW_REPOSITORY, "diff", "--exit-code", SPDX::DATA_PATH]))
        .and_return(diff)
    end

    it "downloads the latest SPDX license data" do
      stub_license_data(changed: true)
      expect(SPDX).to receive(:download_latest_license_data!).with(no_args)

      described_class.new([]).run
    end

    it "reports updated license data" do
      stub_license_data(changed: true)

      expect { described_class.new([]).run }.to output("SPDX license data updated.\n").to_stdout
    end

    it "fails when the license data has not changed", :aggregate_failures do
      stub_license_data(changed: false)

      expect { described_class.new([]).run }.to output("Error: No changes to SPDX license data.\n").to_stderr
      expect(Homebrew).to have_failed
    end
  end
end
