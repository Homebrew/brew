# typed: true
# frozen_string_literal: true

RSpec.describe MachOShim do
  context "with Sorbet runtime" do
    let(:command_result) do
      ruby = <<~RUBY
        ENV.delete("HOMEBREW_SORBET_RUNTIME")

        require "os/mac/mach"
        Pathname.prepend(MachOShim)
        Pathname.new("test")

        abort "MachO is not defined" unless Object.const_defined?(:MachO)
      RUBY

      Open3.capture3(
        { "HOMEBREW_SORBET_RUNTIME" => "1" },
        *HOMEBREW_RUBY_EXEC_ARGS,
        "-I", $LOAD_PATH.join(File::PATH_SEPARATOR),
        "-rpathname", "-rstandalone/sorbet", "-e", ruby
      )
    end

    specify "loads MachO before Pathname initialisation", :integration_test do
      _, stderr, status = command_result
      expect(status).to be_success, stderr
    end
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

  describe "#delete_rpath" do
    specify "returns nil without rewriting the binary when no rpath matches" do
      pn = dylib_path("x86_64")
      contents = pn.read
      expect([pn.delete_rpath("/nonexistent", strict: false), pn.read]).to match([be_nil, eq(contents)])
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
