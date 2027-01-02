# typed: true
# frozen_string_literal: true

require "os/linux/libstdcxx"

RSpec.describe OS::Linux::Libstdcxx do
  describe "::below_ci_version?" do
    it "returns false when system version matches CI version" do
      allow(described_class).to receive(:system_version).and_return(Version.new(OS::LINUX_LIBSTDCXX_CI_VERSION))
      expect(described_class.below_ci_version?).to be false
    end

    it "returns true when system version cannot be detected" do
      allow(described_class).to receive(:system_version).and_return(Version::NULL)
      expect(described_class.below_ci_version?).to be true
    end
  end

  describe "::system_path", :integration_test do
    let(:root) { mktmpdir }
    let(:system_library) { root/"lib"/OS::Linux::Libstdcxx::SONAME }
    let(:brewed_library) { HOMEBREW_PREFIX/"lib"/OS::Linux::Libstdcxx::SONAME }

    # A dynamic linker that is configured to search Homebrew's libraries before its own system directory.
    def install_ld_so
      (root/"ld.so.conf").write "#{brewed_library.dirname}\n#{root}/without-libstdcxx\n"
      ld_so = root/"ld.so"
      ld_so.write <<~SH
        #!/bin/sh
        echo 'path.sysconfdir="#{root}"'
        echo 'path.system_dirs[0x0]="#{system_library.dirname}"'
      SH
      ld_so.chmod 0755
      ld_so.to_s
    end

    before do
      [system_library, brewed_library].each do |library|
        library.dirname.mkpath
        FileUtils.cp TEST_FIXTURE_DIR/"elf/libhello.so.0", library
      end
    end

    it "is the library in the dynamic linker's system directories rather than Homebrew's own" do
      # The path is memoised for the life of a process, so a new one detects it.
      stdout, = ruby_script(TEST_FIXTURE_DIR/"scripts/linux_host_detection.rb", "libstdcxx_system_path",
                            install_ld_so, env: { "HOMEBREW_TEST_TMPDIR" => TEST_TMPDIR })

      expect(JSON.parse(stdout)).to eq(system_library.to_s)
    end
  end

  describe "::system_version" do
    let(:tmpdir) { mktmpdir }
    let(:libstdcxx) { tmpdir/OS::Linux::Libstdcxx::SONAME }
    let(:soversion) { Version.new(OS::Linux::Libstdcxx::SOVERSION.to_s) }

    before do
      tmpdir.mkpath
      described_class.system_version = nil
      allow(described_class).to receive(:system_path).and_return(libstdcxx)
    end

    after do
      FileUtils.rm_rf(tmpdir)
    end

    it "returns NULL when unable to find system path" do
      allow(described_class).to receive(:system_path).and_return(nil)
      expect(described_class.system_version).to be Version::NULL
    end

    it "returns full version from filename" do
      full_version = Version.new("#{soversion}.0.999")
      libstdcxx_real = libstdcxx.sub_ext(".#{full_version}")
      FileUtils.touch libstdcxx_real
      FileUtils.ln_s libstdcxx_real, libstdcxx
      expect(described_class.system_version).to eq full_version
    end

    it "returns major version when non-standard libstdc++ filename without full version" do
      FileUtils.touch libstdcxx
      expect(described_class.system_version).to eq soversion
    end

    it "returns major version when non-standard libstdc++ filename with unexpected realpath" do
      libstdcxx_real = tmpdir/"libstdc++.so.real"
      FileUtils.touch libstdcxx_real
      FileUtils.ln_s libstdcxx_real, libstdcxx
      expect(described_class.system_version).to eq soversion
    end
  end
end
