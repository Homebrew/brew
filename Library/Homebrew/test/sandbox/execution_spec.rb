# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  describe "#run", :needs_generic_os do
    it "is not implemented on a generic OS" do
      expect { described_class.new.run("true") }
        .to raise_error(NotImplementedError, "Sandbox is not implemented for this OS.")
    end
  end
end
