# typed: true
# frozen_string_literal: true

require "utils/linkage"

RSpec.describe Utils do
  test_each(%w[macos linux]) do |platform|
    describe "::binary_linked_to_library?",
             needs_linux:     platform == "linux",
             needs_mac_tools: platform == "macos",
             needs_macos:     platform == "macos" do
      let(:suffix) { OS.mac? ? ".dylib" : ".so" }

      before do
        if ENV["HOMEBREW_TEST_SIMULATED_OS"]
          # macOS cannot link ELF files, so patch fixtures into what `cc` links on Linux.
          [HOMEBREW_PREFIX/"bin", HOMEBREW_PREFIX/"lib"].each(&:mkpath)
          %w[foo bar].each do |name|
            FileUtils.cp TEST_FIXTURE_DIR/"elf/libhello.so.0", HOMEBREW_PREFIX/"lib/libbrew#{name}.so"
          end
          patcher = PatchELF::Patcher.new((TEST_FIXTURE_DIR/"elf/hello").to_s)
          patcher.replace_needed("libc.so.6", "libbrewfoo.so")
          patcher.runpath = "#{HOMEBREW_PREFIX}/lib"
          patcher.save((HOMEBREW_PREFIX/"bin/brewtest").to_s)
          next
        end

        mktmpdir do |dir|
          (dir/"foo.h").write "void foo();"
          (dir/"foo.c").write <<~C
            #include <stdio.h>
            #include "foo.h"
            void foo() { printf("foo\\\\n"); }
          C
          (dir/"bar.c").write <<~C
            #include <stdio.h>
            void bar() { printf("bar\\\\n"); }
          C
          (dir/"test.c").write <<~C
            #include "foo.h"
            int main() { foo(); return 0; }
          C

          system "cc", "-c", "-fpic", (dir/"foo.c").to_s, "-o", (dir/"foo.o").to_s
          system "cc", "-c", "-fpic", (dir/"bar.c").to_s, "-o", (dir/"bar.o").to_s
          dll_flag = OS.mac? ? "-dynamiclib" : "-shared"
          (HOMEBREW_PREFIX/"lib").mkdir
          system "cc", dll_flag, "-o", "#{HOMEBREW_PREFIX}/lib/libbrewfoo#{suffix}", (dir/"foo.o").to_s
          system "cc", dll_flag, "-o", "#{HOMEBREW_PREFIX}/lib/libbrewbar#{suffix}", (dir/"bar.o").to_s
          rpath_flag = "-Wl,-rpath,#{HOMEBREW_PREFIX}/lib" if OS.linux?
          system "cc", "-o", dir/"brewtest", dir/"test.c", *rpath_flag, "-L#{HOMEBREW_PREFIX/"lib"}", "-lbrewfoo"
          (HOMEBREW_PREFIX/"bin").install dir/"brewtest"
        end
      end

      it "returns true if the binary is linked to the library" do
        result = described_class.binary_linked_to_library?(HOMEBREW_PREFIX/"bin/brewtest",
                                                           HOMEBREW_PREFIX/"lib/libbrewfoo#{suffix}")
        expect(result).to be true
      end

      it "returns false if the binary is not linked to the library" do
        result = described_class.binary_linked_to_library?(HOMEBREW_PREFIX/"bin/brewtest",
                                                           HOMEBREW_PREFIX/"lib/libbrewbar#{suffix}")
        expect(result).to be false
      end

      it "can check if the binary is linked to a non-brew library" do
        non_brew_library = "/usr/lib/libtest#{suffix}"
        shim = OS.mac? ? MachOShim : ELFShim
        allow_any_instance_of(shim).to receive(:dynamically_linked_libraries).and_return([non_brew_library])
        result = described_class.binary_linked_to_library?(HOMEBREW_PREFIX/"bin/brewtest", non_brew_library)
        expect(result).to be true
      end
    end
  end
end
