# typed: strict
# frozen_string_literal: true

require "software_spec"

RSpec.describe DependsOn::DSL do
  describe "a bare macOS requirement after a versioned one" do
    it "is disabled in favour of an `on_macos` block" do
      spec = SoftwareSpec.new
      spec.depends_on(maximum_macos: :tahoe)

      expect { spec.depends_on(:macos) }.to raise_error(
        MethodDeprecatedError,
        /`depends_on :macos` with `depends_on maximum_macos:` inside an `on_macos` block/,
      )
    end
  end
end
