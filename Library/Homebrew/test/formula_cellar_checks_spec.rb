# typed: true
# frozen_string_literal: true

require "formula_cellar_checks"
require "formula"

RSpec.describe FormulaCellarChecks do
  include FileUtils

  subject(:checks) { checker_class.new(f) }

  let(:checker_class) do
    Class.new do
      include FormulaCellarChecks

      attr_reader :formula
      attr_writer :strict

      def initialize(formula)
        @formula = formula
      end

      def problem_if_output(output); end
    end
  end

  let(:tap) { instance_double(Tap, core_tap?: true) }
  let(:f) do
    formula("cellar_checks_test", url: "foo-1.0")
  end

  before do
    f.prefix.mkpath
    allow(f).to receive(:tap).and_return(tap)
    allow(tap).to receive(:audit_exception).with(:prebuilt_binary_allowlist, f.name).and_return(false)
  end

  after { FileUtils.rm_rf(npm_cache) }

  def npm_cache
    Homebrew::PackageManagerCache.path("npm_cache")/"_cacache"
  end

  def executable = TEST_FIXTURE_DIR/(OS.mac? ? "mach/a.out" : "elf/hello")
  def library = TEST_FIXTURE_DIR/(OS.mac? ? "mach/x86_64.dylib" : "elf/libhello.so.0")
  def library_name = OS.mac? ? "libbar.dylib" : "libbar.so.0"

  def install_at(libexec_path, fixture = executable)
    target = f.libexec/libexec_path
    target.dirname.mkpath
    cp fixture, target
    target
  end

  # Writes one package tarball into npm's cache, recorded in its index under
  # each given key, the way npm stores what it fetched or packed.
  def cache_package(members, name: "pkg", keys: nil)
    require "rubygems/package"
    require "zlib"

    keys ||= ["make-fetch-happen:request-cache:https://registry.npmjs.org/#{name}/-/#{name}-1.0.0.tgz"]
    members = { "package/package.json" => %Q({"name":"#{name}","version":"1.0.0"}) }.merge(members)
    buffer = StringIO.new(+"", "wb")
    Zlib::GzipWriter.wrap(buffer) do |gzip|
      Gem::Package::TarWriter.new(gzip) do |tar|
        members.each do |member, body|
          tar.add_file_simple(member, 0644, body.bytesize) { |io| io.write(body) }
        end
      end
    end
    cache_archive(buffer.string, keys)
  end

  # Stores an archive in npm's cache, recorded in its index under each given key.
  def cache_archive(archive, keys)
    hex = Digest::SHA512.hexdigest(archive)
    content = npm_cache/"content-v2/sha512"/hex[0, 2]/hex[2, 2]/hex[4..]
    content.dirname.mkpath
    content.binwrite(archive)

    index = npm_cache/"index-v5/00/00/index"
    index.dirname.mkpath
    digest = [[hex].pack("H*")].pack("m0")
    integrity = "sha512-#{digest}"
    index.open("a") do |io|
      keys.each { |key| io.puts("0000\t#{JSON.generate({ key:, integrity: })}") }
    end
  end

  def local_key(name) = "pacote:tarball:file:/tmp/#{name}-1.0.0.tgz"
  def download_key(name) = "make-fetch-happen:request-cache:https://registry.npmjs.org/#{name}/-/#{name}-1.0.0.tgz"

  def append_index_record(record)
    index = npm_cache/"index-v5/00/00/index"
    index.dirname.mkpath
    index.open("a") { |io| io.puts("0000\t#{JSON.generate(record)}") }
  end

  describe "#audit_installed" do
    before { allow(f).to receive(:tap).and_return(nil) }

    it "does not check for prebuilt npm binaries by default" do
      expect(checks).not_to receive(:check_prebuilt_npm_binaries)
      checks.audit_installed
    end

    it "checks for prebuilt npm binaries when strict" do
      checks.strict = true
      expect(checks).to receive(:check_prebuilt_npm_binaries).with(f)
      checks.audit_installed
    end
  end

  it "reports the tier guidance regardless of whether rebuilding fixes broken linkage", :needs_macos do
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

  it "reports the broken links in the problem instead of printing them", :aggregate_failures, :needs_macos do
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

  describe "#binary_program?", :needs_linux do
    def elf(name) = ELFPathname.wrap(TEST_FIXTURE_DIR/"elf"/name)

    it "is true for a dynamically linked executable" do
      expect(checks.binary_program?(elf("hello"))).to be true
    end

    it "is true for a static position-independent executable" do
      expect(checks.binary_program?(elf("static_pie"))).to be true
    end

    it "is false for a shared library" do
      expect(checks.binary_program?(elf("libhello.so.0"))).to be false
    end
  end

  describe "#check_prebuilt_npm_binaries" do
    before do
      if !OS.mac? && !OS.linux?
        require "os/linux/elf"
        allow_any_instance_of(Keg).to receive(:binary_executable_or_library_files) do |keg|
          keg.find.select(&:file?).map { |path| path.extend(ELFShim) }.select(&:elf?)
        end
      end
    end

    it "reports an executable that is byte-identical to a downloaded package file" do
      binary = install_at "lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"
      cache_package({ "package/foo" => binary.binread }, name: "foo-darwin-arm64")

      expect(checks.check_prebuilt_npm_binaries(f))
        .to include("foo-darwin-arm64/foo\t(package/foo of foo-darwin-arm64)")
    end

    it "ignores a binary matched by an allowlisted path" do
      binary = install_at "lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"
      cache_package({ "package/foo" => binary.binread })
      allow(tap).to receive(:audit_exception).with(:prebuilt_binary_allowlist, f.name)
                                             .and_return(["libexec/lib/node_modules/foo/**/foo"])

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "still reports a binary an allowlisted path does not cover" do
      binary = install_at "lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"
      cache_package({ "package/foo" => binary.binread })
      allow(tap).to receive(:audit_exception).with(:prebuilt_binary_allowlist, f.name)
                                             .and_return(["libexec/lib/node_modules/other/**"])

      expect(checks.check_prebuilt_npm_binaries(f)).not_to be_nil
    end

    it "ignores a record a later tombstone deleted" do
      binary = install_at "lib/node_modules/foo/node_modules/dl-darwin-arm64/dl"
      cache_package({ "package/dl" => binary.binread }, name: "dl-darwin-arm64")
      append_index_record(key: download_key("dl-darwin-arm64"), integrity: nil)

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "keeps reading past a cache line that is not an object" do
      binary = install_at "lib/node_modules/foo/node_modules/dl-darwin-arm64/dl"
      index = npm_cache/"index-v5/00/00/index"
      index.dirname.mkpath
      index.open("a") { |io| io.puts("0000\tnull") }
      cache_package({ "package/dl" => binary.binread }, name: "dl-darwin-arm64")

      expect(checks.check_prebuilt_npm_binaries(f)).to include("dl-darwin-arm64/dl")
    end

    it "ignores an executable npm packed from the build rather than downloaded" do
      binary = install_at "lib/node_modules/foo/bin/foo"
      cache_package({ "package/bin/foo" => binary.binread }, name: "foo", keys: [local_key("foo")])

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "reports an executable from a package npm recorded downloading" do
      binary = install_at "lib/node_modules/foo/node_modules/dl-darwin-arm64/dl"
      cache_package({ "package/dl" => binary.binread }, name: "dl-darwin-arm64")

      expect(checks.check_prebuilt_npm_binaries(f)).to include("dl-darwin-arm64/dl\t(package/dl of dl-darwin-arm64)")
    end

    it "inspects content that both a local and a downloaded record point at" do
      binary = install_at "lib/node_modules/foo/node_modules/both-darwin-arm64/both"
      cache_package({ "package/both" => binary.binread }, name: "both-darwin-arm64",
                                                          keys: [local_key("both-darwin-arm64"),
                                                                 "make-fetch-happen:request-cache:https://registry.npmjs.org/both/-/both-1.0.0.tgz"])

      expect(checks.check_prebuilt_npm_binaries(f)).to include("both-darwin-arm64/both")
    end

    it "ignores an executable the build produced" do
      install_at "lib/node_modules/foo/bin/foo"
      cache_package({ "package/foo" => "not the same bytes" })

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "ignores a helper shipped beside a downloaded native addon" do
      binary = install_at "lib/node_modules/foo/node_modules/node-pty/prebuilds/spawn-helper"
      addon = install_at("lib/node_modules/foo/node_modules/node-pty/prebuilds/pty.node", library)
      cache_package({ "package/prebuilds/spawn-helper" => binary.binread,
                      "package/prebuilds/pty.node"     => addon.binread })

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "reports a helper beside a native addon the build compiled" do
      binary = install_at "lib/node_modules/foo/node_modules/node-pty/prebuilds/spawn-helper"
      install_at("lib/node_modules/foo/node_modules/node-pty/prebuilds/pty.node", library)
      cache_package({ "package/prebuilds/spawn-helper" => binary.binread })

      expect(checks.check_prebuilt_npm_binaries(f)).to include("node-pty/prebuilds/spawn-helper")
    end

    it "ignores shared libraries" do
      binary = install_at("lib/node_modules/foo/node_modules/bar/#{library_name}", library)
      cache_package({ "package/#{library_name}" => binary.binread })

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "does nothing when npm downloaded nothing" do
      install_at "lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "ignores allowlisted formulae" do
      binary = install_at "lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"
      cache_package({ "package/foo" => binary.binread })
      allow(tap).to receive(:audit_exception).with(:prebuilt_binary_allowlist, f.name).and_return(true)

      expect(checks.check_prebuilt_npm_binaries(f)).to be_nil
    end

    it "applies the allowlist to a versioned formula from its unversioned name" do
      versioned = formula("cellar_checks_test@2", url: "foo-1.0")
      versioned.prefix.mkpath
      allow(versioned).to receive(:tap).and_return(tap)
      allow(tap).to receive(:audit_exception).with(:prebuilt_binary_allowlist, "cellar_checks_test")
                                             .and_return(true)
      target = versioned.libexec/"lib/node_modules/foo/node_modules/foo-darwin-arm64/foo"
      target.dirname.mkpath
      cp executable, target
      cache_package({ "package/foo" => target.binread })

      expect(checker_class.new(versioned).check_prebuilt_npm_binaries(versioned)).to be_nil
    end

    it "keeps reading past a cache line that is not valid JSON" do
      binary = install_at "lib/node_modules/foo/node_modules/dl-darwin-arm64/dl"
      index = npm_cache/"index-v5/00/00/index"
      index.dirname.mkpath
      index.open("a") { |io| io.puts("0000\tnot json") }
      cache_package({ "package/dl" => binary.binread }, name: "dl-darwin-arm64")

      expect(checks.check_prebuilt_npm_binaries(f)).to include("dl-darwin-arm64/dl")
    end

    it "skips a cached package that is not a readable archive" do
      binary = install_at "lib/node_modules/foo/node_modules/dl-darwin-arm64/dl"
      gzip_magic = [0x1F, 0x8B].pack("C*")
      cache_archive(gzip_magic + ("x" * 32) + [binary.size].pack("V"), [download_key("unreadable")])
      cache_package({ "package/dl" => binary.binread }, name: "dl-darwin-arm64")

      expect(checks.check_prebuilt_npm_binaries(f)).to include("dl-darwin-arm64/dl")
    end
  end

  describe "#check_shim_references" do
    it "reports files that reference the shims directory" do
      f.bin.mkpath
      (f.bin/"tool").write("#!#{HOMEBREW_SHIMS_PATH}/shared/git\n")

      expect(checks.check_shim_references(f.prefix)).to include("The offending files are:\n  bin/tool\n")
    end

    it "ignores build information recorded in documentation" do
      info_bin = f.prefix/"share/doc/#{f.name}/INFO_BIN"
      info_bin.dirname.mkpath
      info_bin.write("CC=#{HOMEBREW_SHIMS_PATH}/mac/super/clang\n")

      expect(checks.check_shim_references(f.prefix)).to be_nil
    end
  end

  describe "#check_plist" do
    def plist_with(entries)
      plist = f.prefix/"homebrew.mxcl.#{f.name}.plist"
      plist.write <<~XML
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>Label</key>
          <string>homebrew.mxcl.#{f.name}</string>
          #{entries}
        </dict>
        </plist>
      XML
      plist
    end

    def program
      program = f.prefix/"program"
      program.write("")
      program
    end

    it "reports a first program argument that does not exist" do
      plist = plist_with("<key>ProgramArguments</key><array><string>/nonexistent/program</string></array>")

      expect(checks.check_plist(f.prefix, plist)).to eq(<<~EOS)
        The plist "first ProgramArguments value" does not exist:
          /nonexistent/program
      EOS
    end

    it "reports a program that is not executable" do
      plist = plist_with("<key>Program</key><string>#{program}</string>")

      expect(checks.check_plist(f.prefix, plist)).to eq(<<~EOS)
        The plist "Program" is not executable:
          #{program}
      EOS
    end

    it "accepts an executable program" do
      program.chmod 0755
      plist = plist_with("<key>Program</key><string>#{program}</string>")

      expect(checks.check_plist(f.prefix, plist)).to be_nil
    end

    it "accepts a plist that runs no program" do
      expect(checks.check_plist(f.prefix, plist_with(""))).to be_nil
    end
  end

  describe "#check_cpuid_instruction" do
    # Writes a stand-in `objdump` that disassembles files matching `cpuid_in` to
    # a `cpuid` instruction and any other file to a `nop`.
    def write_objdump(objdump, cpuid_in:, gnu: false)
      version = gnu ? "GNU objdump (GNU Binutils) 2.44" : "Apple LLVM version 17.0.0"
      address = gnu ? "  401000:\\t" : "100003f84: "
      objdump.dirname.mkpath
      objdump.write <<~SH
        #!/bin/sh
        if [ "$1" = "--version" ]; then echo "#{version}"; exit 0; fi
        case "$2" in
          #{cpuid_in}) printf '#{address}0f a2\\tcpuid\\n' ;;
          *) printf '#{address}90\\tnop\\n' ;;
        esac
      SH
      objdump.chmod 0755
    end

    # Makes a stand-in `objdump` the only tool found on `PATH`.
    def objdump_on_path(**options)
      objdump = mktmpdir/"objdump"
      write_objdump(objdump, **options)
      ENV["PATH"] = objdump.dirname.to_s
      stub_const("ORIGINAL_PATHS", [])
    end

    def formula_source = f.prefix/".brew/#{f.name}.rb"

    let(:no_cpuid_message) { "No `cpuid` instruction detected. #{f} should not use `ENV.runtime_cpu_detection`." }

    before do
      allow(Hardware::CPU).to receive(:intel?).and_return(true)
      allow(tap).to receive(:audit_exception).with(:no_cpuid_allowlist, f.name).and_return(false)
      formula_source.dirname.mkpath
      formula_source.write("ENV.runtime_cpu_detection\n")
      f.lib.mkpath
      (f.lib/"libcpu.a").write("archive")
    end

    it "does nothing without the installed formula's source" do
      formula_source.delete

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "does nothing for a formula that does not detect the CPU at runtime" do
      formula_source.write("system \"make\"\n")

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "does nothing for an allowlisted formula" do
      allow(tap).to receive(:audit_exception).with(:no_cpuid_allowlist, f.name).and_return(true)

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "asks for objdump when none is installed" do
      ENV["PATH"] = mktmpdir.to_s
      stub_const("ORIGINAL_PATHS", [])

      expect(checks.check_cpuid_instruction(f)).to include("No `objdump` found")
    end

    it "accepts a binary with a cpuid instruction", :needs_macos do
      install_at "bin/tool"
      objdump_on_path(cpuid_in: "*/bin/tool")

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "reads the instruction column that GNU objdump prints", :every_os do
      objdump_on_path(cpuid_in: "*", gnu: true)

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "accepts a static library with a cpuid instruction" do
      objdump_on_path(cpuid_in: "*.a")

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "reports a formula whose binaries and static libraries have no cpuid instruction" do
      install_at "bin/tool"
      objdump_on_path(cpuid_in: "nothing")

      expect(checks.check_cpuid_instruction(f)).to eq(no_cpuid_message)
    end

    it "prefers the objdump from an installed llvm" do
      (HOMEBREW_CELLAR/"llvm/19.1.0").mkpath
      (HOMEBREW_CELLAR/"llvm/19.1.0/INSTALL_RECEIPT.json").write("{}")
      write_objdump(HOMEBREW_PREFIX/"opt/llvm/bin/llvm-objdump", cpuid_in: "*")
      objdump_on_path(cpuid_in: "nothing")

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end

    it "uses the objdump from an installed binutils before the one on PATH" do
      (HOMEBREW_CELLAR/"binutils/2.44").mkpath
      (HOMEBREW_CELLAR/"binutils/2.44/INSTALL_RECEIPT.json").write("{}")
      write_objdump(HOMEBREW_PREFIX/"opt/binutils/bin/objdump", cpuid_in: "*", gnu: true)
      objdump_on_path(cpuid_in: "nothing")

      expect(checks.check_cpuid_instruction(f)).to be_nil
    end
  end

  describe "#check_binary_arches", :needs_macos do
    def install_non_native = install_at("lib/libnonnative.dylib", TEST_FIXTURE_DIR/"mach/i386.dylib")
    def install_universal = install_at("lib/libuniversal.dylib", TEST_FIXTURE_DIR/"mach/fat.dylib")

    def allow_exception(name, value)
      allow(tap).to receive(:audit_exception).with(name, f.name).and_return(value)
    end

    before do
      allow(Hardware::CPU).to receive(:arch).and_return(:x86_64)
      allow_exception(:universal_binary_allowlist, false)
      allow_exception(:mismatched_binary_allowlist, false)
    end

    it "reports binaries built for a non-native architecture" do
      library = install_non_native

      expect(checks.check_binary_arches(f)).to eq(<<~EOS)
        Binaries built for a non-native architecture were installed into #{f}'s prefix.
        The offending files are:
          #{library}\t(i386)
      EOS
    end

    it "reports universal binaries that include the native architecture" do
      library = install_universal

      expect(checks.check_binary_arches(f)).to eq(<<~EOS)
        Unexpected universal binaries were found.
        The offending files are:
          #{library}
      EOS
    end

    it "ignores non-native binaries matched by an allowlisted path" do
      install_non_native
      allow_exception(:mismatched_binary_allowlist, ["libexec/lib/*.dylib"])

      expect(checks.check_binary_arches(f)).to be_nil
    end

    it "still reports non-native binaries an allowlisted path does not cover" do
      install_non_native
      allow_exception(:mismatched_binary_allowlist, "libexec/bin/*")

      expect(checks.check_binary_arches(f)).to include("libnonnative.dylib\t(i386)")
    end

    it "ignores non-native and universal binaries when the formula is allowlisted for both" do
      install_non_native
      install_universal
      allow_exception(:universal_binary_allowlist, true)
      allow_exception(:mismatched_binary_allowlist, true)

      expect(checks.check_binary_arches(f)).to be_nil
    end
  end

  describe "#check_easy_install_pth" do
    it "reports easy-install.pth files" do
      site_packages = f.lib/"python3.13/site-packages"
      site_packages.mkpath
      (site_packages/"easy-install.pth").write("")

      expect(checks.check_easy_install_pth(f.lib)).to include("The offending files are:\n  #{site_packages}\n")
    end
  end

  describe "Emacs Lisp checks" do
    def site_lisp = f.share/"emacs/site-lisp"

    it "reports a site-lisp subdirectory that is not named after the formula" do
      (site_lisp/"other").mkpath

      expect(checks.check_elisp_dirname(f.share, f.name))
        .to include("They should be installed into:\n  #{site_lisp}/#{f.name}\n")
    end

    it "accepts a site-lisp subdirectory named after the formula" do
      (site_lisp/f.name).mkpath

      expect(checks.check_elisp_dirname(f.share, f.name)).to be_nil
    end

    it "reports Emacs Lisp files installed directly into site-lisp" do
      site_lisp.mkpath
      (site_lisp/"mode.el").write("")

      expect(checks.check_elisp_root(f.share, f.name))
        .to include("The offending files are:\n  #{site_lisp}/mode.el\n")
    end

    it "accepts a site-lisp directory without Emacs Lisp files at its root" do
      (site_lisp/f.name).mkpath
      (site_lisp/f.name/"mode.el").write("")

      expect(checks.check_elisp_root(f.share, f.name)).to be_nil
    end

    it "lets emacs itself install anything into site-lisp", :aggregate_failures do
      (site_lisp/"other").mkpath
      (site_lisp/"mode.el").write("")

      expect(checks.check_elisp_dirname(f.share, "emacs")).to be_nil
      expect(checks.check_elisp_root(f.share, "emacs")).to be_nil
    end
  end

  describe "#check_python_packages" do
    let(:python_dependent) do
      formula("python_dependent") do
        T.bind(self, T.class_of(Formula))
        url "foo-1.0"
        depends_on "python@3.13"
      end
    end

    before do
      stub_formula_loader(formula("python@3.13", url: "https://brew.sh/python-3.13.1.tar.gz"))
    end

    it "reports packages installed for a Python version the formula does not depend on" do
      (f.lib/"python3.12").mkpath

      expect(checks.check_python_packages(f.lib, python_dependent.deps)).to eq(<<~EOS)
        Packages have been installed for:
          Python 3.12
        but this formula depends on:
          Python 3.13
      EOS
    end

    it "accepts packages installed for a Python version the formula depends on" do
      (f.lib/"python3.13").mkpath

      expect(checks.check_python_packages(f.lib, python_dependent.deps)).to be_nil
    end

    it "accepts Python packages in a formula without a Python dependency" do
      (f.lib/"python3.12").mkpath

      expect(checks.check_python_packages(f.lib, f.deps)).to be_nil
    end

    it "does nothing without Python package directories" do
      (f.lib/"pkgconfig").mkpath

      expect(checks.check_python_packages(f.lib, python_dependent.deps)).to be_nil
    end
  end

  describe "#check_python_symlinks" do
    before do
      pip = HOMEBREW_CELLAR/"python@3.13/3.13.1/bin/pip3"
      pip.dirname.mkpath
      pip.write("")
      (HOMEBREW_PREFIX/"bin").mkpath
      (HOMEBREW_PREFIX/"bin/pip3").make_symlink(pip)
    end

    it "reports a keg-only Python formula that links pip3" do
      expect(checks.check_python_symlinks("python@3.13", true))
        .to eq("Python formulae that are keg-only should not create `pip3` and `wheel3` symlinks.")
    end

    it "accepts a keg-only Python formula whose pip3 is not linked" do
      expect(checks.check_python_symlinks("python@3.12", true)).to be_nil
    end

    it "does not apply to other keg-only formulae" do
      expect(checks.check_python_symlinks("openssl@3", true)).to be_nil
    end
  end

  describe "#check_env_path" do
    def prefix_bin = HOMEBREW_PREFIX/"bin"

    before do
      f.bin.mkpath
      (f.bin/"tool").write("")
      prefix_bin.mkpath
    end

    it "reports a linked bin directory that is not in PATH" do
      stub_const("ORIGINAL_PATHS", [])

      expect(checks.check_env_path(f.bin)).to include(%Q("#{prefix_bin.realpath}" is not in your PATH.))
    end

    it "accepts a linked bin directory that is in PATH" do
      stub_const("ORIGINAL_PATHS", [prefix_bin.realpath])

      expect(checks.check_env_path(f.bin)).to be_nil
    end
  end

  describe "keg layout checks" do
    it "reports a top-level man directory" do
      (f.prefix/"man").mkpath

      expect(checks.check_manpages).to include('A top-level "man" directory was found.')
    end

    it "reports a top-level info directory" do
      (f.prefix/"info").mkpath

      expect(checks.check_infopages).to include('A top-level "info" directory was found.')
    end

    it "reports JARs installed to lib" do
      f.lib.mkpath
      (f.lib/"tool.jar").write("")

      expect(checks.check_jars).to include("The offending files are:\n  #{f.lib}/tool.jar\n")
    end

    it "accepts a lib directory without JARs" do
      f.lib.mkpath
      (f.lib/"libtool.a").write("")

      expect(checks.check_jars).to be_nil
    end

    it "reports files in lib that are not libraries" do
      (f.lib/"pkgconfig").mkpath
      (f.lib/"libtool.a").write("")
      (f.lib/"README").write("")

      expect(checks.check_non_libraries).to eq(<<~EOS)
        Non-libraries were installed to "#{f.lib}".
        Installing non-libraries to "lib" is discouraged.
        The offending files are:
          #{f.lib}/README
      EOS
    end

    it "accepts a lib directory that only holds libraries" do
      (f.lib/"pkgconfig").mkpath
      (f.lib/"libtool.a").write("")

      expect(checks.check_non_libraries).to be_nil
    end

    it "reports files in bin that are not executable" do
      f.bin.mkpath
      (f.bin/"tool").write("")

      expect(checks.check_non_executables(f.bin)).to include("The offending files are:\n  #{f.bin}/tool\n")
    end

    it "reports executables with generic names" do
      f.bin.mkpath
      (f.bin/"service").write("")
      (f.bin/"tool").write("")

      expect(checks.check_generic_executables(f.bin)).to include("The offending files are:\n  #{f.bin}/service\n")
    end
  end
end
