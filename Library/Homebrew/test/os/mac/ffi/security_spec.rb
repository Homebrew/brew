# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/security"

RSpec.describe MacOS::FFI::Security, :needs_macos do
  sig { returns(String) }
  let(:requirement) do
    described_class.designated_requirement("/bin/ls") || raise("Missing designated requirement for /bin/ls")
  end

  it "uses designated requirements to identify signed code", :aggregate_failures do
    expect(requirement).not_to be_nil
    expect(requirement).to include('identifier "com.apple.ls"')
    expect(described_class.requirement_match("/bin/ls", requirement)).to be(true)
    expect(described_class.requirement_match("/bin/cat", requirement)).to be(false)
    expect(described_class.requirement_match("/does/not/exist", requirement)).to be_nil
  end
end
