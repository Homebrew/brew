# typed: strict
# frozen_string_literal: true

require "utils/socket"

RSpec.describe Utils::UNIXSocketExt, :needs_macos do
  describe "::sockaddr_un" do
    it "rejects a path that does not fit a single-byte length" do
      expect { described_class.sockaddr_un("a" * 253) }
        .to raise_error(ArgumentError, "too long unix socket path (253 bytes given but 252 bytes max)")
    end
  end
end
