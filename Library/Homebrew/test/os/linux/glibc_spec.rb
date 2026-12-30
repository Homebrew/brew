# typed: strict
# frozen_string_literal: true

require "os/linux/glibc"

RSpec.describe OS::Linux::Glibc, :integration_test do
  # The versions are memoised for the life of a process, so a new one detects them.
  sig { params(detection: String).returns(String) }
  def version_in_new_process(detection)
    stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/linux_host_detection.rb", detection,
                          env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR })
    JSON.parse(stdout)
  end

  describe "::version" do
    it "is the version of Homebrew's glibc when that is installed" do
      ldd = HOMEBREW_PREFIX/"opt/glibc/bin/ldd"
      ldd.dirname.mkpath
      ldd.write <<~SH
        #!/bin/sh
        echo "ldd (GNU libc) 2.99"
      SH
      ldd.chmod 0755

      expect(version_in_new_process("glibc_version")).to eq("2.99")
    end
  end

  describe "::system_version" do
    it "is null when the system's `ldd` does not report a version" do
      expect(version_in_new_process("glibc_system_version_without_ldd_output")).to eq("")
    end
  end
end
