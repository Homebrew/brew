# typed: true
# frozen_string_literal: true

require "extend/pathname"

RSpec.describe Pathname do
  let(:elf_dir) { ELFPathname.wrap("#{TEST_FIXTURE_DIR}/elf") }
  let(:sho) { ELFPathname.wrap(elf_dir/"libforty.so.0") }
  let(:exec) { ELFPathname.wrap(elf_dir/"hello_with_rpath") }

  def patch_elfs
    mktmpdir do |tmp_dir|
      %w[c.elf].each do |elf|
        FileUtils.cp(elf_dir/elf, tmp_dir/elf)
        yield ELFPathname.wrap(tmp_dir/elf)
      end
    end
  end

  describe "#interpreter" do
    it "returns interpreter" do
      expect([exec.interpreter, sho.interpreter]).to match(["/lib64/ld-linux-x86-64.so.2", be_nil])
    end
  end

  describe "#pie?" do
    context "with a static position-independent executable" do
      it "is true" do
        expect(ELFPathname.wrap(elf_dir/"static_pie").pie?).to be true
      end
    end

    context "with an executable that lacks the flag" do
      it "is false" do
        expect(exec.pie?).to be false
      end
    end
  end

  describe "#rpath" do
    it "returns rpath", :aggregate_failures do
      expect(sho.rpath).to eq "runpath"
      expect(exec.rpath).to eq "@@HOMEBREW_PREFIX@@/lib"
      expect(ELFPathname.wrap(elf_dir/"libhello.so.0").rpath).to be_nil
    end
  end

  describe "#section_names" do
    it "returns section names" do
      expect(exec.section_names).to include(".dynamic")
    end
  end

  describe "metadata" do
    it "is read without patchelf.rb" do
      expect(exec).not_to receive(:patchelf_patcher)
      exec.rpath
    end

    it "is read with patchelf.rb when the header can't hold the program header count" do
      mktmpdir do |tmp_dir|
        path = tmp_dir/exec.basename
        FileUtils.cp(exec, path)
        program_header_count_offset = 0x38
        program_header_count_in_first_section = 0xffff
        File.binwrite(path, [program_header_count_in_first_section].pack("v"), program_header_count_offset)
        elf = ELFPathname.wrap(path)
        expect(elf).to receive(:patchelf_patcher).and_call_original
        elf.rpath
      end
    end

    it "is read from a 32-bit little-endian library" do
      lib = ELFPathname.wrap(elf_dir/"libx_arm32.so.2")
      expect([lib.dylib_id, lib.rpath, lib.dynamically_linked_libraries])
        .to eq ["libx.so.2", "/opt/a/lib:$ORIGIN/../lib", ["libdep.so.1"]]
    end

    it "is read from a 64-bit big-endian executable" do
      exe = ELFPathname.wrap(elf_dir/"exe_s390x")
      expect([exe.interpreter, exe.rpath, exe.pie?]).to eq ["/lib/ld-test-loader.so.1", "/opt/exe/lib", true]
    end

    it "reads a file without program headers as not dynamic" do
      expect(ELFPathname.wrap(elf_dir/"static_no_phdrs").dynamic_elf?).to be false
    end
  end

  describe "#dynamically_linked_libraries" do
    let(:system_dir) { mktmpdir }
    let(:configured_dir) { mktmpdir }

    # Installs a library that satisfies the fixtures' dependency on the C library.
    def install_libc(directory)
      directory.mkpath
      FileUtils.cp elf_dir/"libhello.so.0", directory/"libc.so.6"
      (directory/"libc.so.6").to_s
    end

    # A copy of a fixture that also asks the dynamic linker to ignore the default library directories.
    def library_with_nodeflib
      dt_flags_1 = 0x6ffffffb
      df_1_pie = 0x08000000
      df_1_nodeflib = 0x800
      library = mktmpdir/"libhello.so.0"
      FileUtils.cp elf_dir/"libhello.so.0", library
      contents = File.binread(library)
      contents[[dt_flags_1, df_1_pie].pack("Q<Q<")] = [dt_flags_1, df_1_pie | df_1_nodeflib].pack("Q<Q<")
      File.binwrite(library, contents)
      ELFPathname.wrap(library)
    end

    before do
      allow(OS::Linux::Ld).to receive_messages(library_paths: [configured_dir.to_s], system_dirs: [system_dir.to_s])
    end

    it "finds a library in the dynamic linker's system directories when it is nowhere else" do
      system_libc = install_libc(system_dir)

      expect(ELFPathname.wrap(elf_dir/"hello").dynamically_linked_libraries).to eq([system_libc])
    end

    it "prefers the directories configured for the dynamic linker to its system directories" do
      install_libc(system_dir)
      configured_libc = install_libc(configured_dir)

      expect(ELFPathname.wrap(elf_dir/"hello").dynamically_linked_libraries).to eq([configured_libc])
    end

    context "when the binary asks the dynamic linker to ignore the default library directories" do
      it "skips configured directories inside the system directories" do
        install_libc(system_dir/"nested")
        configured_libc = install_libc(configured_dir)
        allow(OS::Linux::Ld).to receive(:library_paths).and_return([(system_dir/"nested").to_s, configured_dir.to_s])

        expect(library_with_nodeflib.dynamically_linked_libraries).to eq([configured_libc])
      end

      it "does not search the system directories" do
        install_libc(system_dir)

        expect(library_with_nodeflib.dynamically_linked_libraries).to eq(["libc.so.6"])
      end
    end
  end

  describe "#patch!" do
    let(:placeholder_prefix) { "@@HOMEBREW_PREFIX@@" }
    let(:prefixes) do
      ["/home/dwarf", "/home/linuxbrew/.linuxbrew",
       "/home/organized/very organized/litter/more organized than/your words can describe"].map do |prefix|
        ELFPathname.wrap(prefix)
      end
    end

    # file is copied as modified_elf to avoid caching issues
    it "only interpreter" do
      prefixes.each do |new_prefix|
        patch_elfs do |elf|
          interpreter = elf.interpreter.gsub(placeholder_prefix, new_prefix)
          elf.patch!(interpreter:)

          modified_elf = ELFPathname.wrap(elf.dirname/"mod.#{elf.basename}")
          FileUtils.cp(elf, modified_elf.to_path)
          expect(modified_elf).to have_attributes(interpreter: eq(interpreter), rpath: "@@HOMEBREW_PREFIX@@/lib")
        end
      end
    end

    it "only rpath" do
      prefixes.each do |new_prefix|
        patch_elfs do |elf|
          rpath = elf.rpath.gsub(placeholder_prefix, new_prefix)
          elf.patch!(rpath:)

          modified_elf = ELFPathname.wrap(elf.dirname/"mod.#{elf.basename}")
          FileUtils.cp(elf, modified_elf.to_path)
          expect(modified_elf).to have_attributes(interpreter: "@@HOMEBREW_PREFIX@@/lib/ld.so", rpath: eq(rpath))
        end
      end
    end

    it "both" do
      prefixes.each do |new_prefix|
        patch_elfs do |elf|
          interpreter = elf.interpreter.gsub(placeholder_prefix, new_prefix)
          rpath = elf.rpath.gsub(placeholder_prefix, new_prefix)
          elf.patch!(interpreter:, rpath:)

          modified_elf = ELFPathname.wrap(elf.dirname/"mod.#{elf.basename}")
          FileUtils.cp(elf, modified_elf.to_path)
          expect(modified_elf).to have_attributes(interpreter: eq(interpreter), rpath: eq(rpath))
        end
      end
    end
  end
end
