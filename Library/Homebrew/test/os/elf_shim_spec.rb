# typed: true
# frozen_string_literal: true

require "os/linux/elf"

# These examples only read files, so they also run on macOS and in generic OS mode.
RSpec.describe ELFShim do
  let(:elf_dir) { TEST_FIXTURE_DIR/"elf" }

  # Mixes the shim into a `Pathname` class, as `Pathname.activate_extensions!` does on Linux.
  def elf(path) = Class.new(Pathname).include(described_class).new(path)

  def text_file
    path = mktmpdir/"text"
    path.write("not an ELF file")
    elf(path)
  end

  # A copy of a 64-bit little-endian fixture with one 16-bit ELF header field replaced.
  def elf_with_header_field(offset, value)
    path = mktmpdir/"hello"
    FileUtils.cp elf_dir/"hello", path
    File.binwrite(path, [value].pack("v"), offset)
    elf(path)
  end

  # The machine type is the 16-bit field at offset 0x12 of the ELF header.
  def elf_for_machine(machine) = elf_with_header_field(0x12, machine)

  describe "#arch" do
    # Machine types from the ELF specification; 0x16 is IBM S/390, which Homebrew does not know.
    test_each_hash({ 0x03 => :i386, 0x3E => :x86_64, 0x14 => :ppc32, 0x15 => :ppc64, 0x28 => :arm, 0xB7 => :arm64,
                     0x16 => :dunno }) do |machine, arch|
      it "is #{arch} for ELF machine type #{machine}" do
        expect(elf_for_machine(machine).arch).to eq(arch)
      end
    end

    it "is unknown for a file that is not an ELF file" do
      expect(text_file.arch).to eq(:dunno)
    end
  end

  describe "#arch_compatible?" do
    it "only accepts an ELF file for the wanted architecture" do
      hello = elf(elf_dir/"hello")

      expect([hello.arch_compatible?(:x86_64), hello.arch_compatible?(:arm64)]).to eq([true, false])
    end

    it "treats little-endian and big-endian 64-bit PowerPC alike" do
      powerpc64 = 0x15

      expect(elf_for_machine(powerpc64).arch_compatible?(:ppc64le)).to be(true)
    end

    it "accepts any file that is not an ELF file" do
      expect(text_file.arch_compatible?(:arm64)).to be(true)
    end
  end

  describe "#elf_type" do
    it "is unknown for an ELF file that is neither an executable nor a shared library" do
      type_offset = 0x10
      relocatable_object = 1

      expect(elf_with_header_field(type_offset, relocatable_object).elf_type).to eq(:dunno)
    end
  end

  describe "#rpaths" do
    it "lists each entry of the runtime search path, if there is one" do
      expect([elf(elf_dir/"libx_arm32.so.2").rpaths, elf(elf_dir/"hello").rpaths])
        .to eq([["/opt/a/lib", "$ORIGIN/../lib"], []])
    end
  end

  describe "#patch!" do
    it "leaves the file alone when there is nothing to change" do
      require "patchelf"
      expect(PatchELF::Patcher).not_to receive(:new)

      elf(elf_dir/"hello").patch!
    end
  end

  describe "metadata" do
    # Makes the dynamic section of a 64-bit little-endian ELF file claim to end after the file does.
    def overstate_dynamic_section_size(path)
      data = path.binread
      program_header_offset = data.unpack1("@32Q<")
      program_header_size, program_header_count = data.unpack("@54vv")
      pt_dynamic = 2
      dynamic_header_offset = program_header_offset.step(by: program_header_size)
                                                   .first(program_header_count)
                                                   .find { |offset| data.unpack1("@#{offset}V") == pt_dynamic }
      file_size_field_offset = 32
      File.binwrite(path, [data.bytesize].pack("Q<"), dynamic_header_offset + file_size_field_offset)
    end

    it "is still read from a dynamic library whose dynamic section is cut short" do
      path = mktmpdir/"libforty.so.0"
      FileUtils.cp elf_dir/"libforty.so.0", path
      overstate_dynamic_section_size(path)

      expect(elf(path)).to have_attributes(dynamic_elf?: true, dylib_id: "forty.o", rpath: "runpath",
                                           interpreter: nil)
    end
  end
end
