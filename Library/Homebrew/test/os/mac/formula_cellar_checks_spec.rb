# typed: true
# frozen_string_literal: true

require "formula_cellar_checks"
require "formula"
require "macho"

RSpec.describe OS::Mac::FormulaCellarChecks, :needs_macos do
  subject(:checks) { checker_class.new(f) }

  let(:checker_class) do
    Class.new do
      include FormulaCellarChecks

      attr_reader :formula

      def initialize(formula)
        @formula = formula
      end

      def problem_if_output(output); end
    end
  end
  let(:f) { formula("cellar_checks_test", url: "foo-1.0") }

  before { f.prefix.mkpath }

  def install_mach_o(fixture, target)
    target.dirname.mkpath
    FileUtils.cp TEST_FIXTURE_DIR/"mach/#{fixture}", target
    target
  end

  def link_to(file, install_name)
    MachO::Tools.change_install_name(file.to_s, "/usr/lib/libSystem.B.dylib", install_name)
  end

  def use_flat_namespace(file)
    header_flags_offset = 24
    flags = file.binread(4, header_flags_offset).unpack1("V")
    file.binwrite([flags & ~MachO::Headers::MH_FLAGS.fetch(:MH_TWOLEVEL)].pack("V"), header_flags_offset)
  end

  describe "#check_shadowed_headers" do
    before do
      sdk_path = mktmpdir
      (sdk_path/"usr/include").mkpath
      FileUtils.touch sdk_path/"usr/include/stdio.h"
      allow(MacOS).to receive(:sdk_path).and_return(sdk_path)

      f.include.mkpath
      FileUtils.touch f.include/"cellar_checks_test.h"
    end

    it "reports headers that are also in the macOS SDK" do
      FileUtils.touch f.include/"stdio.h"

      expect(checks.check_shadowed_headers).to eq <<~EOS
        Header files that shadow system header files were installed to "#{f.include}"
        The offending files are:
          #{f.include}/stdio.h
      EOS
    end

    it "accepts headers that are not in the macOS SDK" do
      expect(checks.check_shadowed_headers).to be_nil
    end

    it "accepts every header when the macOS SDK has none" do
      FileUtils.touch f.include/"stdio.h"
      allow(MacOS).to receive(:sdk_path).and_return(mktmpdir)

      expect(checks.check_shadowed_headers).to be_nil
    end
  end

  describe "#check_openssl_links" do
    it "reports object files linked against the system OpenSSL" do
      library = install_mach_o("x86_64.dylib", f.lib/"libfoo.dylib")
      link_to(library, "/usr/lib/libssl.46.dylib")

      expect(checks.check_openssl_links).to eq <<~EOS
        object files were linked against system openssl
        These object files were linked against the deprecated system OpenSSL or
        the system's private LibreSSL.
        Adding `depends_on "openssl"` to the formula may help.
          #{library}
      EOS
    end
  end

  describe "#check_python_framework_links" do
    let(:python_module) { install_mach_o("x86_64.bundle", f.lib/"python3.13/site-packages/foo.so") }

    it "reports Python modules linked to a Python framework" do
      link_to(python_module, "/Library/Frameworks/Python.framework/Versions/3.13/Python")

      expect(checks.check_python_framework_links(f.lib)).to eq <<~EOS
        python modules have explicit framework links
        These python extension modules were linked directly to a Python
        framework binary. They should be linked with -undefined dynamic_lookup
        instead of -lpython or -framework Python.
          #{python_module}
      EOS
    end

    it "accepts Python modules that are not linked to a Python framework" do
      python_module

      expect(checks.check_python_framework_links(f.lib)).to be_nil
    end
  end

  describe "#check_flat_namespace" do
    it "reports libraries compiled with a flat namespace" do
      library = install_mach_o("x86_64.dylib", f.lib/"libfoo.dylib")
      use_flat_namespace(library)

      expect(checks.check_flat_namespace(f)).to start_with <<~EOS
        Libraries were compiled with a flat namespace.
        This can cause linker errors due to name collisions and
        is often due to a bug in detecting the macOS version.
          #{library}
      EOS
    end

    it "accepts thin and universal libraries compiled with a two-level namespace" do
      install_mach_o("x86_64.dylib", f.lib/"libfoo.dylib")
      install_mach_o("fat.dylib", f.lib/"libbar.dylib")

      expect(checks.check_flat_namespace(f)).to be_nil
    end
  end

  describe "#audit_installed" do
    it "reports the problems that only macOS checks for" do
      use_flat_namespace(install_mach_o("x86_64.dylib", f.lib/"libfoo.dylib"))
      allow(f).to receive(:tap).and_return(nil)
      allow(LinkageChecker).to receive(:new)
        .and_return(instance_double(LinkageChecker, broken_library_linkage?: false))
      problems = []
      allow(checks).to receive(:problem_if_output) { |output| problems << output if output }

      checks.audit_installed

      expect(problems).to include(start_with("Libraries were compiled with a flat namespace."))
    end
  end

  it "reports the tier guidance regardless of whether rebuilding fixes broken linkage" do
    allow(Tty).to receive(:color?).and_return(false)
    allow(f).to receive(:prefix).and_return(f.prefix)
    allow(Keg).to receive(:new).and_return(instance_double(Keg, tab: instance_double(Tab, poured_from_bottle: true)))
    allow(LinkageChecker).to receive(:new).and_return(
      instance_double(LinkageChecker, broken_library_linkage?: true, display_test_output: "missing library"),
    )
    allow(Homebrew::Diagnostic).to receive(:support_tier).and_return(:unsupported)
    allow(OS).to receive(:third_party_homebrew).and_return(nil)

    expect(checks).to receive(:problem_if_output).with(<<~EOS)
      #{f} has broken dynamic library links:
        missing library
      Rebuild this from source with:
        brew reinstall --build-from-source #{f}
      Do not file issues for this configuration.
    EOS
    checks.check_linkage
  end

  it "reports the broken links in the problem instead of printing them", :aggregate_failures do
    missing_library = "/nonexistent/libmissing.dylib"
    CacheStoreDatabase.use(:linkage) do |db|
      db.set(f.prefix.to_s, { "keg_files_dylibs" => { "#{f.prefix}/bin/tool" => [missing_library] } })
    end

    expect(checks).to receive(:problem_if_output).with(<<~EOS)
      #{f} has broken dynamic library links:
        Missing libraries:
          #{missing_library}
    EOS
    expect { checks.check_linkage }.not_to output.to_stdout
  end

  describe "#check_non_libraries" do
    it "does not report dynamic libraries as non-libraries" do
      install_mach_o("x86_64.dylib", f.lib/"libfoo.dylib")
      FileUtils.touch f.lib/"notes.txt"

      expect(checks.check_non_libraries).to eq <<~EOS
        Non-libraries were installed to "#{f.lib}".
        Installing non-libraries to "lib" is discouraged.
        The offending files are:
          #{f.lib}/notes.txt
      EOS
    end
  end
end
