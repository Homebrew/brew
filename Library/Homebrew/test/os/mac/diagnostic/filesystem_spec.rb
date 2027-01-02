# typed: true
# frozen_string_literal: true

require "diagnostic"

RSpec.describe OS::Mac::Diagnostic::Checks, :needs_macos do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  let(:volumes) { instance_double(OS::Mac::Diagnostic::Volumes) }

  before { allow(OS::Mac::Diagnostic::Volumes).to receive(:new).and_return(volumes) }

  describe "#check_filesystem_case_sensitive" do
    it "reports the volume of a directory without an upper case variant" do
      stub_const("HOMEBREW_TEMP", instance_double(Pathname, exist?: true, to_s: "/case-sensitive/tmp"))
      allow(volumes).to receive(:get_mounts).and_return(["/Volumes/CaseSensitive"])

      expect(checks.check_filesystem_case_sensitive&.text).to eq <<~EOS
        The filesystem on /Volumes/CaseSensitive appears to be case-sensitive.
        The default macOS filesystem is case-insensitive. Please report any apparent problems.
      EOS
    end
  end

  describe "#check_for_multiple_volumes" do
    before { HOMEBREW_CELLAR.mkpath }

    it "reports a Cellar and temporary directory on different volumes" do
      allow(volumes).to receive(:index_of).and_return(0, 1)

      expect(checks.check_for_multiple_volumes).to have_attributes(
        text: start_with("Your Cellar and TEMP directories are on different volumes."),
        tier: 2,
      )
    end

    it "accepts a Cellar and temporary directory on the same volume" do
      allow(volumes).to receive(:index_of).and_return(0, 0)

      expect(checks.check_for_multiple_volumes).to be_nil
    end

    it "is silent when the temporary directory cannot be created" do
      allow(volumes).to receive(:index_of).and_return(0)
      allow(Dir).to receive(:mktmpdir).with("doctor", HOMEBREW_TEMP).and_raise(Errno::EACCES)

      expect(checks.check_for_multiple_volumes).to be_nil
    end
  end
end
