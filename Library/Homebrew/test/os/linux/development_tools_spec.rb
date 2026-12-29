# typed: strict
# frozen_string_literal: true

require "development_tools"

RSpec.describe DevelopmentTools do
  describe "::locate" do
    # `locate` remembers each tool for the rest of the process, so every example asks for another one.
    sig { params(tool: String, directories: String).returns(T::Array[Pathname]) }
    def install_tool(tool, *directories)
      directories.map do |directory|
        path = HOMEBREW_PREFIX/directory/tool
        path.dirname.mkpath
        path.write("#!/bin/sh\n")
        path.chmod 0755
        path
      end
    end

    context "when the host needs Homebrew's build formulae" do
      before { allow(described_class).to receive(:needs_build_formulae?).and_return(true) }

      it "prefers a tool from Homebrew's binutils" do
        binutils_tool, = install_tool("brew-test-binutils-tool", "opt/binutils/bin", "opt/glibc/bin", "bin")

        expect(described_class.locate("brew-test-binutils-tool")).to eq(binutils_tool)
      end

      it "prefers a tool from Homebrew's glibc to one that is merely linked" do
        glibc_tool, = install_tool("brew-test-glibc-tool", "opt/glibc/bin", "bin")

        expect(described_class.locate("brew-test-glibc-tool")).to eq(glibc_tool)
      end
    end

    context "when the host does not need Homebrew's build formulae" do
      before { allow(described_class).to receive(:needs_build_formulae?).and_return(false) }

      it "uses the linked tool rather than the ones from binutils and glibc" do
        linked_tool = install_tool("brew-test-linked-tool", "opt/binutils/bin", "opt/glibc/bin", "bin").last

        expect(described_class.locate("brew-test-linked-tool")).to eq(linked_tool)
      end
    end
  end

  describe "::host_gcc_path" do
    it "prefers the versioned GCC that Homebrew builds with when the host has it" do
      # `/usr/bin/env` stands in for a versioned compiler: unlike `/usr/bin/gcc-<version>`, every host has it.
      stub_const("OS::LINUX_PREFERRED_GCC_COMPILER_FORMULA", "env")

      expect(described_class.host_gcc_path).to eq(Pathname("/usr/bin/env"))
    end

    it "falls back to the unversioned GCC" do
      stub_const("OS::LINUX_PREFERRED_GCC_COMPILER_FORMULA", "gcc@0")

      expect(described_class.host_gcc_path).to eq(Pathname("/usr/bin/gcc"))
    end
  end
end
