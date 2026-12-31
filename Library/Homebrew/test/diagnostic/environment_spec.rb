# typed: strict
# frozen_string_literal: true

require "diagnostic"

RSpec.describe Homebrew::Diagnostic::Checks do
  subject(:checks) { described_class.new }

  describe "#none_string" do
    it "is the placeholder shown for an empty list" do
      expect(checks.none_string).to eq("<NONE>")
    end
  end

  describe "#build_error_checks" do
    it "includes the supported configuration checks" do
      expect(checks.build_error_checks).to include("check_homebrew_prefix", "check_for_third_party_homebrew")
    end
  end

  describe "#__check_stray_files" do
    sig { returns(Pathname) }
    let(:dir) { mktmpdir }

    it "lists unexpected files, ignoring allowed files, symlinks and directories" do
      FileUtils.touch [dir/"libstray.dylib", dir/"libfuse.2.dylib"]
      FileUtils.ln_s dir/"libstray.dylib", dir/"liblinked.dylib"
      (dir/"libdirectory.dylib").mkpath

      expect(checks.__check_stray_files(dir.to_s, "*.dylib", ["libfuse.*.dylib"], "dylibs")&.to_s).to eq <<~EOS.rstrip
        Files in #{dir} may affect Homebrew builds. If a build fails,
        check which software installed these files before moving or removing them.

        Unexpected dylibs:
          #{dir}/libstray.dylib
      EOS
    end

    it "accepts a directory with only allowed files" do
      FileUtils.touch dir/"libfuse.2.dylib"

      expect(checks.__check_stray_files(dir.to_s, "*.dylib", ["libfuse.*.dylib"], "dylibs")).to be_nil
    end

    it "summarises nested files by their top-level directory when not verbose" do
      (dir/"stray").mkpath
      FileUtils.touch [dir/"stray/first.h", dir/"stray/second.h", dir/"top.h"]

      expect(described_class.new(verbose: false).__check_stray_files(dir.to_s, "**/*.h", [], "header files")&.text)
        .to end_with("Unexpected header files:\n  #{dir}/stray/*\n  #{dir}/top.h\n")
    end
  end

  describe "#check_tmpdir_sticky_bit" do
    sig { returns(Pathname) }
    let(:temp) { mktmpdir }

    before do
      temp.chmod 0777
      stub_const("HOMEBREW_TEMP", temp)
    end

    it "explains how to set the sticky bit on a world-writable temporary directory" do
      expect(checks.check_tmpdir_sticky_bit).to have_attributes(
        text:        "#{temp} is world-writable but does not have the sticky bit set.\n",
        remediation: have_attributes(commands: ["sudo chmod +t #{temp}"]),
      )
    end

    it "accepts a world-writable temporary directory with the sticky bit" do
      temp.chmod 01777

      expect(checks.check_tmpdir_sticky_bit).to be_nil
    end
  end

  describe "#check_user_path_3" do
    it "accepts Homebrew's sbin in the PATH" do
      sbin = HOMEBREW_PREFIX/"sbin"
      (sbin/"tool").mkpath
      stub_const("ORIGINAL_PATHS", [HOMEBREW_PREFIX/"bin", sbin])

      expect(checks.check_user_path_3).to be_nil
    end
  end

  describe "#check_for_other_frameworks" do
    it "lists the frameworks that can break CMake builds" do
      allow(File).to receive(:exist?).and_call_original
      { "expat" => false, "libexpat" => true, "libcurl" => true }.each do |name, exists|
        allow(File).to receive(:exist?).with("/Library/Frameworks/#{name}.framework").and_return(exists)
      end

      expect(checks.check_for_other_frameworks&.to_s).to eq <<~EOS.rstrip
        Some frameworks can be picked up by CMake's build system and will likely
        cause the build to fail.

        To compile CMake, you may wish to move these out of the way:
          /Library/Frameworks/libexpat.framework
          /Library/Frameworks/libcurl.framework
      EOS
    end
  end

  describe "#check_for_pydistutils_cfg_in_home" do
    it "reports a .pydistutils.cfg in the home directory" do
      home = mktmpdir
      FileUtils.touch home/".pydistutils.cfg"
      ENV["HOME"] = home.to_s

      expect(checks.check_for_pydistutils_cfg_in_home).to have_attributes(
        text:  start_with("A '.pydistutils.cfg' file was found in $HOME, which may cause Python\nbuilds to fail."),
        links: ["https://bugs.python.org/issue6138", "https://bugs.python.org/issue4655"],
      )
    end
  end

  describe "#__check_linked_brew!" do
    sig { returns(Formula) }
    let(:testball) { formula("testball", url: "https://brew.sh/testball-1.0.tar.gz") }

    sig { returns(Pathname) }
    def tool = testball.prefix/"bin/tool"

    before do
      tool.dirname.mkpath
      FileUtils.touch tool
    end

    it "is true when a file of the formula is linked into the prefix" do
      (HOMEBREW_PREFIX/"bin").mkpath
      FileUtils.ln_s tool, HOMEBREW_PREFIX/"bin/tool"

      expect(checks.__check_linked_brew!(testball)).to be(true)
    end

    it "is false when no file of the formula is linked into the prefix" do
      expect(checks.__check_linked_brew!(testball)).to be(false)
    end
  end
end
