# typed: true
# frozen_string_literal: true

require "keg_relocate"

RSpec.describe Keg do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(dir) }

  sig { returns(Pathname) }
  def dir = HOMEBREW_CELLAR/"foo/1.0.0"
  sig { returns(Pathname) }
  def newdir = HOMEBREW_CELLAR/"foo"
  let(:padded_prefix) do
    padding = "/" * (dir.to_s.bytesize - newdir.to_s.bytesize)
    "#{newdir}#{padding}"
  end

  def binary_file = dir/"file.bin"

  before do
    dir.mkpath
    allow(keg).to receive(:codesign_patched_binaries)
  end

  def setup_binary_file
    binary_file.atomic_write <<~EOS
      \x00#{dir}\x00
    EOS
  end

  describe "#relocate_build_prefix" do
    context "with binary files" do
      let(:old_prefix_matches) { Set.new }

      before do
        setup_binary_file

        keg.relocate_build_prefix(keg, dir, newdir)

        keg.each_unique_file_matching(dir) { |file| old_prefix_matches << file }
      end

      specify "replaces the prefix", :aggregate_failures do
        expect(old_prefix_matches.size).to eq 0

        new_prefix_matches = Set.new
        keg.each_unique_file_matching(newdir) { |file| new_prefix_matches << file }

        expect(new_prefix_matches.size).to eq 1
      end
    end

    specify "replace prefix in recorded files" do
      setup_binary_file

      keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("file.bin")])

      expect(binary_file.binread).to eq "\x00#{padded_prefix}\x00\n"
    end

    specify "leaves a binary untouched when patching would change its size", :aggregate_failures do
      setup_binary_file
      original = binary_file.binread
      allow(described_class).to receive(:replace_prefix_preserving_length).and_return(newdir.to_s)

      expect { keg.relocate_build_prefix(keg, dir, newdir) }
        .to raise_error(RuntimeError, /Patching failed!  Original and patched binary sizes do not match\./)
      expect(binary_file.binread).to eq(original)
    end

    specify "replaces every occurrence in every string" do
      binary_file.atomic_write "\x00#{dir}/a:#{dir}/b\x00#{dir}/c\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread)
        .to eq "\x00#{padded_prefix}/a:#{padded_prefix}/b\x00#{padded_prefix}/c\x00"
    end

    specify "keeps module paths read using compiled-in lengths usable" do
      module_path = "#{dir}/opt/perl/lib/perl5/5.44"
      binary_file.atomic_write "\x00#{module_path}\x00"
      (newdir/"opt/perl/lib/perl5/5.44").mkpath
      (newdir/"opt/perl/lib/perl5/5.44/strict.pm").write "1;\n"

      keg.relocate_build_prefix(keg, dir, newdir)

      module_dir = File.binread(binary_file, module_path.bytesize, 1)
      expect(File.read("#{module_dir}/strict.pm")).to eq "1;\n"
    end

    specify "replaces an equal-length prefix without padding" do
      binary_file.atomic_write "\x00#{dir}/lib\x00suffix\x00"
      new_prefix = newdir.to_s.ljust(dir.to_s.bytesize, "x")

      keg.relocate_build_prefix(keg, dir, new_prefix)

      expect(binary_file.binread).to eq "\x00#{new_prefix}/lib\x00suffix\x00"
    end

    specify "patches hardlinks once and keeps them linked", :aggregate_failures do
      setup_binary_file
      hardlink = dir/"hardlink.bin"
      FileUtils.ln binary_file, hardlink

      patched = keg.relocate_build_prefix(keg, dir, newdir)

      expect(patched).to contain_exactly(Pathname("file.bin"), Pathname("hardlink.bin"))
      expect(hardlink.stat.ino).to eq binary_file.stat.ino
      expect(hardlink.binread).to include newdir.to_s
    end

    specify "patches every name of a hardlinked file recorded once in metadata", :aggregate_failures do
      setup_binary_file
      hardlink = dir/"hardlink.bin"
      FileUtils.ln binary_file, hardlink

      patched = keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("file.bin")])

      expect(patched).to contain_exactly(Pathname("file.bin"), Pathname("hardlink.bin"))
      expect(hardlink.stat.ino).to eq binary_file.stat.ino
      expect(hardlink.binread).to include newdir.to_s
    end

    specify "ignores recorded paths that escape the keg" do
      outside = dir.parent/"escape.bin"
      outside.atomic_write "\x00#{dir}\x00"

      keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("../escape.bin"), outside])

      expect(outside.binread).to include dir.to_s
    end

    specify "leaves sharballs untouched" do
      binary_file.atomic_write "#!/bin/sh\n\x00#{dir}\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread).to include dir.to_s
    end

    specify "refuses a longer prefix before touching any file", :aggregate_failures do
      setup_binary_file
      original = binary_file.binread

      expect { keg.relocate_build_prefix(keg, newdir, dir) }.to raise_error(ArgumentError, /longer/)
      expect(binary_file.binread).to eq original
    end

    specify "only re-signs patched Mach-O files" do
      setup_binary_file
      dylib = dir/"lib.dylib"
      dylib.binwrite((TEST_FIXTURE_DIR/"mach/x86_64.dylib").binread + "\0#{dir}\0")

      expect(keg).to receive(:codesign_patched_binaries).with([dylib])

      keg.relocate_build_prefix(keg, dir, newdir)
    end

    def member(name, data)
      header = [name, data.bytesize.to_s].pack("A16x32A10")
      padding = "\n" if data.bytesize.odd?
      "#{header}`\n#{data}#{padding}".b
    end

    context "with a static library containing ELF objects" do
      before { require "elftools" }

      # The last byte of an instruction precedes the literal in glibc's tzfile.o.
      sig { params(contents: String, flags: Integer, width: Integer).returns(String) }
      def object(contents, flags: ELFTools::Constants::SHF::SHF_STRINGS, width: 1)
        header_size = ELFTools::Structs::ELF_Ehdr.num_bytes(elf_class: 64, endian: :little)
        section_size = ELFTools::Structs::ELF_Shdr.num_bytes(elf_class: 64, endian: :little)
        header = [ELFTools::Constants::ET::ET_REL, ELFTools::Constants::EM::EM_AARCH64, 1, header_size,
                  header_size, section_size, 2].pack("v2Vx16Q<x4vx4v2x2")
        offset = header_size + (2 * section_size) + 1
        section = [ELFTools::Constants::SHT::SHT_PROGBITS, flags, offset, contents.bytesize, width]
                  .pack("x4VQ<x8Q<2x16Q<")
        "\x7fELF\x02\x01\x01".b.ljust(16, "\0") + header + ("\0" * section_size) + section + "\x94".b + contents
      end

      it "patches the first string in a byte string section after instructions" do
        tzfile = member("tzfile.o/", object("#{dir}/etc/localtime\0"))
        archive = "!<arch>\n#{tzfile}"
        binary_file.binwrite(archive)

        keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("file.bin")])

        expect(binary_file.binread).to eq archive.gsub(dir.to_s, padded_prefix)
      end

      it "ignores other sections, unterminated strings and malformed objects" do
        data = member("data.o/", object("#{dir}/etc\0", flags: 0))
        wide = member("wide.o/", object("#{dir}/etc\0", width: 4))
        unterminated = member("bad.o/", object("#{dir}/etc"))
        malformed = member("junk.o/", "\x7fELF\x02\x01\x94#{dir}/etc\0".b)
        archive = "!<arch>\n#{data}#{wide}#{unterminated}#{malformed}"
        binary_file.binwrite(archive)

        keg.relocate_build_prefix(keg, dir, newdir)

        expect(binary_file.binread).to eq archive
      end
    end

    context "with a static library containing Mach-O objects" do
      # A single section immediately after a non-UTF-8 instruction byte.
      def object(contents, type: :S_CSTRING_LITERALS)
        require "macho"

        command = MachO::LoadCommands::LOAD_COMMAND_CONSTANTS.fetch(:LC_SEGMENT_64)
        size = MachO::LoadCommands::SegmentCommand64.bytesize + MachO::Sections::Section64.bytesize
        header = [MachO::Headers::MH_MAGIC_64, MachO::Headers::CPU_TYPE_ARM64, 0, MachO::Headers::MH_OBJECT,
                  1, size, 0, 0].pack("V*")
        offset = header.bytesize + size
        segment = [command, size, offset, contents.bytesize + 1, 1].pack("V2x32Q<2x8Vx4")
        section = ["__cstring", "__TEXT", contents.bytesize, offset + 1, MachO::Sections::SECTION_TYPES.fetch(type)]
                  .pack("a16a16x8Q<Vx12Vx12")
        header + segment + section + "\x94".b + contents
      end

      it "patches the first literal after instructions with short and extended member names" do
        first = member("foo.o", object("#{dir}/etc\0"))
        second = member("#1/8", ["second.o", object("#{dir}/lib\0")].join)
        archive = "!<arch>\n#{member("/", "index")}#{first}#{second}"
        binary_file.binwrite(archive)

        keg.relocate_build_prefix(keg, dir, newdir)

        expect(binary_file.binread).to eq archive.gsub(dir.to_s, padded_prefix)
      end

      it "ignores untyped data, unterminated literals, malformed objects and invalid members" do
        data = member("data.o", object("#{dir}/lib\0", type: :S_REGULAR))
        unterminated = member("bad.o", object("#{dir}/lib"))
        malformed = member("junk.o", [MachO::Headers::MH_MAGIC_64].pack("V") + "\x94#{dir}/lib\0".b)
        invalid = member("#1/9999", "\x94#{dir}/lib\0".b)
        archive = "!<arch>\n#{data}#{unterminated}#{malformed}#{invalid}"
        binary_file.binwrite(archive)

        keg.relocate_build_prefix(keg, dir, newdir)

        expect(binary_file.binread).to eq archive
      end
    end

    context "with glibc's dynamic linker" do
      def dir = HOMEBREW_CELLAR/"glibc/2.39_3"

      let(:loader) { dir/"lib/ld-linux-x86-64.so.2" }
      let(:old_prefix) { "/home/linuxbrew/.linuxbrew" }
      let(:system_dir) { "#{old_prefix}/Cellar/glibc/2.39_3/lib/" }

      sig { params(data: String).void }
      def write_loader(data)
        require "elftools"

        loader.dirname.mkpath
        binary = (TEST_FIXTURE_DIR/"elf/libhello.so.0").binread
        elf = ELFTools::ELFFile.new(StringIO.new(binary + data))
        elf.header.e_phnum = 0 # The loader has no interpreter of its own.
        rodata = elf.section_by_name(".rodata").header
        rodata.sh_offset = binary.bytesize
        rodata.sh_size = data.bytesize
        elf.save(loader.to_s)
      end

      it "relocates the diagnostic system directory immediately after the CPU table" do
        write_loader("\x80\x01#{system_dir}\0".b)
        original = loader.binread

        keg.relocate_build_prefix(keg, old_prefix, "/home/linuxbrew",
                                  files: [loader.relative_path_from(dir)])

        expect(loader.binread).to eq original.sub(".linuxbrew", "/" * ".linuxbrew".length)
      end

      it "leaves other binary data and paths outside the read-only section alone" do
        write_loader("\x80\x01#{system_dir}\0\x80\x01#{system_dir}other\0\x80\x01#{system_dir}".b)
        loader.open("ab") { |f| f.write("\0\x80\x01#{system_dir}\0".b) }
        original = loader.binread

        keg.relocate_build_prefix(keg, old_prefix, "/home/linuxbrew/.relocated")

        expect(loader.binread).to eq original.sub(".linuxbrew", ".relocated")
      end
    end

    context "with an ELF executable" do
      let(:elf) { dir/"program" }

      before do
        require "patchelf"
        require "elftools"

        FileUtils.cp TEST_FIXTURE_DIR/"elf/hello", elf

        patcher = PatchELF::Patcher.new(elf.to_s, on_error: :silent)
        patcher.rpath = "#{dir}/lib/x"
        patcher.save(patchelf_compatible: true)
        # Point DT_RPATH into the interior `lib/x`, as a tail-merging linker does.
        value_offset = elf.open("rb") do |stream|
          dynamic = ELFTools::ELFFile.new(stream).segment_by_type(:dynamic)
          index = dynamic.tags.find_index { |tag| tag.header.d_tag.to_i == ELFTools::Constants::DT::DT_RPATH }
          dynamic.header.p_offset.to_i + (index * 16) + 8
        end
        referenced = File.binread(elf, 8, value_offset).unpack1("Q<")
        File.binwrite(elf, [referenced + dir.to_s.length + 1].pack("Q<"), value_offset)
      end

      it "relocates an interpreter immediately after binary data without moving it" do
        original = elf.binread
        interpreter = ELFTools::ELFFile.new(StringIO.new(original)).segment_by_type(:interp)
        original.setbyte(interpreter.header.p_offset.to_i - 1, 0xff)
        elf.binwrite(original)

        keg.relocate_build_prefix(keg, "/lib64", "/lib")

        expect(elf.binread).to eq original.sub("/lib64/ld-linux", "/lib///ld-linux")
      end

      specify "keeps suffix-merged references into ELF string tables valid" do
        suffix_offset = elf.binread.index("#{dir}/lib/x") + dir.to_s.length + 1

        keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("program")])

        separators = "/" * (dir.to_s.length - newdir.to_s.length + 1)
        expect([elf.binread, File.binread(elf, 6, suffix_offset)])
          .to match([include("#{newdir}#{separators}lib/x\x00"), "lib/x\x00"])
      end
    end

    specify "keeps suffix offsets after exact-prefix path list entries" do
      binary_file.atomic_write "\x00#{dir}:/lib\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread).to eq "\x00#{padded_prefix}:/lib\x00"
    end

    specify "pads every path occurrence with separators" do
      string = "#{dir}/lib:#{dir}"
      separators = "/" * (dir.to_s.length - newdir.to_s.length)

      padded = described_class.replace_prefix_preserving_length(string, dir.to_s, newdir.to_s)

      expect(padded).to eq "#{newdir}#{separators}/lib:#{newdir}#{separators}"
    end

    specify "falls back to null padding when an occurrence is not a path under the prefix" do
      string = "#{dir}-extra:#{dir}/lib"
      null_padding = "\x00" * ((dir.to_s.length - newdir.to_s.length) * 2)

      padded = described_class.replace_prefix_preserving_length(string, dir.to_s, newdir.to_s)

      expect(padded).to eq "#{newdir}-extra:#{newdir}/lib#{null_padding}"
    end

    specify "leaves prefix strings inside serialised data untouched" do
      serialised = "\x01\x1a#{dir}/lib\x02\x03"
      binary_file.atomic_write "\x00#{dir}\x00#{serialised}\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread).to eq "\x00#{padded_prefix}\x00#{serialised}\x00"
    end

    specify "replaces the prefix in strings of UTF-8 text" do
      binary_file.atomic_write "\x00Konfiguration „#{dir}/etc“ fehlt\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread).to eq "\x00Konfiguration „#{padded_prefix}/etc“ fehlt\x00".b
    end

    specify "leaves prefix strings inside long length-prefixed text untouched" do
      padding = "x" * 16 * 1024
      json = "{\"prefix\": \"#{dir}\", \"padding\": \"#{padding}\"}"
      binary_file.atomic_write "\x00#{json}\x00"

      keg.relocate_build_prefix(keg, dir, newdir)

      expect(binary_file.binread).to eq "\x00#{json}\x00"
    end

    specify "warns for each assignment skipped in an oversized binary string" do
      padding = "x" * 16 * 1024
      binary_file.binwrite("\0#{padding}\nset functions #{dir}/share\nprefix=#{dir}\n\0")

      expect { keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("file.bin")]) }
        .to output(/set functions.*file\.bin.*16384 bytes.*prefix=.*file\.bin.*16384 bytes/m).to_stderr
    end

    specify "does not rewrite recorded files without the old prefix" do
      binary_file.atomic_write "\x00unrelated\x00"
      inode = binary_file.stat.ino

      keg.relocate_build_prefix(keg, dir, newdir, files: [Pathname("file.bin")])

      expect(binary_file.stat.ino).to eq inode
    end

    specify "returns the files patched by an isolated operation" do
      payload = JSON.generate(path: dir.to_s, keg: dir.to_s, old_prefix: dir.to_s, new_prefix: newdir.to_s,
                              files: nil)
      allow(Sandbox).to receive(:isolate_operation?).and_return(true)
      allow(Sandbox).to receive(:operation).with("relocate_prefix", payload, write_paths: [dir, dir])
                                           .and_return('["file.bin"]')

      expect(keg.relocate_build_prefix(keg, dir, newdir)).to eq [Pathname("file.bin")]
    end
  end

  describe "#relocate_build_prefix with an x86-64 prefix split across movabs instructions" do
    def old_prefix = "/home/linuxbrew/.linuxbrew"
    def new_prefix = "/home/u/.b"
    let(:instructions) do
      "\x48\xb9/home/li\x48\x8b\x6c\x24\x08\x48\x89\x08" \
      "\x48\xb9nuxbrew/\x48\x89\x48\x08" \
      "\x48\xb9.linuxbr\x48\x89\x48\x10" \
      "\x48\xb9ew/etc/f\x4c\x8b\x65\x00\x48\x89\x48\x18" \
      "\x48\xb9c/fonts\x00\x48\x89\x48\x1d".b
    end
    let(:text_offset) do
      binary_file.open("rb") do |stream|
        ELFTools::ELFFile.new(stream).section_by_name(".text").header.sh_offset.to_i
      end
    end
    let(:relocated_instructions) do
      instructions.sub("/home/li", "/home/u/")
                  .sub("nuxbrew/", ".b//////")
                  .sub(".linuxbr", "////////")
                  .sub("ew/etc/f", "///etc/f")
    end

    before do
      require "elftools"

      FileUtils.cp TEST_FIXTURE_DIR/"elf/hello", binary_file
      binary_file.open("r+b") do |file|
        file.seek(text_offset)
        file.write(instructions)
      end
    end

    it "finds a split prefix when scanning a bottle" do
      matches = []
      keg.each_unique_file_matching(old_prefix, include_movabs: true) do |file|
        described_class.each_candidate_string(file, old_prefix) { |candidate| matches << candidate }
      end

      expect(matches).to include([text_offset.to_s(16), "#{old_prefix}/"])
    end

    it "relocates instruction operands without changing other bytes" do
      original = binary_file.binread

      keg.relocate_build_prefix(keg, old_prefix, new_prefix)

      expect(binary_file.binread).to eq original.sub(instructions, relocated_instructions)
    end

    it "finds split prefixes missing from older bottle metadata" do
      original = binary_file.binread

      keg.relocate_build_prefix(keg, old_prefix, new_prefix, files: [])

      expect(binary_file.binread).to eq original.sub(instructions, relocated_instructions)
    end

    context "with hardlinks" do
      let(:original) { binary_file.binread }

      before do
        binary_file.open("ab") { |file| file.write("\x00#{old_prefix}/etc/fonts\x00") }
        FileUtils.ln binary_file, dir/"hardlink.bin"
        original
      end

      it "preserves hardlinks and relocates both contiguous and split prefixes", :aggregate_failures do
        patched = keg.relocate_build_prefix(keg, old_prefix, new_prefix, files: [Pathname("file.bin")])

        expect(patched).to contain_exactly(Pathname("file.bin"), Pathname("hardlink.bin"))
        expect((dir/"hardlink.bin").stat.ino).to eq binary_file.stat.ino
        expect(binary_file.binread).to eq original.sub(instructions, relocated_instructions)
                                                  .sub(old_prefix, new_prefix.ljust(old_prefix.bytesize, "/"))
      end
    end

    it "relocates operands using extended registers" do
      original = binary_file.binread.gsub("\x48\xb9".b, "\x49\xbf".b)
      binary = original.dup

      described_class.replace_x86_64_prefix!(binary, old_prefix, new_prefix)

      expect(binary).to eq original.sub(instructions.gsub("\x48\xb9".b, "\x49\xbf".b),
                                        relocated_instructions.gsub("\x48\xb9".b, "\x49\xbf".b))
    end

    context "with intervening movabs operands" do
      before do
        binary_file.open("r+b") do |file|
          file.seek(text_offset)
          file.write(instructions.sub("nuxbrew/", "ignored!\x48\xb9nuxbrew/".b))
        end
      end

      it "does not skip them" do
        original = binary_file.binread

        keg.relocate_build_prefix(keg, old_prefix, new_prefix)

        expect(binary_file.binread).to eq original
      end
    end

    it "leaves incomplete prefixes untouched" do
      binary_file.binwrite binary_file.binread.sub(".linuxbr", ".otherbr")
      original = binary_file.binread

      keg.relocate_build_prefix(keg, old_prefix, new_prefix)

      expect(binary_file.binread).to eq original
    end

    it "leaves non-path prefixes untouched" do
      binary_file.binwrite binary_file.binread.sub("ew/etc/f", "ew-extra")
      original = binary_file.binread

      keg.relocate_build_prefix(keg, old_prefix, new_prefix)

      expect(binary_file.binread).to eq original
    end

    it "leaves an ELF binary that cannot be parsed untouched" do
      binary = "\x7fELF\x02\x01truncated".b

      expect { described_class.replace_x86_64_prefix!(binary, old_prefix, new_prefix) }
        .not_to(change { binary.dup })
    end

    context "with other ELF architectures" do
      before do
        binary_file.open("r+b") do |file|
          file.seek(18)
          file.write("\xb7\x00".b)
        end
      end

      it "leaves the binary untouched" do
        original = binary_file.binread

        keg.relocate_build_prefix(keg, old_prefix, new_prefix)

        expect(binary_file.binread).to eq original
      end
    end

    context "with instruction-like bytes outside executable sections" do
      before do
        binary_file.open("r+b") do |file|
          file.seek(text_offset)
          file.write("\x00" * instructions.bytesize)
        end
        binary_file.open("ab") { |file| file.write(instructions) }
      end

      it "leaves the bytes untouched" do
        original = binary_file.binread

        keg.relocate_build_prefix(keg, old_prefix, new_prefix)

        expect(binary_file.binread).to eq original
      end
    end
  end
end
