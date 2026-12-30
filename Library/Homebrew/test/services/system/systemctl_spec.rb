# typed: true
# frozen_string_literal: true

require "services/system"
require "services/system/systemctl"
require "test/support/helper/services"

RSpec.describe Homebrew::Services::System::Systemctl do
  include Test::Helper::Services

  let(:bindir) { mktmpdir }

  describe ".scope" do
    it "outputs systemctl scope for user" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(false)
      expect(described_class.scope).to eq("--user")
    end

    it "outputs systemctl scope for root" do
      allow(Homebrew::Services::System).to receive(:root?).and_return(true)
      expect(described_class.scope).to eq("--system")
    end
  end

  describe ".executable" do
    it "outputs systemctl command location" do
      systemctl = bindir/"systemctl"
      systemctl.write <<~SH
        #!/bin/sh
        exit 0
      SH
      systemctl.chmod 0755
      reset_services_memoization!

      ENV["PATH"] = bindir.to_s
      expect(described_class.executable).to eq(systemctl)
    end
  end

  context "with systemctl available to a non-root user" do
    before do
      systemctl = bindir/"systemctl"
      systemctl.write <<~SH
        #!/bin/sh
        echo "$*"
        [ "$2" != "is-failed" ]
      SH
      systemctl.chmod 0755
      reset_services_memoization!
      ENV["PATH"] = bindir.to_s
      allow(Homebrew::Services::System).to receive(:root?).and_return(false)
    end

    after { reset_services_memoization! }

    describe ".quiet_run" do
      it "returns whether systemctl succeeded without printing its output", :aggregate_failures do
        expect do
          expect(described_class.quiet_run("status", "sh.brew.name")).to be(true)
          expect(described_class.quiet_run("is-failed", "sh.brew.name")).to be(false)
        end.not_to output.to_stdout_from_any_process
      end
    end

    describe ".popen_read" do
      it "returns what systemctl prints for the user scope" do
        expect(described_class.popen_read("list-units", "--no-pager")).to eq("--user list-units --no-pager\n")
      end
    end
  end
end
