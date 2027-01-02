# typed: true
# frozen_string_literal: true

require "macho"

RSpec.describe MachOShim do
  specify "Sorbet runtime loads MachO before Pathname initialisation", :integration_test do
    ruby = <<~RUBY
      ENV.delete("HOMEBREW_SORBET_RUNTIME")

      require "os/mac/mach"
      Pathname.prepend(MachOShim)
      Pathname.new("test")

      abort "MachO is not defined" unless Object.const_defined?(:MachO)
    RUBY

    _, stderr, status = Open3.capture3(
      { "HOMEBREW_SORBET_RUNTIME" => "1" },
      *HOMEBREW_RUBY_EXEC_ARGS,
      "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
      "-rpathname", "-rstandalone/sorbet", "-e", ruby
    )

    expect(status).to be_success, stderr
  end

  sig { params(arch: Symbol, type: T.nilable(Symbol)).returns(RSpec::Matchers::BuiltIn::HaveAttributes) }
  def mach_o_attributes(arch, type)
    have_attributes(
      arch:               arch,
      universal?:         arch == :universal,
      i386?:              arch == :i386,
      x86_64?:            arch == :x86_64,
      ppc7400?:           false,
      ppc64?:             false,
      dylib?:             type == :dylib,
      mach_o_executable?: type == :executable,
      mach_o_bundle?:     type == :bundle,
    )
  end

  describe "Pathname tests" do
    test_each([
      ["mach/fat.dylib", :universal, :dylib],
      ["mach/i386.dylib", :i386, :dylib],
      ["mach/x86_64.dylib", :x86_64, :dylib],
      ["mach/a.out", :universal, :executable],
      ["mach/fat.bundle", :universal, :bundle],
      ["mach/i386.bundle", :i386, :bundle],
      ["mach/x86_64.bundle", :x86_64, :bundle],
      ["tarballs/testball-0.1.tbz", :dunno, nil],
    ]) do |file, arch, type|
      it "identifies the architecture and file type of #{file}" do
        expect(MachOPathname.wrap("#{TEST_FIXTURE_DIR}/#{file}")).to mach_o_attributes(arch, type)
      end

      it "does not treat #{file} as a text executable" do
        expect(Utils::Path.text_executable?(TEST_FIXTURE_DIR/file)).to be(false)
      end
    end
  end

  describe "#initialize" do
    it "lets a Pathname class that includes the shim read Mach-O data" do
      mach_o_pathname = Class.new(Pathname)
      mach_o_pathname.include(described_class)

      expect(mach_o_pathname.new("#{TEST_FIXTURE_DIR}/mach/x86_64.dylib")).to mach_o_attributes(:x86_64, :dylib)
    end
  end

  describe "Mach-O headers" do
    sig { params(cputype: Integer, cpusubtype: Integer, filetype: Integer).returns(MachOShim) }
    def mach_o_with_header(cputype, cpusubtype, filetype)
      path = mktmpdir/"header"
      load_command_count = load_commands_size = flags = 0
      path.binwrite([MachO::Headers::MH_MAGIC, cputype, cpusubtype, filetype,
                     load_command_count, load_commands_size, flags].pack("V*"))
      MachOPathname.wrap(path)
    end

    it "identifies a PowerPC object file" do
      pn = mach_o_with_header(MachO::Headers::CPU_TYPE_POWERPC, MachO::Headers::CPU_SUBTYPE_POWERPC_ALL,
                              MachO::Headers::MH_OBJECT)

      expect(pn).to have_attributes(arch: :ppc7400, ppc7400?: true, dylib?: false,
                                    mach_o_executable?: false, mach_o_bundle?: false)
    end

    it "does not name the architecture of an arm64_32 dylib" do
      pn = mach_o_with_header(MachO::Headers::CPU_TYPE_ARM64_32, MachO::Headers::CPU_SUBTYPE_ARM64_32_V8,
                              MachO::Headers::MH_DYLIB)

      expect(pn).to mach_o_attributes(:dunno, :dylib)
    end

    context "with an unrecognised CPU type" do
      let(:pn) { mach_o_with_header(0x00ffffff, 0, MachO::Headers::MH_DYLIB) }

      it "reports the file and finds no architectures for non-developers", :aggregate_failures do
        ENV.delete("HOMEBREW_DEVELOPER")

        archs = T.let(nil, T.nilable(T::Array[Symbol]))
        expect { archs = pn.archs }.to output(/Failed to read Mach-O binary: #{Regexp.escape(pn.to_s)}/).to_stderr
        expect(archs).to eq([])
      end

      it "raises the parse error for developers" do
        ENV["HOMEBREW_DEVELOPER"] = "1"

        expect { pn.archs }.to raise_error(MachO::CPUTypeError).and output(/Failed to read Mach-O binary/).to_stderr
      end
    end
  end

  describe "#delete_rpath" do
    specify "returns nil without rewriting the binary when no rpath matches" do
      pn = dylib_path("x86_64")
      contents = pn.read
      expect([pn.delete_rpath("/nonexistent", strict: false), pn.read]).to match([be_nil, eq(contents)])
    end
  end

  describe "a dylib with rpaths" do
    let(:dylib) do
      path = mktmpdir/"libtest.dylib"
      FileUtils.cp dylib_path("x86_64"), path
      ["@loader_path/deps", "/opt/rpath"].each { |rpath| MachO::Tools.add_rpath(path.to_s, rpath) }
      MachOPathname.wrap(path)
    end

    describe "#delete_rpath" do
      it "deletes the rpath from the file and returns it" do
        expect([dylib.delete_rpath("/opt/rpath"), MachO.open(dylib.to_s).rpaths])
          .to eq(["/opt/rpath", ["@loader_path/deps"]])
      end

      it "matches an rpath by the location it resolves to" do
        expect(dylib.delete_rpath("#{dylib.dirname}/deps")).to eq("@loader_path/deps")
      end
    end

    describe "#save_changes" do
      it "writes the edits made with write: false" do
        dylib.delete_rpath("/opt/rpath", write: false)
        unsaved_rpaths = MachO.open(dylib.to_s).rpaths
        dylib.save_changes

        expect([unsaved_rpaths, MachO.open(dylib.to_s).rpaths])
          .to eq([["@loader_path/deps", "/opt/rpath"], ["@loader_path/deps"]])
      end
    end

    describe "#change_rpath" do
      it "replaces the rpath in the file" do
        dylib.change_rpath("/opt/rpath", "/usr/rpath")

        expect(MachO.open(dylib.to_s).rpaths).to eq(["@loader_path/deps", "/usr/rpath"])
      end
    end

    describe "#change_dylib_id" do
      it "replaces the dylib ID in the file" do
        dylib.change_dylib_id("@rpath/libtest.dylib")

        expect(MachO.open(dylib.to_s).dylib_id).to eq("@rpath/libtest.dylib")
      end
    end

    describe "#resolve_variable_name" do
      it "resolves @loader_path to the directory of the file" do
        expect(dylib.resolve_variable_name("@loader_path/../lib/libfoo.dylib"))
          .to eq("#{dylib.dirname.parent}/lib/libfoo.dylib")
      end

      it "resolves @executable_path to the directory of an executable" do
        executable = MachOPathname.wrap(TEST_FIXTURE_DIR/"mach/a.out")

        expect(executable.resolve_variable_name("@executable_path/libfoo.dylib"))
          .to eq("#{TEST_FIXTURE_DIR}/mach/libfoo.dylib")
      end

      it "keeps @executable_path for a file that is not an executable" do
        expect(dylib.resolve_variable_name("@executable_path/libfoo.dylib")).to eq("@executable_path/libfoo.dylib")
      end

      it "resolves @rpath to the rpath that contains the library" do
        FileUtils.mkdir dylib.dirname/"deps"
        FileUtils.touch dylib.dirname/"deps/libdep.dylib"

        expect(dylib.resolve_variable_name("@rpath/libdep.dylib")).to eq("#{dylib.dirname}/deps/libdep.dylib")
      end

      it "keeps @rpath when no rpath contains the library" do
        expect(dylib.resolve_variable_name("@rpath/libmissing.dylib")).to eq("@rpath/libmissing.dylib")
      end
    end
  end

  describe "text executables" do
    let(:pn) { MachOPathname.wrap(HOMEBREW_PREFIX/"an_executable") }

    after { pn.unlink }

    test_each([["#!/bin/sh", true], ["#! /usr/bin/perl -w", true], [" #!", false]]) do |contents, executable|
      it "checks the shebang in #{contents.inspect}" do
        pn.write contents
        expect(Utils::Path.text_executable?(Pathname(pn.to_path))).to be(executable)
      end

      it "finds no Mach-O architectures in #{contents.inspect}" do
        pn.write contents
        expect(pn).to mach_o_attributes(:dunno, nil).and have_attributes(archs: [])
      end
    end
  end
end
