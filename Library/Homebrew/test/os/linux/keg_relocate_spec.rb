# typed: strict
# frozen_string_literal: true

require "keg"

RSpec.describe Keg do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(keg_path) }

  sig { returns(Pathname) }
  def keg_path = HOMEBREW_CELLAR/"a/1.0"

  # Copies an ELF fixture into the keg, optionally linking it to another library instead of the C library.
  sig { params(fixture: String, relative_path: String, linked_library: T.nilable(String)).returns(Pathname) }
  def install_elf(fixture, relative_path, linked_library: nil)
    file = keg_path/relative_path
    file.dirname.mkpath
    FileUtils.cp TEST_FIXTURE_DIR/"elf/#{fixture}", file
    if linked_library
      require "patchelf"
      patcher = PatchELF::Patcher.new(file.to_s)
      patcher.replace_needed("libc.so.6", linked_library)
      patcher.save
    end
    file
  end

  before { keg_path.mkpath }

  describe "#relocate_dynamic_linkage" do
    sig { returns(T::Array[Pathname]) }
    def relocate_to_locations = keg.relocate_dynamic_linkage(keg.prepare_relocation_to_locations.freeze)

    sig { returns(Pathname) }
    def install_loader
      ld_so = HOMEBREW_PREFIX/"lib/ld.so"
      ld_so.dirname.mkpath
      FileUtils.touch ld_so
      ld_so
    end

    test_each(%w[glibc glibc@2.17 glibc@2.13]) do |name|
      it "keeps #{name}'s own interpreter when another loader is installed" do
        glibc = HOMEBREW_CELLAR/name/"1.0"
        (glibc/"bin").mkpath
        locale = glibc/"bin/locale"
        FileUtils.cp TEST_FIXTURE_DIR/"elf/hello", locale
        install_loader
        glibc_keg = described_class.new(glibc)
        original = locale.binread

        glibc_keg.relocate_dynamic_linkage(glibc_keg.prepare_relocation_to_locations.freeze,
                                           files: [Pathname("bin/locale")])

        expect(locale.binread).to eq(original)
      end
    end

    it "points a system interpreter at Homebrew's dynamic linker when that is installed" do
      executable = install_elf("hello", "bin/hello")
      ld_so = install_loader

      expect([relocate_to_locations, ELFPathname.wrap(executable).interpreter])
        .to eq([[Pathname("bin/hello")], ld_so.to_s])
    end

    it "keeps a system interpreter without Homebrew's dynamic linker" do
      executable = install_elf("hello", "bin/hello")

      expect([relocate_to_locations, ELFPathname.wrap(executable).interpreter])
        .to eq([[], "/lib64/ld-linux-x86-64.so.2"])
    end

    it "does not give a binary without an interpreter Homebrew's dynamic linker" do
      static_pie = install_elf("static_pie", "bin/static_pie")
      install_loader

      expect([relocate_to_locations, ELFPathname.wrap(static_pie).interpreter]).to eq([[], nil])
    end
  end

  describe "#detect_cxx_stdlibs" do
    before do
      # The host's libraries must not decide how the fixtures' libraries are named.
      allow(OS::Linux::Ld).to receive_messages(library_paths: [], system_dirs: [])
      install_elf("libhello.so.0", "lib/libhello.so.0", linked_library: "libstdc++.so.6")
      install_elf("hello", "bin/hello", linked_library: "libc++.so.1")
      install_elf("static_no_phdrs", "bin/static")
    end

    it "finds the C++ standard libraries that the keg's binaries link to" do
      expect(keg.detect_cxx_stdlibs).to contain_exactly(:libcxx, :libstdcxx)
    end

    it "can leave out executables" do
      expect(keg.detect_cxx_stdlibs(skip_executables: true)).to eq([:libstdcxx])
    end
  end
end
