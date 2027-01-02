# typed: strict
# frozen_string_literal: true

require "keg"
require "macho"

RSpec.describe Keg, :needs_macos do
  sig { returns(Keg) }
  subject(:keg) { described_class.new(keg_path) }

  sig { returns(Pathname) }
  def keg_path = HOMEBREW_CELLAR/"a/1.0"

  sig { params(fixture: String, relative_path: String).returns(Pathname) }
  def install_mach_o(fixture, relative_path)
    file = keg_path/relative_path
    file.dirname.mkpath
    FileUtils.cp TEST_FIXTURE_DIR/"mach/#{fixture}", file
    file
  end

  sig { params(file: Pathname, install_name: String).void }
  def link_to(file, install_name)
    MachO::Tools.change_install_name(file.to_s, "/usr/lib/libSystem.B.dylib", install_name)
  end

  sig { params(file: Pathname, rpaths: String).void }
  def add_rpaths(file, *rpaths)
    rpaths.each { |rpath| MachO::Tools.add_rpath(file.to_s, rpath) }
  end

  # Leaves too little room in the Mach-O header for any longer name.
  sig { params(file: Pathname).void }
  def exhaust_header_padding(file)
    %w[long-rpath-that-fills-the-header-padding-quickly r].each do |name|
      (1..).each { |index| MachO::Tools.add_rpath(file.to_s, "/#{name}/#{index}") }
    rescue MachO::ModificationError
      next
    end
  end

  sig { params(file: Pathname).returns(T::Array[String]) }
  def install_names(file) = MachOPathname.wrap(file).dynamically_linked_libraries(resolve_variable_references: false)

  sig { params(file: Pathname).returns(T::Array[String]) }
  def rpaths(file) = MachOPathname.wrap(file).rpaths(resolve_variable_references: false)

  before do
    keg_path.mkpath
    # Re-signing patched binaries is covered in keg_spec.rb.
    allow(Hardware::CPU).to receive(:arm?).and_return(true)
    allow(MachO).to receive(:codesign!)
  end

  describe "#relocate_dynamic_linkage" do
    it "replaces Cellar and prefix references with placeholders", :aggregate_failures do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      link_to(file, "#{HOMEBREW_CELLAR}/b/1.0/lib/libb.dylib")
      add_rpaths(file, "#{HOMEBREW_PREFIX}/lib")

      expect(keg.relocate_dynamic_linkage(keg.prepare_relocation_to_placeholders))
        .to eq([Pathname("lib/libfoo.dylib")])
      expect(install_names(file)).to eq(["#{Keg::CELLAR_PLACEHOLDER}/b/1.0/lib/libb.dylib"])
      expect(rpaths(file)).to eq(["#{Keg::PREFIX_PLACEHOLDER}/lib"])
    end

    it "reports the file when its header has no room for a longer rpath", :aggregate_failures do
      file = install_mach_o("x86_64.bundle", "lib/foo.bundle")
      add_rpaths(file, "#{Keg::PREFIX_PLACEHOLDER}/lib")
      exhaust_header_padding(file)

      expect { keg.relocate_dynamic_linkage(keg.prepare_relocation_to_locations) }
        .to raise_error(MachO::HeaderPadError)
        .and output(/Failed changing rpath in #{Regexp.escape(file.to_s)}/).to_stderr
    end
  end

  describe "#fix_dynamic_linkage" do
    it "points rpaths into other kegs at their opt prefix and keeps the rest" do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      kept_rpaths = ["#{keg_path}/lib", "#{HOMEBREW_PREFIX}/lib", "/opt/other/lib"]
      add_rpaths(file, "#{HOMEBREW_CELLAR}/b/1.0/lib", *kept_rpaths)

      keg.fix_dynamic_linkage

      expect(rpaths(file)).to eq(["#{HOMEBREW_PREFIX}/opt/b/lib", *kept_rpaths])
    end

    it "deletes rpaths rooted in the build directory" do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      add_rpaths(file, "#{HOMEBREW_TEMP}/build/lib", "/opt/other/lib")

      keg.fix_dynamic_linkage

      expect(rpaths(file)).to eq(["/opt/other/lib"])
    end

    it "replaces the Cellar placeholder in install names" do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      link_to(file, "#{Keg::CELLAR_PLACEHOLDER}/b/1.0/lib/libb.dylib")

      keg.fix_dynamic_linkage

      expect(install_names(file)).to eq(["#{HOMEBREW_CELLAR}/b/1.0/lib/libb.dylib"])
    end

    it "makes a library's relative install name relative to its own directory" do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      install_mach_o("x86_64.dylib", "lib/libbar.dylib")
      link_to(file, "libbar.dylib")

      keg.fix_dynamic_linkage

      expect(install_names(file)).to eq(["@loader_path/libbar.dylib"])
    end

    it "finds a library's relative install name elsewhere in the keg's lib directory" do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      install_mach_o("x86_64.dylib", "lib/nested/libbar.dylib")
      link_to(file, "libbar.dylib")

      keg.fix_dynamic_linkage

      expect(install_names(file)).to eq(["#{keg_path}/lib/nested/libbar.dylib"])
    end

    it "resolves an executable's relative install name against the keg's lib directory" do
      file = install_mach_o("a.out", "bin/tool")
      install_mach_o("x86_64.dylib", "lib/libbar.dylib")
      link_to(file, "libbar.dylib")

      keg.fix_dynamic_linkage

      expect(install_names(file)).to eq(["#{keg_path}/lib/libbar.dylib"])
    end

    it "resolves an executable's relative install name against the keg's libexec/lib directory" do
      file = install_mach_o("a.out", "bin/tool")
      install_mach_o("x86_64.dylib", "libexec/lib/libbar.dylib")
      link_to(file, "libbar.dylib")

      keg.fix_dynamic_linkage

      expect(install_names(file)).to eq(["#{keg_path}/libexec/lib/libbar.dylib"])
    end

    it "warns about and keeps an install name it cannot find in the keg", :aggregate_failures do
      file = install_mach_o("a.out", "bin/tool")
      link_to(file, "libmissing.dylib")

      expect { keg.fix_dynamic_linkage }
        .to output(/Could not fix libmissing\.dylib in #{Regexp.escape(file.to_s)}/).to_stderr
      expect(install_names(file)).to eq(["libmissing.dylib"])
    end

    it "reports the library whose header has no room for its new ID", :aggregate_failures do
      file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
      exhaust_header_padding(file)

      expect { keg.fix_dynamic_linkage }
        .to raise_error(MachO::HeaderPadError)
        .and output(/Failed changing dylib ID of #{Regexp.escape(file.to_s)}/).to_stderr
    end

    it "reports the file whose header has no room for a longer install name", :aggregate_failures do
      file = install_mach_o("x86_64.bundle", "lib/foo.bundle")
      link_to(file, "#{Keg::CELLAR_PLACEHOLDER}/b/1.0/lib/libb.dylib")
      exhaust_header_padding(file)

      expect { keg.fix_dynamic_linkage }
        .to raise_error(MachO::HeaderPadError)
        .and output(/Failed changing install name in #{Regexp.escape(file.to_s)}/).to_stderr
    end

    context "when install names should be relocatable" do
      before { ENV["HOMEBREW_RELOCATABLE_INSTALL_NAMES"] = "1" }

      it "makes install names in the prefix relative to the file" do
        file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
        link_to(file, "#{Keg::PREFIX_PLACEHOLDER}/opt/b/lib/libb.dylib")

        keg.fix_dynamic_linkage

        expect(install_names(file)).to eq(["@loader_path/../../../../opt/b/lib/libb.dylib"])
      end

      it "keeps the framework's internal path in the relative install name" do
        file = install_mach_o("x86_64.dylib", "lib/libfoo.dylib")
        link_to(file, "#{Keg::PREFIX_PLACEHOLDER}/opt/qt/lib/QtCore.framework/Versions/A/QtCore")

        keg.fix_dynamic_linkage

        expect(install_names(file))
          .to eq(["@loader_path/../../../../opt/qt/lib/QtCore.framework/Versions/A/QtCore"])
      end
    end
  end

  describe "#prepare_relocation_to_locations" do
    sig {
      params(runtime_dependencies: T::Array[T::Hash[String, T.any(String, T::Boolean)]],
             built_on:             T::Hash[String, String]).void
    }
    def write_tab(runtime_dependencies, built_on: {})
      tab = Tab.empty
      tab.tabfile = keg_path/AbstractTab::FILENAME
      tab.runtime_dependencies = runtime_dependencies
      tab.built_on = built_on
      tab.write
    end

    it "uses Homebrew's Perl when the formula depends on it directly" do
      write_tab([{ "full_name" => "perl", "version" => "5.40.0", "declared_directly" => true }])

      expect(keg.prepare_relocation_to_locations.replacement_pair_for(:perl))
        .to eq([Keg::PERL_PLACEHOLDER, "#{HOMEBREW_PREFIX}/opt/perl/bin/perl"])
    end

    it "uses the system Perl when Homebrew's Perl is only an indirect dependency" do
      write_tab([{ "full_name" => "perl", "version" => "5.40.0", "declared_directly" => false }])

      expect(keg.prepare_relocation_to_locations.replacement_pair_for(:perl))
        .to eq([Keg::PERL_PLACEHOLDER, "/usr/bin/perl#{MacOS.preferred_perl_version}"])
    end

    it "uses the system Perl that the bottle was built with when it is still installed" do
      write_tab([], built_on: { "preferred_perl" => "5.18" })
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with("/usr/bin/perl5.18").and_return(true)

      expect(keg.prepare_relocation_to_locations.replacement_pair_for(:perl))
        .to eq([Keg::PERL_PLACEHOLDER, "/usr/bin/perl5.18"])
    end

    it "points Java at the OpenJDK dependency's home directory" do
      write_tab([{ "full_name" => "openjdk@21", "version" => "21.0.5", "declared_directly" => true }])

      expect(keg.prepare_relocation_to_locations.replacement_pair_for(:java))
        .to eq([Keg::JAVA_PLACEHOLDER, "#{HOMEBREW_PREFIX}/opt/openjdk@21/libexec/openjdk.jdk/Contents/Home"])
    end
  end
end
