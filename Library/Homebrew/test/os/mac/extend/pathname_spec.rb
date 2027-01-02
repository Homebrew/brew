# typed: strict
# frozen_string_literal: true

RSpec.describe Pathname do
  describe "::activate_extensions!", :integration_test do
    it "makes every path understand Mach-O binaries" do
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/macos_pathname_extensions.rb",
                            (TEST_FIXTURE_DIR/"mach/a.out").to_s, env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR })

      expect(JSON.parse(stdout)).to eq("mach_o_before" => false, "mach_o_executable" => true)
    end
  end
end
