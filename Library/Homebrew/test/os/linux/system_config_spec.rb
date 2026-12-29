# typed: strict
# frozen_string_literal: true

require "system_config"

RSpec.describe SystemConfig do
  # Sorbet does not know that Linux prepends these methods.
  sig { returns(OS::Linux::SystemConfig::ClassMethods) }
  def system_config
    system_config = described_class
    raise TypeError, "the Linux methods are missing" unless system_config.is_a?(OS::Linux::SystemConfig::ClassMethods)

    system_config
  end

  sig { returns(String) }
  def windows_11_registry
    <<~EOS.gsub("\n", "\r\n")

      HKEY_LOCAL_MACHINE\\SOFTWARE\\Microsoft\\Windows NT\\CurrentVersion
          CurrentBuildNumber    REG_SZ    26100
          DisplayVersion    REG_SZ    24H2
          ProductName    REG_SZ    Windows 10 Pro
          UBR    REG_DWORD    0xc7a
    EOS
  end

  # Stands in for `cmd.exe`, which answers the registry query and `ver`.
  sig { params(registry: String, version: String).void }
  def install_cmd_exe(registry, version: "Microsoft Windows [Version 10.0.19045.5487]")
    bin = mktmpdir
    (bin/"registry.txt").write(registry)
    (bin/"cmd.exe").write <<~SH
      #!/bin/sh
      case "$3" in
        reg) /bin/cat "#{bin}/registry.txt" ;;
        ver) printf '\\r\\n#{version}\\r\\n' ;;
      esac
    SH
    (bin/"cmd.exe").chmod 0755
    stub_const("ORIGINAL_PATHS", [bin])
  end

  describe "::host_glibc_version" do
    it "is the system glibc version" do
      allow(OS::Linux::Glibc).to receive(:system_version).and_return(Version.new("2.39"))

      expect(system_config.host_glibc_version).to eq(Version.new("2.39"))
    end

    it "is N/A when the system glibc version is unknown" do
      allow(OS::Linux::Glibc).to receive(:system_version).and_return(Version::NULL)

      expect(system_config.host_glibc_version).to eq("N/A")
    end
  end

  describe "::host_libstdcxx_version" do
    it "is the system libstdc++ version" do
      allow(OS::Linux::Libstdcxx).to receive(:system_version).and_return(Version.new("6.0.33"))

      expect(system_config.host_libstdcxx_version).to eq(Version.new("6.0.33"))
    end

    it "is N/A when the system libstdc++ version is unknown" do
      allow(OS::Linux::Libstdcxx).to receive(:system_version).and_return(Version::NULL)

      expect(system_config.host_libstdcxx_version).to eq("N/A")
    end
  end

  describe "::host_gcc_version" do
    sig { params(version_output: String).void }
    def install_host_gcc(version_output)
      gcc = mktmpdir/"gcc"
      gcc.write("#!/bin/sh\necho '#{version_output}'\n")
      gcc.chmod 0755
      allow(DevelopmentTools).to receive(:host_gcc_path).and_return(gcc)
    end

    it "is the version the host GCC reports" do
      install_host_gcc("gcc (Ubuntu 13.3.0-6ubuntu2~24.04) 13.3.0")

      expect(system_config.host_gcc_version).to eq("13.3.0")
    end

    it "is N/A when the host GCC reports no version" do
      install_host_gcc("gcc: fatal error: no input files")

      expect(system_config.host_gcc_version).to eq("N/A")
    end

    it "is N/A without a host GCC" do
      allow(DevelopmentTools).to receive(:host_gcc_path).and_return(mktmpdir/"gcc")

      expect(system_config.host_gcc_version).to eq("N/A")
    end
  end

  describe "::formula_linked_version" do
    it "is N/A when formulae can be loaded from neither the API nor the core tap" do
      ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
      allow(CoreTap.instance).to receive(:installed?).and_return(false)
      installed_glibc = instance_double(Formula, any_installed_version: PkgVersion.parse("2.39"))
      allow(Formulary).to receive(:factory).with("glibc").and_return(installed_glibc)

      expect(system_config.formula_linked_version("glibc")).to eq("N/A")
    end
  end

  describe "::windows_version" do
    it "is nil outside WSL" do
      allow(OS).to receive(:wsl?).and_return(false)

      expect(described_class.windows_version).to be_nil
    end

    context "when running under WSL" do
      before { allow(OS).to receive(:wsl?).and_return(true) }

      it "describes Windows 11 from the registry of a build that still calls itself Windows 10" do
        install_cmd_exe(windows_11_registry)

        expect(described_class.windows_version).to eq("Windows 11 Pro (24H2) [26100.3194]")
      end

      it "omits a release that the registry does not name" do
        install_cmd_exe(<<~EOS)
          ProductName    REG_SZ    Windows 10 Home
          CurrentBuildNumber    REG_SZ    19045
        EOS

        expect(described_class.windows_version).to eq("Windows 10 Home [19045]")
      end

      it "falls back to the version that cmd.exe reports" do
        install_cmd_exe("ERROR: The system was unable to find the specified registry key or value.\r\n")

        expect(described_class.windows_version).to eq("Microsoft Windows [Version 10.0.19045.5487]")
      end
    end
  end

  describe "::linux_config" do
    sig { returns(String) }
    def linux_config
      out = StringIO.new
      system_config.linux_config(out)
      out.string
    end

    before do
      allow(Utils).to receive(:safe_popen_read).with("uname", "-mors")
                                               .and_return("Linux 5.15.167.4-microsoft-standard-WSL2 x86_64\n")
      allow(Sandbox::Landlock).to receive(:kernel_abi_version).and_return(6)
      allow(OS::Linux).to receive(:os_version).and_return("Ubuntu 24.04.1 LTS (noble)")
      allow(OS).to receive_messages(wsl?: true, kernel_version: Version.new("5.15.167.4-microsoft-standard-WSL2"))
      allow(OS::Linux::Glibc).to receive(:system_version).and_return(Version.new("2.39"))
      allow(OS::Linux::Libstdcxx).to receive(:system_version).and_return(Version.new("6.0.33"))
      allow(DevelopmentTools).to receive(:host_gcc_path).and_return(mktmpdir/"gcc")
      host_ruby = instance_double(SystemCommand::Result,
                                  to_a: ["3.3.8\n", "", instance_double(Process::Status, success?: true)])
      allow(SystemCommand).to receive(:run).with("/usr/bin/ruby", any_args).and_return(host_ruby)
      allow(Formulary).to receive(:factory).and_raise(FormulaUnavailableError.new("formula"))
    end

    it "reports the WSL and Windows versions under WSL" do
      install_cmd_exe(windows_11_registry)

      expect(linux_config).to include(<<~EOS)
        Kernel: Linux 5.15.167.4-microsoft-standard-WSL2 x86_64
        Landlock ABI: 6
        OS: Ubuntu 24.04.1 LTS (noble)
        WSL: 2 (Microsoft Store)
        Windows: Windows 11 Pro (24H2) [26100.3194]
        Host glibc: 2.39
        Host libstdc++: 6.0.33
      EOS
    end

    it "omits a Windows version that cannot be determined" do
      install_cmd_exe("", version: "")

      expect(linux_config).to include("WSL: 2 (Microsoft Store)\nHost glibc: 2.39\n")
    end
  end
end
