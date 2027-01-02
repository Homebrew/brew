# typed: true
# frozen_string_literal: true

require "keg"
require "macho"

RSpec.describe Keg do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(keg_path) }

  let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }

  include FileUtils

  describe "#mach_o_files" do
    before { (keg_path/"lib").mkpath }

    after { keg.unlink }

    it "skips hardlinks" do
      cp dylib_path("i386"), keg_path/"lib/i386.dylib"
      ln keg_path/"lib/i386.dylib", keg_path/"lib/i386_hardlink.dylib"

      keg.link
      expect(keg.mach_o_files.count).to eq(1)
    end

    it "isn't confused by symlinks" do
      cp dylib_path("i386"), keg_path/"lib/i386.dylib"
      ln keg_path/"lib/i386.dylib", keg_path/"lib/i386_hardlink.dylib"
      ln_s keg_path/"lib/i386.dylib", keg_path/"lib/i386_symlink.dylib"

      keg.link
      expect(keg.mach_o_files.count).to eq(1)
    end
  end

  describe "#delete_rpath" do
    it "reports the rpath that could not be deleted" do
      keg_path.mkpath
      file = MachOPathname.wrap(keg_path/"lib/a.dylib")
      allow(file).to receive(:delete_rpath).and_raise(MachO::MachOError)

      expect { keg.delete_rpath("/opt/rpath", file) }
        .to raise_error(MachO::MachOError)
        .and output("Error: Failed deleting rpath /opt/rpath in #{file}\n").to_stderr
    end
  end

  describe "::file_linked_libraries" do
    let(:file) { MachOPathname.wrap(keg_path/"lib/a.dylib") }

    before do
      file.dirname.mkpath
      touch file
      allow(MachOPathname).to receive(:wrap).and_return(file)
      allow(file).to receive_messages(dylib?: true, mach_o_executable?: false, mach_o_bundle?: false)
    end

    it "checks raw load-command names without resolving variable references", :aggregate_failures do
      expect(file).to receive(:dynamically_linked_libraries)
        .with(resolve_variable_references: false)
        .and_return(["@rpath/liba.dylib", "#{HOMEBREW_PREFIX}/lib/libb.dylib"])

      expect(described_class.file_linked_libraries(file, HOMEBREW_PREFIX.to_s))
        .to eq(["#{HOMEBREW_PREFIX}/lib/libb.dylib"])
    end

    it "finds none in a Mach-O file that is not linked, such as an object file" do
      allow(file).to receive(:dylib?).and_return(false)

      expect(described_class.file_linked_libraries(file, HOMEBREW_PREFIX.to_s)).to be_empty
    end
  end

  describe "#codesign_patched_binary" do
    let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }
    let(:file) { "#{keg_path}/bin/test" }

    before do
      keg_path.mkpath
      allow(MacOS).to receive(:version).and_return(MacOSVersion.new("11"))
    end

    it "signs patched binaries using ruby-macho on Apple Silicon", :aggregate_failures do
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
      expect(keg).not_to receive(:system_command).with("codesign", any_args)
      expect(SystemCommand).not_to receive(:quiet_system).with("codesign", any_args)
      expect(MachO).to receive(:codesign!).with(file)

      keg.codesign_patched_binary(file)
    end

    it "reports that ruby-macho failed to sign a binary" do
      allow(Hardware::CPU).to receive(:arm?).and_return(true)
      allow(MachO).to receive(:codesign!).and_raise(MachO::CodeSigningError, "signing failed")

      expect { keg.codesign_patched_binary(file) }
        .to output(/Failed applying an ad-hoc signature to #{Regexp.escape(file)}:\nsigning failed/).to_stderr
    end

    context "when codesign cannot seal a framework" do
      let(:version) { keg_path/"lib/Foo.framework/Versions/A" }
      let(:file) { (version/"Foo").to_s }

      before do
        (version/"_CodeSignature").mkpath
        touch version/"_CodeSignature/CodeResources"
        allow(keg).to receive(:system_command)
          .with("codesign", args: array_including("--sign", file), print_stderr: false)
          .and_return(instance_double(SystemCommand::Result, success?: false, stderr: "cannot seal resources"))
      end

      it "reports the error and falls back to ruby-macho on Apple Silicon", :aggregate_failures do
        allow(Hardware::CPU).to receive(:arm?).and_return(true)
        expect(MachO).to receive(:codesign!).with(file)

        expect { keg.codesign_patched_binary(file) }.to output(/cannot seal resources/).to_stderr
      end

      it "reports the error without signing a detached copy on Intel", :aggregate_failures do
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        expect(MachO).not_to receive(:codesign!)

        expect { keg.codesign_patched_binary(file) }.to output(/cannot seal resources/).to_stderr
      end
    end

    context "with a broken signature on Intel" do
      let(:codesign_command) do
        receive(:system_command).with("codesign", args: ["--verify", file], print_stderr: false)
                                .and_return(instance_double(SystemCommand::Result,
                                                            stderr: "#{file}: invalid signature"))
      end

      let(:verification_command) do
        receive(:quiet_system)
          .with("codesign", "--sign", "-", "--force",
                "--preserve-metadata=entitlements,requirements,flags,runtime", file)
          .and_return(true)
      end

      it "re-signs binaries using codesign", :aggregate_failures do
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        expect(MachO).not_to receive(:codesign!)
        expect(keg).to codesign_command
        expect(SystemCommand).to verification_command

        keg.codesign_patched_binary(file)
      end
    end

    context "with unsigned binaries on Intel" do
      before { allow(Hardware::CPU).to receive(:arm?).and_return(false) }

      let(:command_call) do
        receive(:system_command).with("codesign", args: ["--verify", file], print_stderr: false)
                                .and_return(instance_double(SystemCommand::Result,
                                                            stderr: "#{file}: code object is not signed at all"))
      end

      it "does not sign the binaries", :aggregate_failures do
        expect(MachO).not_to receive(:codesign!)
        expect(keg).to command_call
        expect(SystemCommand).not_to receive(:quiet_system).with("codesign", any_args)

        keg.codesign_patched_binary(file)
      end
    end

    context "when the original path rejects signing on Intel" do
      before do
        write_test_file(Pathname(file), "unsigned")
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        allow(keg).to receive(:system_command) do |_, args:, **|
          if args.first == "--verify"
            instance_double(SystemCommand::Result, stderr: "#{file}: invalid signature")
          elsif args.last == file
            instance_double(SystemCommand::Result, success?: false, stderr: "#{file}: detritus not allowed")
          else
            File.write(args.last, "signed")
            instance_double(SystemCommand::Result, success?: true)
          end
        end

        keg.codesign_patched_binary(file)
      end

      it "signs a temporary copy" do
        expect(File.read(file)).to eq("signed")
      end
    end

    context "when signing a temporary copy also fails on Intel" do
      before do
        write_test_file(Pathname(file), "unsigned")
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        allow(SystemCommand).to receive(:run).with("codesign", hash_including(args: ["--verify", file]))
                                             .and_return(instance_double(SystemCommand::Result,
                                                                         stderr: "#{file}: invalid signature"))
        allow(SystemCommand).to receive(:run).with("codesign", hash_including(args: array_including("--sign")))
                                             .and_return(instance_double(SystemCommand::Result,
                                                                         success?: false,
                                                                         stderr:   "detritus not allowed"))
      end

      it "reports the failure and keeps the original binary", :aggregate_failures do
        expect { keg.codesign_patched_binary(file) }
          .to output(/Failed applying an ad-hoc signature to #{Regexp.escape(file)}:\ndetritus not allowed/).to_stderr
        expect(File.read(file)).to eq("unsigned")
      end
    end

    context "when binary replacement fails after a successful signing retry on Intel" do
      before do
        Pathname(file).dirname.mkpath
        touch file
        allow(Hardware::CPU).to receive(:arm?).and_return(false)
        allow(SystemCommand).to receive(:quiet_system).and_return(false)
        allow(keg).to receive(:system_command).and_return(
          instance_double(SystemCommand::Result, stderr: "#{file}: invalid signature"),
          instance_double(SystemCommand::Result, success?: true),
        )
        allow(File).to receive(:rename).with(anything, file).and_raise(Errno::EACCES)
      end

      it "raises an error" do
        expect { keg.codesign_patched_binary(file) }.to raise_error(Errno::EACCES)
      end
    end
  end

  describe "#prepare_debug_symbols" do
    let(:dylib) { keg_path/"lib/libfoo.dylib" }

    before do
      dylib.dirname.mkpath
      cp dylib_path("x86_64"), dylib
    end

    it "extracts debug symbols from each Mach-O file" do
      expect(SystemCommand).to receive(:run).with("dsymutil", hash_including(args: [dylib.to_s]))
                                            .and_return(instance_double(SystemCommand::Result, success?: true))

      keg.prepare_debug_symbols
    end

    it "fails when debug symbols cannot be extracted", :aggregate_failures do
      allow(SystemCommand).to receive(:run)
        .and_return(instance_double(SystemCommand::Result, success?: false, stderr: "no debug symbols"))

      expect { keg.prepare_debug_symbols }
        .to output(/Failed to extract symbols from #{Regexp.escape(dylib.to_s)}:\nno debug symbols/).to_stderr
      expect(Homebrew).to be_failed
    end
  end

  describe "#relocate_dynamic_linkage" do
    let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }
    let(:file) { MachOPathname.wrap(keg_path/"bin/test") }
    let(:relocation) do
      relocation = Keg::Relocation.new
      relocation.add_replacement_pair(:prefix, HOMEBREW_PREFIX.to_s, Keg::PREFIX_PLACEHOLDER)
      relocation.add_replacement_pair(:cellar, HOMEBREW_CELLAR.to_s, Keg::CELLAR_PLACEHOLDER)
      relocation
    end

    before do
      file.dirname.mkpath
      touch file
      allow(Utils::Path).to receive(:ensure_writable).with(file.to_path).and_yield
      allow(file).to receive(:save_changes)
      allow(file).to receive_messages(dylib?: false, dynamically_linked_libraries: ["#{HOMEBREW_PREFIX}/lib/foo"],
                                      rpaths: [])
      allow(keg).to receive_messages(mach_o_files: [file], change_install_name: true)
      allow(keg).to receive(:codesign_patched_binaries)
    end

    after { keg.unlink }

    it "returns changed linkage files relative to the keg" do
      expect(keg.relocate_dynamic_linkage(relocation)).to eq([Pathname("bin/test")])
    end

    it "saves each changed file once and codesigns changed files together", :aggregate_failures do
      expect(file).to receive(:save_changes).once
      expect(keg).to receive(:codesign_patched_binaries).with([keg_path/"bin/test"])

      keg.relocate_dynamic_linkage(relocation)
    end

    it "codesigns saved files when relocating a later file fails", :aggregate_failures do
      failed_file = MachOPathname.wrap(keg_path/"bin/failed")
      allow(Utils::Path).to receive(:ensure_writable).with(failed_file.to_path).and_yield
      allow(failed_file).to receive_messages(dylib?: true, dylib_id: "#{HOMEBREW_PREFIX}/lib/foo")
      allow(keg).to receive(:mach_o_files).and_return([file, failed_file])
      allow(keg).to receive(:change_dylib_id).with(anything, failed_file, write: false)
                                             .and_raise(MachO::HeaderPadError.new(failed_file.to_s))

      expect(keg).to receive(:codesign_patched_binaries).with([keg_path/"bin/test"])
      expect { keg.relocate_dynamic_linkage(relocation) }.to raise_error(MachO::HeaderPadError)
    end

    it "relocates only recorded linkage files without walking the keg", :aggregate_failures do
      allow(MachOPathname).to receive(:wrap).and_return(file)
      expect(keg).not_to receive(:mach_o_files)

      expect(keg.relocate_dynamic_linkage(relocation, files: [Pathname("bin/test")])).to eq([Pathname("bin/test")])
    end
  end

  describe "#fix_dynamic_linkage" do
    let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }
    let(:file) { MachOPathname.wrap(keg_path/"bin/test") }

    before do
      file.dirname.mkpath
      touch file
      allow(Utils::Path).to receive(:ensure_writable).with(file.to_path).and_yield
      allow(file).to receive(:save_changes)
      allow(file).to receive_messages(dylib?: false, rpaths: [],
                                      dynamically_linked_libraries: ["#{Keg::PREFIX_PLACEHOLDER}/lib/foo"])
      allow(keg).to receive_messages(mach_o_files: [file], change_install_name: true)
      allow(keg).to receive(:codesign_patched_binaries)
    end

    after { keg.unlink }

    it "saves each fixed file once and codesigns fixed files together", :aggregate_failures do
      expect(file).to receive(:save_changes).once
      expect(keg).to receive(:codesign_patched_binaries).with([file])

      keg.fix_dynamic_linkage
    end

    it "codesigns saved files when fixing a later file fails", :aggregate_failures do
      failed_file = MachOPathname.wrap(keg_path/"bin/failed")
      allow(Utils::Path).to receive(:ensure_writable).with(failed_file.to_path).and_yield
      allow(failed_file).to receive_messages(dylib?: true, dylib_id: "@rpath/foo")
      allow(keg).to receive(:mach_o_files).and_return([file, failed_file])
      allow(keg).to receive(:change_dylib_id).with(anything, failed_file, write: false)
                                             .and_raise(MachO::HeaderPadError.new(failed_file.to_s))

      expect(keg).to receive(:codesign_patched_binaries).with([file])
      expect { keg.fix_dynamic_linkage }.to raise_error(MachO::HeaderPadError)
    end
  end

  describe "#relocate_build_prefix" do
    let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }
    let(:file) { keg_path/"lib/libfoo.dylib" }

    before do
      file.dirname.mkpath
      cp dylib_path("x86_64"), file
      MachOPathname.wrap(file).change_install_name("/usr/lib/libSystem.B.dylib", "/old/pfx/libSys.B.dylib")
      allow(keg).to receive(:codesign_patched_binaries)
    end

    after { keg.unlink }

    it "patches prefix strings inside load commands" do
      keg.relocate_build_prefix(keg, "/old/pfx", "/new", files: [Pathname("lib/libfoo.dylib")])

      expect(MachOPathname.wrap(file).dynamically_linked_libraries(resolve_variable_references: false))
        .to eq ["/new/////libSys.B.dylib"]
    end
  end

  describe "#codesign_patched_binaries" do
    let(:keg_path) { HOMEBREW_CELLAR/"a/1.0" }
    let(:files) { [keg_path/"bin/a", keg_path/"bin/b"] }
    let(:framework) { keg_path/"lib/Foo.framework" }

    before do
      (keg_path/"bin").mkpath
      files.each { |file| touch file }
    end

    after { keg.unlink }

    it "preserves a framework's read-only resource seal when signing a library inside it",
       :aggregate_failures, :needs_mac_tools do
      allow(Hardware::CPU).to receive_messages(arm?: true, cores: 1)
      write_test_file(framework/"Info.plist", <<~PLIST)
        <plist version="1.0"><dict>
          <key>CFBundleIdentifier</key><string>test.Foo</string>
          <key>CFBundleExecutable</key><string>Foo</string>
          <key>CFBundlePackageType</key><string>FMWK</string>
        </dict></plist>
      PLIST
      cp dylib_path("x86_64"), framework/"Foo"
      cp dylib_path("x86_64"), framework/"helper.dylib"
      SystemCommand.safe_system "codesign", "--sign", "-", framework
      resources = framework/"_CodeSignature/CodeResources"
      resources.chmod 0444

      keg.codesign_patched_binaries([framework/"Foo", framework/"helper.dylib"])

      expect(SystemCommand.quiet_system("codesign", "--verify", framework)).to be true
      expect(resources.stat.mode & 0777).to eq(0444)
    end

    it "seals nested frameworks before their parents", :aggregate_failures do
      outer = framework/"Versions/A/Foo"
      inner = outer.dirname/"Frameworks/Bar.framework/Bar"
      [outer, inner].each do |binary|
        (binary.dirname/"_CodeSignature").mkpath
        touch binary.dirname/"_CodeSignature/CodeResources"
        touch binary
      end
      expect(keg).to receive(:codesign_patched_binary).with(inner.to_s).ordered
      expect(keg).to receive(:codesign_patched_binary).with(outer.to_s).ordered

      keg.codesign_patched_binaries([outer, inner])
    end

    it "codesigns every file" do
      files.each { |file| expect(keg).to receive(:codesign_patched_binary).with(file.to_s) }

      keg.codesign_patched_binaries(files)
    end
  end
end
