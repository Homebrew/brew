# typed: strict
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  subject(:checks) { described_class.new }

  describe "#check_cask_software_versions" do
    it "shows the Homebrew version" do
      allow(File).to receive(:executable?).and_call_original
      allow(File).to receive(:executable?).with("/usr/bin/csrutil").and_return(false)

      expect { checks.check_cask_software_versions }
        .to output(/\A==> Homebrew Version\n#{Regexp.escape(HOMEBREW_VERSION)}\n/o).to_stdout
    end
  end

  describe "#check_cask_install_location" do
    it "lists legacy brew-cask installs, newest first" do
      legacy_installs = %w[0.50.0 0.60.1].map { |version| HOMEBREW_CELLAR/"brew-cask"/version }
      legacy_installs.each(&:mkpath)

      expect(checks.check_cask_install_location&.to_s).to eq <<~EOS.rstrip
        Legacy installs at:
          #{HOMEBREW_CELLAR}/brew-cask/0.60.1
          #{HOMEBREW_CELLAR}/brew-cask/0.50.0

        Run `brew uninstall --force brew-cask`.
      EOS
    end

    it "accepts a Cellar without brew-cask" do
      expect(checks.check_cask_install_location).to be_nil
    end
  end

  describe "#check_cask_taps", :no_api do
    sig { returns(CoreCaskTap) }
    def cask_tap = CoreCaskTap.instance

    before do
      %w[first second].each do |token|
        cask_path = cask_tap.new_cask_path(token)
        cask_path.dirname.mkpath
        cask_path.write("cask \"#{token}\" do\n  version \"1.0\"\nend\n")
      end
    end

    it "shows the number of casks in each tap that has any" do
      expect { checks.check_cask_taps }
        .to output("==> Cask Taps:\n#{cask_tap.path} (2 casks)\n").to_stdout
    end

    it "reports taps whose casks cannot be read" do
      allow(cask_tap).to receive(:cask_files).and_raise(Errno::EACCES)

      expect(checks.check_cask_taps&.to_s).to eq("Unable to read from cask tap: #{cask_tap.path}")
    end
  end

  describe "#check_cask_load_path" do
    it "shows the load path with the home directory abbreviated" do
      ENV["HOME"] = HOMEBREW_LIBRARY_PATH.to_s

      expect { checks.check_cask_load_path }.to output(/\A==> \$LOAD_PATHS\n(?:.*\n)*~\n/).to_stdout
    end
  end

  describe "#check_cask_environment_variables" do
    it "shows the variables that affect casks in name order, quoted for a shell" do
      ENV["HOMEBREW_CASK_OPTS"] = "--appdir=~/My Apps"
      ENV["LC_ALL"] = "en_GB.UTF-8"
      ENV["SHELL"] = "/bin/zsh"
      quoted = ['HOMEBREW_CASK_OPTS="--appdir\\=~/My\\ Apps"', 'LC_ALL="en_GB.UTF-8"', 'SHELL="/bin/zsh"']
      in_name_order = quoted.map { |variable| "(?:.*\n)*#{Regexp.escape(variable)}\n" }.join

      expect { checks.check_cask_environment_variables }
        .to output(/\A==> Cask Environment Variables:\n#{in_name_order}/).to_stdout
    end

    it "omits variables that are not set" do
      ENV.delete("HOMEBREW_CASK_OPTS")

      expect { checks.check_cask_environment_variables }.not_to output(/HOMEBREW_CASK_OPTS/).to_stdout
    end
  end

  describe "#check_cask_xattr" do
    sig { params(stderr: String, success: T::Boolean).void }
    def stub_xattr(stderr: "", success: false)
      result = instance_double(SystemCommand::Result, stderr:,
                                                      status: instance_double(Process::Status, success?: success))
      allow(SystemCommand).to receive(:run).with("/usr/bin/xattr", hash_including(args: ["-h"])).and_return(result)
    end

    sig { params(version: String).void }
    def stub_system_python(version)
      allow(Utils).to receive(:popen_read).with("/usr/bin/python", "--version", err: :out).and_return(version)
    end

    before do
      allow(Cask::Quarantine).to receive(:available?).and_return(true)
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with("/usr/bin/xattr").and_return(true)
    end

    it "does not run xattr when quarantine is unavailable" do
      allow(Cask::Quarantine).to receive(:available?).and_return(false)
      expect(SystemCommand).not_to receive(:run)

      checks.check_cask_xattr
    end

    it "reports a missing xattr" do
      allow(File).to receive(:exist?).with("/usr/bin/xattr").and_return(false)

      expect(checks.check_cask_xattr&.to_s).to eq("Unable to find `xattr`.")
    end

    it "accepts a working xattr" do
      stub_xattr(success: true)

      expect(checks.check_cask_xattr).to be_nil
    end

    it "explains how to reinstall setuptools for the system Python 2.7" do
      stub_xattr(stderr: "ImportError: No module named pkg_resources\n")
      stub_system_python("Python 2.7.16\n")

      expect(checks.check_cask_xattr&.to_s).to eq <<~EOS.rstrip
        Your Python installation has a broken version of setuptools.

        To fix this, reinstall macOS or run:
          sudo /usr/bin/python -m pip install -I setuptools
      EOS
    end

    it "explains how to select Python 2.7 when another system Python lacks pkg_resources" do
      stub_xattr(stderr: "ImportError: No module named pkg_resources\n")
      stub_system_python("Python 2.6.9\n")

      expect(checks.check_cask_xattr&.to_s).to eq <<~EOS.rstrip
        The system Python version is wrong.

        To fix this, run:
          defaults write com.apple.versioner.python Version 2.7
      EOS
    end

    it "reports a Python installation that cannot find xattr" do
      stub_xattr(stderr: "pkg_resources.DistributionNotFound: xattr==0.6.4\n")

      expect(checks.check_cask_xattr&.to_s).to eq("Your Python installation is unable to find `xattr`.")
    end

    it "reports the last line of any other xattr error" do
      stub_xattr(stderr: "Traceback (most recent call last):\nOSError: something else\n")

      expect(checks.check_cask_xattr&.to_s).to eq("unknown xattr error: OSError: something else")
    end
  end

  describe "#check_deprecated_cask_taps" do
    it "explains how to untap deprecated cask taps" do
      taps = { "caskroom/versions" => "caskroom", "phinze/cask" => "phinze", "homebrew/cask" => "homebrew" }
             .map { |name, user| instance_double(Tap, name:, user:) }
      allow(Tap).to receive(:each).and_yield(taps.fetch(0)).and_yield(taps.fetch(1)).and_yield(taps.fetch(2))

      expect(checks.check_deprecated_cask_taps&.to_s).to eq <<~EOS.rstrip
        You have the following deprecated Cask taps installed:
          caskroom/versions
          phinze/cask

        Please remove it by running:
          brew untap caskroom/versions phinze/cask
      EOS
    end
  end

  describe "#check_for_duplicate_casks" do
    it "says to use full names when the taps of casks that shadow core casks are in use" do
      ENV.delete("HOMEBREW_TEST_BOT")
      tap = instance_double(Tap, name: "user/repo", core_tap?: false, core_cask_tap?: false, official?: false,
                                 cask_tokens: ["user/repo/testcask"])
      allow(Tap).to receive(:installed).and_return([tap])
      allow(CoreCaskTap.instance).to receive(:cask_tokens).and_return(["testcask"])
      allow(Cask::Caskroom).to receive(:casks).and_return([instance_double(Cask::Cask, tap:)])

      expect(checks.check_for_duplicate_casks&.to_s).to eq <<~EOS.rstrip
        The following casks have the same name as core casks:
          user/repo/testcask

        Their taps are in use, so you must use these full names throughout Homebrew.
      EOS
    end
  end
end
