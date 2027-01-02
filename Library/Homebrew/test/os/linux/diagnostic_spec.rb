# typed: true
# frozen_string_literal: true

require "diagnostic"
require "sandbox"

RSpec.describe OS::Linux::Diagnostic::Checks do
  subject(:checks) { Homebrew::Diagnostic::Checks.new }

  before do
    allow(OS::Linux).to receive(:inside_docker?).and_return(false)
  end

  specify "#check_supported_architecture" do
    allow(Hardware::CPU).to receive(:type).and_return(:arm64)

    expect(checks.check_supported_architecture&.to_s)
      .to match(/Your CPU architecture .+ is not supported/)
  end

  specify "#check_glibc_minimum_version" do
    allow(OS::Linux::Glibc).to receive(:below_minimum_version?).and_return(true)

    expect(checks.check_glibc_minimum_version&.to_s)
      .to match(/Your system glibc .+ is too old/)
  end

  specify "#check_glibc_next_version" do
    allow(OS).to receive(:const_get).with(:LINUX_GLIBC_NEXT_CI_VERSION).and_return("2.39")
    allow(OS::Linux::Glibc).to receive_messages(below_ci_version?: false, system_version: Version.new("2.35"))
    allow(ENV).to receive(:[]).and_return(nil)

    expect(checks.check_glibc_next_version&.to_s)
      .to match("Your system glibc 2.35 is older than 2.39")
  end

  specify "#check_kernel_minimum_version" do
    allow(OS::Linux::Kernel).to receive(:below_minimum_version?).and_return(true)

    expect(checks.check_kernel_minimum_version&.to_s)
      .to match(/Your Linux kernel .+ is too old/)
  end

  specify "#check_for_installed_developer_tools explains system build tools" do
    allow(DevelopmentTools).to receive(:installed?).and_return(false)

    expect(checks.check_for_installed_developer_tools&.to_s)
      .to include(
        "No developer tools installed.",
        "Install a system C compiler and the standard development tools",
        "https://docs.brew.sh/Homebrew-on-Linux#requirements",
      )
  end

  describe ".custom_installation_instructions" do
    it "points at brew install gcc" do
      expect(DevelopmentTools.custom_installation_instructions).to include("brew install gcc")
    end
  end

  describe "#fatal_preinstall_checks" do
    it "only lists checks that can be run" do
      expect(checks.fatal_preinstall_checks).to include("check_access_directories")
        .and all(satisfy { |check| checks.respond_to?(check) })
    end
  end

  specify "#fatal_build_from_source_checks" do
    expect(checks.fatal_build_from_source_checks).not_to include("check_linux_sandbox")
  end

  specify "#check_linux_sandbox returns nil when Linux sandboxing is disabled", :aggregate_failures do
    expect(Sandbox).not_to receive(:failure_reason)
    allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(false)

    expect(checks.check_linux_sandbox&.to_s).to be_nil
  end

  specify "#check_linux_sandbox returns nil when the Linux sandbox is available", :aggregate_failures do
    allow(Sandbox).to receive(:state).and_return(:available)
    expect(Sandbox).not_to receive(:failure_reason)

    with_env(HOMEBREW_NO_SANDBOX_LINUX: nil) do
      expect(checks.check_linux_sandbox&.to_s).to be_nil
    end
  end

  specify "#check_linux_sandbox returns nil inside Docker outside GitHub Actions", :aggregate_failures do
    allow(OS::Linux).to receive(:inside_docker?).and_return(true)
    expect(Sandbox).not_to receive(:state)

    with_env(GITHUB_ACTIONS: nil, HOMEBREW_NO_SANDBOX_LINUX: nil) do
      expect(checks.check_linux_sandbox&.to_s).to be_nil
    end
  end

  specify "#check_linux_sandbox describes unsupported Landlock" do
    allow(Sandbox).to receive_messages(
      state:          :unsupported,
      failure_reason: "Landlock is not supported by this Linux kernel.",
    )

    ENV["HOMEBREW_NO_SANDBOX_LINUX"] = nil
    message = checks.check_linux_sandbox&.to_s

    expect(message)
      .to include(
        "Landlock is not supported by this Linux kernel.",
        "Homebrew's Linux sandbox requires a kernel with Landlock enabled.",
        "Upgrade to a Linux kernel with Landlock enabled.",
      )
  end

  specify "#check_linux_sandbox describes missing Fiddle", :aggregate_failures do
    allow(Sandbox).to receive_messages(
      state:          :missing_fiddle,
      failure_reason: "Landlock requires Ruby's bundled Fiddle library.",
    )

    ENV["HOMEBREW_NO_SANDBOX_LINUX"] = nil
    message = checks.check_linux_sandbox&.to_s

    expect(message)
      .to include(
        "Landlock requires Ruby's bundled Fiddle library.",
        "Run Homebrew with its vendored Ruby, which includes Fiddle.",
      )
    expect(message).not_to include("kernel with Landlock")
  end

  specify "#check_linux_sandbox describes unavailable Landlock inside Docker on GitHub Actions" do
    allow(OS::Linux).to receive(:inside_docker?).and_return(true)
    allow(Sandbox).to receive_messages(
      state:          :disabled,
      failure_reason: "Landlock is disabled by this Linux kernel.",
    )

    with_env(GITHUB_ACTIONS: "true", HOMEBREW_NO_SANDBOX_LINUX: nil) do
      expect(checks.check_linux_sandbox&.to_s).to include("Landlock is disabled by this Linux kernel.")
    end
  end

  specify "#check_for_symlinked_home" do
    allow(File).to receive(:symlink?).with("/home").and_return(true)

    expect(checks.check_for_symlinked_home&.to_s)
      .to include("Your /home directory is a symlink")
  end

  describe "#check_tmpdir_sticky_bit" do
    it "also explains how to use a temporary directory of your own" do
      world_writable = mktmpdir
      world_writable.chmod 0777
      stub_const("HOMEBREW_TEMP", world_writable)

      expect(checks.check_tmpdir_sticky_bit).to have_attributes(
        remediation: have_attributes(text: a_string_including("sudo chmod +t #{world_writable}",
                                                              "install -d -m 1755 ~/tmp")),
      )
    end
  end

  describe "#check_cask_software_versions" do
    it "also shows the Linux version" do
      allow(OS::Linux).to receive(:os_version).and_return("Ubuntu 24.04.1 LTS (noble)")

      expect { checks.check_cask_software_versions }
        .to output(/^==> Linux\nUbuntu 24\.04\.1 LTS \(noble\)\n/).to_stdout
    end
  end

  describe "#check_tmpdir_executable" do
    it "accepts a temporary directory that can run programs" do
      expect(checks.check_tmpdir_executable).to be_nil
    end

    it "explains how to move a temporary directory that cannot run programs" do
      allow(Tempfile).to receive(:create).with(%w[homebrew_check_tmpdir_executable .sh], HOMEBREW_TEMP)
                                         .and_return(false)

      expect(checks.check_tmpdir_executable).to have_attributes(
        text:        "The directory #{HOMEBREW_TEMP} does not permit executing\n" \
                     "programs. It is likely mounted as \"noexec\".\n",
        remediation: have_attributes(
          commands: ["export HOMEBREW_TEMP=~/tmp",
                     "echo 'export HOMEBREW_TEMP=~/tmp' >> #{Utils::Shell.profile_redirect_target}"],
        ),
      )
    end
  end

  describe "#check_umask_not_zero" do
    it "accepts a restrictive umask" do
      allow(File).to receive(:umask).and_return(0022)

      expect(checks.check_umask_not_zero).to be_nil
    end

    it "explains how to stop creating world-writable directories" do
      allow(File).to receive(:umask).and_return(0)

      expect(checks.check_umask_not_zero).to have_attributes(
        text:        "umask is currently set to 000. Directories created by Homebrew cannot\nbe world-writable.\n",
        remediation: have_attributes(commands: ["echo 'umask 002' >> #{Utils::Shell.profile_redirect_target}"]),
      )
    end
  end

  describe "#check_glibc_version" do
    before do
      allow(OS::Linux::Glibc).to receive_messages(below_ci_version?: true, system_version: Version.new("2.35"))
    end

    it "warns that a newer glibc will be installed" do
      expect(checks.check_glibc_version).to have_attributes(
        text: <<~EOS,
          Your system glibc 2.35 is too old.
          Homebrew will install a newer version automatically.
        EOS
        tier: 2,
      )
    end

    it "is skipped when testing glibc" do
      ENV["HOMEBREW_GLIBC_TESTING"] = "1"

      expect(checks.check_glibc_version).to be_nil
    end

    it "accepts the glibc used in CI" do
      allow(OS::Linux::Glibc).to receive(:below_ci_version?).and_return(false)

      expect(checks.check_glibc_version).to be_nil
    end
  end

  describe "#check_linuxbrew_core" do
    before { ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1" }

    it "rejects a core tap that still tracks linuxbrew-core" do
      allow(CoreTap.instance).to receive(:linuxbrew_core?).and_return(true)

      expect(checks.check_linuxbrew_core&.text).to start_with("Your Linux core repository is still linuxbrew-core.\n")
    end

    it "accepts a core tap that tracks homebrew-core" do
      allow(CoreTap.instance).to receive(:linuxbrew_core?).and_return(false)

      expect(checks.check_linuxbrew_core).to be_nil
    end
  end

  describe "#check_linuxbrew_bottle_domain" do
    it "rejects a bottle domain that still names Linuxbrew" do
      ENV["HOMEBREW_BOTTLE_DOMAIN"] = "https://linuxbrew.bintray.com/bottles"

      expect(checks.check_linuxbrew_bottle_domain&.text)
        .to eq('Your `$HOMEBREW_BOTTLE_DOMAIN` still contains "linuxbrew".')
    end

    it "accepts the default bottle domain" do
      ENV.delete("HOMEBREW_BOTTLE_DOMAIN")

      expect(checks.check_linuxbrew_bottle_domain).to be_nil
    end
  end

  describe "#check_gcc_dependent_linkage" do
    let(:gcc_library_path) { "#{HOMEBREW_PREFIX}/opt/gcc/lib/gcc" }

    def gcc_dependent(name, rpath: nil, tap: nil)
      dependent = formula(name, tap:) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/#{name}-1.0.tar.gz"
        depends_on "gcc"
      end
      return dependent if rpath.nil?

      binary = dependent.prefix/"bin/hello"
      binary.dirname.mkpath
      FileUtils.cp TEST_FIXTURE_DIR/"elf/hello_with_rpath", binary
      ELFPathname.wrap(binary).patch!(rpath:)
      dependent
    end

    before { stub_formula_loader(formula("gcc", url: "https://brew.sh/gcc-15.1.0.tar.gz")) }

    it "reports core formulae that only link to a versioned GCC library path" do
      allow(Formula).to receive(:installed).and_return([gcc_dependent("versioned", rpath: "#{gcc_library_path}/15")])

      expect(checks.check_gcc_dependent_linkage).to have_attributes(
        text:        "Formulae which link to GCC through a versioned path were found. These formulae\n" \
                     "are prone to breaking when GCC is updated.\n",
        remediation: have_attributes(commands: ["brew reinstall versioned"]),
      )
    end

    it "accepts formulae that also link to the current GCC library path" do
      rpath = "#{gcc_library_path}/15:#{gcc_library_path}/current"
      allow(Formula).to receive(:installed).and_return([gcc_dependent("current", rpath:)])

      expect(checks.check_gcc_dependent_linkage).to be_nil
    end

    it "skips GCC dependents that are not installed" do
      allow(Formula).to receive(:installed).and_return([gcc_dependent("missing")])

      expect(checks.check_gcc_dependent_linkage).to be_nil
    end

    it "ignores formulae from other taps" do
      dependent = gcc_dependent("tapped", rpath: "#{gcc_library_path}/15", tap: Tap.fetch("homebrew/foo"))
      allow(Formula).to receive(:installed).and_return([dependent])

      expect(checks.check_gcc_dependent_linkage).to be_nil
    end

    it "ignores formulae whose dependencies cannot be loaded" do
      dependent = gcc_dependent("unloadable", rpath: "#{gcc_library_path}/15")
      allow(dependent).to receive(:recursive_dependencies)
        .and_raise(TapFormulaUnavailableError.new(Tap.fetch("homebrew/foo"), "gcc"))
      allow(Formula).to receive(:installed).and_return([dependent])

      expect(checks.check_gcc_dependent_linkage).to be_nil
    end
  end
end
