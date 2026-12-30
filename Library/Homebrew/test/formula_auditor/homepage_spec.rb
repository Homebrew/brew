# typed: strict
# frozen_string_literal: true

require "formula_auditor"

RSpec.describe Homebrew::FormulaAuditor do
  describe "#audit_homepage" do
    sig { returns(Homebrew::FormulaAuditor) }
    let(:auditor) do
      foo = formula("foo") do
        T.bind(self, T.class_of(Formula))
        homepage "https://brew.sh"
        url "https://brew.sh/foo-1.0.tar.gz"
      end
      described_class.new(foo, online: true)
    end

    before do
      allow(DevelopmentTools).to receive(:curl_handles_most_https_certificates?).and_return(true)
      could_not_resolve_host = instance_double(Process::Status, success?: false, exitstatus: 6)
      allow(SystemCommand).to receive(:run).and_call_original
      allow(SystemCommand).to receive(:run)
        .with(anything, hash_including(args: array_including("https://brew.sh")))
        .and_return(SystemCommand::Result.new(["curl"], [], could_not_resolve_host, secrets: []))
    end

    it "reports a homepage that is not reachable" do
      auditor.audit_homepage

      expect(auditor.problems)
        .to contain_exactly(a_hash_including(message: "The homepage URL https://brew.sh is not reachable"))
    end
  end
end
