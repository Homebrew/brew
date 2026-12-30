# typed: true
# frozen_string_literal: true

require "language/python"
require "resource"

RSpec.describe Language::Python::Virtualenv do
  def formula_depending_on(*dependencies)
    virtualenv_module = described_class
    formula "foo" do
      T.bind(self, T.class_of(Formula))
      include virtualenv_module

      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/foo-1.0.tgz"
      dependencies.each { |dependency| depends_on dependency }
    end
  end

  describe "#virtualenv_create" do
    let(:venv_root) { mktmpdir }

    before do
      stub_const("ENV", ENV.to_hash.extend(Superenv))
      allow(Formula).to receive(:names).and_return(%w[python@3.11 python@3.14])
    end

    def stub_python_version(python, version_output)
      allow(Utils).to receive(:popen_read_text).with(python, "--version", err: :out).and_return(version_output)
    end

    it "creates the virtualenv with the formula's Python and refurbishes compiler arguments", :aggregate_failures do
      f = formula_depending_on("python@3.14")
      expect(f).to receive(:system).with("python3.14", "-m", "venv", "--system-site-packages", "--without-pip",
                                         venv_root)

      expect(f.virtualenv_create(venv_root, "python3.14").root).to eq(venv_root)
      expect(ENV.fetch("HOMEBREW_CCCFG")).to include("O")
    end

    context "when only one runtime dependency lacks Python bindings" do
      let(:f) do
        virtualenv_module = described_class
        formula "foo" do
          T.bind(self, T.class_of(Formula))
          include virtualenv_module

          T.bind(self, T.class_of(Formula))
          url "https://brew.sh/foo-1.0.tgz"
          depends_on "python@3.14"
          depends_on "bindings"
          depends_on "nobindings"
          depends_on "buildtool" => :build
          depends_on "testtool" => :test
          depends_on "extra" => :optional
          uses_from_macos "systemlib"
        end
      end

      before do
        allow(f).to receive(:system) { (venv_root/"lib/python3.14/site-packages").mkpath }
        stub_python_version("python3.14", "Python 3.14.2\n")
        %w[bindings nobindings].each { |name| stub_formula_loader formula(name, url: "https://brew.sh/#{name}-1.0.tgz") }
        %w[python@3.14 bindings buildtool testtool extra systemlib].each do |name|
          (HOMEBREW_PREFIX/"opt"/name/"lib/python3.14/site-packages").mkpath
        end
      end

      it "only adds the required runtime dependency with Python bindings to the virtualenv" do
        venv = Homebrew::SimulateSystem.with(os: :linux) { f.virtualenv_create(venv_root, "python3.14") }

        expect((venv.site_packages/"homebrew_deps.pth").read)
          .to eq("import site; site.addsitedir('#{HOMEBREW_PREFIX}/opt/bindings/lib/python3.14/site-packages')\n")
      end
    end

    it "does not write a pth file when no dependency provides Python bindings" do
      f = formula_depending_on("python@3.14")
      allow(f).to receive(:system)
      stub_python_version("python3.14", "Python 3.14.2\n")

      expect(f.virtualenv_create(venv_root, "python3.14").site_packages/"homebrew_deps.pth").not_to exist
    end

    it "creates a virtualenv with pip for Python older than 3.12" do
      f = formula_depending_on("python@3.11")
      stub_python_version("python3.11", "Python 3.11.9\n")

      expect(f).to receive(:system).with("python3.11", "-m", "venv", "--system-site-packages", venv_root)

      f.virtualenv_create(venv_root, "python3.11", without_pip: false)
    end

    it "refuses to create a virtualenv with pip from Python 3.12" do
      stub_python_version("python3.14", "Python 3.14.2\n")

      expect { formula_depending_on("python@3.14").virtualenv_create(venv_root, "python3.14", without_pip: false) }
        .to raise_error(ArgumentError, /without_pip is deprecated starting with Python 3.12/)
    end

    it "refuses to create a virtualenv with pip when the Python version is unknown" do
      stub_python_version("python3", "")

      expect { formula_depending_on("python@3.14").virtualenv_create(venv_root, "python3", without_pip: false) }
        .to raise_error(ArgumentError, /without_pip is deprecated starting with Python 3.12/)
    end
  end

  describe "#needs_python?" do
    it "is true only for a required Python dependency", :aggregate_failures do
      f = formula_depending_on("homebrew/core/python@3.14", { "python@3.13" => :build })

      expect(f.needs_python?("python@3.14")).to be(true)
      expect(f.needs_python?("python@3.13")).to be(false)
    end

    it "is true for an optional Python dependency only when built with it", :aggregate_failures do
      f = formula_depending_on({ "python" => :optional })

      expect(f.needs_python?("python")).to be(false)
      f.build = BuildOptions.new(Options.create(["--with-python"]), f.options)
      expect(f.needs_python?("python")).to be(true)
    end
  end

  describe "#virtualenv_install_with_resources without `using`" do
    let(:venv) do
      instance_double(Language::Python::Virtualenv::Virtualenv, pip_install: nil, pip_install_and_link: nil)
    end

    before { allow(Formula).to receive(:names).and_return(%w[python@3.13 python@3.14]) }

    it "uses the only Python the formula needs" do
      f = formula_depending_on("python@3.14", { "python@3.13" => :build })
      f.buildpath = Pathname(TEST_TMPDIR)

      expect(f).to receive(:virtualenv_create).with(
        f.libexec, "python3.14", { system_site_packages: true, without_pip: true }
      ).and_return(venv)

      f.virtualenv_install_with_resources
    end

    it "uses `python3` for an unversioned Python dependency" do
      f = formula_depending_on("python")
      f.buildpath = Pathname(TEST_TMPDIR)

      expect(f).to receive(:virtualenv_create).with(
        f.libexec, "python3", { system_site_packages: true, without_pip: true }
      ).and_return(venv)

      f.virtualenv_install_with_resources
    end

    it "raises when the formula does not need any Python" do
      expect { formula_depending_on("python@3.14" => :build).virtualenv_install_with_resources }
        .to raise_error(FormulaUnknownPythonError)
    end

    it "raises when the formula needs more than one Python" do
      expect { formula_depending_on("python@3.13", "python@3.14").virtualenv_install_with_resources }
        .to raise_error(FormulaAmbiguousPythonError)
    end
  end

  describe "#virtualenv_install_with_resources" do
    let(:venv) { instance_double(Language::Python::Virtualenv::Virtualenv) }
    let(:f) do
      virtualenv_module = described_class
      formula "foo" do
        T.bind(self, T.class_of(Formula))
        include virtualenv_module

        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tgz"

        resource "resource-a" do
          url "https://brew.sh/resource1.tar.gz"
          sha256 "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        end

        resource "resource-b" do
          url "https://brew.sh/resource2.tar.gz"
          sha256 "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        end

        resource "resource-c" do
          url "https://brew.sh/resource3.tar.gz"
          sha256 "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
        end

        resource "resource-d" do
          url "https://brew.sh/resource4.tar.gz"
          sha256 "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
        end
      end
    end
    let(:r_b) { f.resource("resource-b") }
    let(:r_c) { f.resource("resource-c") }
    let(:r_d) { f.resource("resource-d") }

    def r_a = f.resource("resource-a")

    before { f.buildpath = Pathname(TEST_TMPDIR) }

    it "does not install test-only resources" do
      f.resource("fixture", :test) do
        T.bind(self, Resource)
        url "https://brew.sh/fixture.tar.gz"
      end
      allow(f).to receive(:virtualenv_create).and_return(venv)
      allow(venv).to receive(:pip_install_and_link)

      expect(venv).to receive(:pip_install).with([r_a, r_b, r_c, r_d])

      f.virtualenv_install_with_resources(using: "python")
    end

    it "works with `using: \"python\"` and installs resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).with(
        f.libexec, "python", { system_site_packages: true, without_pip: true }
      ).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_a, r_b, r_c, r_d])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python")
    end

    it "works with `using: \"python@3.12\"` and installs resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).with(
        f.libexec, "python3.12", { system_site_packages: true, without_pip: true }
      ).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_a, r_b, r_c, r_d])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python@3.12")
    end

    it "skips a `without` resource string and installs remaining resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_a, r_b, r_d])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", without: r_c.name)
    end

    it "skips all resources in `without` array and installs remaining resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_b, r_c])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", without: [r_d.name, r_a.name])
    end

    it "errors if `without` resource string does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", without: "unknown")
      end.to raise_error(ArgumentError)
    end

    it "errors if `without` resource array refers to a resource that does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", without: [r_a.name, "unknown"])
      end.to raise_error(ArgumentError)
    end

    it "installs a `start_with` resource string and then remaining resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_c, r_a, r_b, r_d])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", start_with: r_c.name)
    end

    it "finds a renamed `start_with` resource by its new name" do
      r_c.name = "renamed"
      allow(f).to receive(:virtualenv_create).and_return(venv)
      allow(venv).to receive(:pip_install_and_link)
      expect(venv).to receive(:pip_install).with([r_c, r_a, r_b, r_d])
      f.virtualenv_install_with_resources(using: "python", start_with: "renamed")
    end

    it "installs all resources in `start_with` array and then remaining resources in order", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_d, r_b, r_a, r_c])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", start_with: [r_d.name, r_b.name])
    end

    it "errors if `start_with` resource string does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", start_with: "unknown")
      end.to raise_error(ArgumentError)
    end

    it "errors if `start_with` resource array refers to a resource that does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", start_with: [r_a.name, "unknown"])
      end.to raise_error(ArgumentError)
    end

    it "installs an `end_with` resource string as last resource", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_a, r_c, r_d, r_b])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", end_with: r_b.name)
    end

    it "installs all resources in `end_with` array after other resources are installed", :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_a, r_d, r_c, r_b])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", end_with: [r_c.name, r_b.name])
    end

    it "errors if `end_with` resource string does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", end_with: "unknown")
      end.to raise_error(ArgumentError)
    end

    it "errors if `end_with` resource array refers to a resource that does not exist in formula" do
      expect do
        f.virtualenv_install_with_resources(using: "python", end_with: [r_a.name, "unknown"])
      end.to raise_error(ArgumentError)
    end

    it "installs resources in correct order when combining `without`, `start_with` and `end_with",
       :aggregate_failures do
      expect(f).to receive(:virtualenv_create).and_return(venv)
      expect(venv).to receive(:pip_install).with([r_d, r_c, r_b])
      expect(venv).to receive(:pip_install_and_link).with(f.buildpath, { link_manpages: true })
      f.virtualenv_install_with_resources(using: "python", without: r_a.name,
                                          start_with: r_d.name, end_with: r_b.name)
    end
  end

  describe Language::Python::Virtualenv::Virtualenv do
    subject(:virtualenv) { described_class.new(formula, dir, "python") }

    let(:dir) { mktmpdir }

    let(:formula) do
      instance_double(Formula, "formula", resource: instance_double(Resource, "resource", stage: true),
     bin: dir/"formula_bin", man: dir/"formula_man")
    end

    let(:src_bin) { dir/"bin" }

    describe "#create" do
      it "creates a venv" do
        expect(formula).to receive(:system)
          .with("python", "-m", "venv", "--system-site-packages", "--without-pip", dir)
        virtualenv.create
      end

      it "creates a venv with pip" do
        expect(formula).to receive(:system).with("python", "-m", "venv", "--system-site-packages", dir)
        virtualenv.create(without_pip: false)
      end

      it "points a symlink to an unversioned brewed Python at its stable opt prefix" do
        cellar_python = HOMEBREW_CELLAR/"python/3.9.1/bin/python3"
        cellar_python.dirname.mkpath
        FileUtils.touch cellar_python
        allow(formula).to receive(:system) do
          src_bin.mkpath
          (src_bin/"python").make_symlink cellar_python
        end

        virtualenv.create

        expect((src_bin/"python").readlink).to eq(HOMEBREW_PREFIX/"opt/python/bin/python3")
      end

      it "leaves a venv made by a Python outside the Cellar alone", :aggregate_failures do
        allow(formula).to receive(:system) do
          src_bin.mkpath
          (src_bin/"python").make_symlink "/usr/bin/python3"
          (dir/"pyvenv.cfg").write "home = /usr/bin\n"
        end

        virtualenv.create

        expect((src_bin/"python").readlink).to eq(Pathname("/usr/bin/python3"))
        expect((dir/"pyvenv.cfg").read).to eq("home = /usr/bin\n")
      end

      it "links lib64 to lib and removes the activate scripts", :aggregate_failures do
        allow(formula).to receive(:system) do
          src_bin.mkpath
          FileUtils.touch [src_bin/"activate", src_bin/"Activate.ps1", src_bin/"pip"]
        end

        virtualenv.create

        expect((dir/"lib64").readlink).to eq(Pathname("lib"))
        expect(src_bin.children).to contain_exactly(src_bin/"pip")
      end

      it "does not recreate an existing venv" do
        src_bin.mkpath
        FileUtils.touch src_bin/"python"

        expect(formula).not_to receive(:system)

        virtualenv.create
      end
    end

    describe "#create with a versioned brewed Python" do
      def cellar_python = HOMEBREW_CELLAR/"python@3.14/3.14.2"

      def opt_python = HOMEBREW_PREFIX/"opt/python@3.14"

      def framework = "Frameworks/Python.framework/Versions/3.14"

      before do
        (cellar_python/"bin").mkpath
        FileUtils.touch cellar_python/"bin/python3.14"
        allow(formula).to receive(:system) do
          src_bin.mkpath
          (src_bin/"python").make_symlink cellar_python/"bin/python3.14"
          (dir/"lib/python3.14").mkpath
          (dir/"lib/python3.14/orig-prefix.txt").write "#{cellar_python}/#{framework}"
          (dir/"pyvenv.cfg").write "home = #{cellar_python}/#{framework}/bin\nversion = 3.14.2\n"
        end
      end

      it "points the venv's Cellar paths at the stable opt prefix", :aggregate_failures do
        virtualenv.create

        expect((src_bin/"python").readlink).to eq(opt_python/"bin/python3.14")
        expect((dir/"lib/python3.14/orig-prefix.txt").read).to eq("#{opt_python}/#{framework}")
        expect((dir/"pyvenv.cfg").read).to eq("home = #{opt_python}/bin\nversion = 3.14.2\n")
      end
    end

    describe "#site_packages" do
      it "is inside the venv for the version of its Python" do
        allow(Utils).to receive(:popen_read_text).with("python", "--version", err: :out).and_return("Python 3.14.2\n")

        expect(virtualenv.site_packages).to eq(dir/"lib/python3.14/site-packages")
      end
    end

    describe "#pip_install" do
      it "accepts a string", :aggregate_failures do
        expect(formula).to receive(:std_pip_args).with(prefix:          false,
                                                       build_isolation: true).and_return(["--std-pip-args"])
        expect(formula).to receive(:system)
          .with("python", "-m", "pip", "--python=#{dir}/bin/python", "install", "--std-pip-args", "foo")
          .and_return(true)
        virtualenv.pip_install "foo"
      end

      it "accepts a multi-line strings", :aggregate_failures do
        expect(formula).to receive(:std_pip_args).with(prefix:          false,
                                                       build_isolation: true).and_return(["--std-pip-args"])
        expect(formula).to receive(:system)
          .with("python", "-m", "pip", "--python=#{dir}/bin/python", "install", "--std-pip-args", "foo", "bar")
          .and_return(true)

        virtualenv.pip_install <<~EOS
          foo
          bar
        EOS
      end

      it "works without build isolation", :aggregate_failures do
        expect(formula).to receive(:std_pip_args).with(prefix:          false,
                                                       build_isolation: false).and_return(["--std-pip-args"])
        expect(formula).to receive(:system)
          .with("python", "-m", "pip", "--python=#{dir}/bin/python", "install", "--std-pip-args", "foo")
          .and_return(true)
        virtualenv.pip_install("foo", build_isolation: false)
      end
    end

    describe "#pip_install with an array of packages" do
      let(:pip_args) { ["python", "-m", "pip", "--python=#{dir}/bin/python", "install", "--std-pip-args"] }

      it "accepts an array", :aggregate_failures do
        expect(formula).to receive(:std_pip_args).with(prefix:          false,
                                                       build_isolation: true).twice.and_return(["--std-pip-args"])
        expect(formula).to receive(:system).with(*pip_args, "foo").and_return(true)
        expect(formula).to receive(:system).with(*pip_args, "bar").and_return(true)
        virtualenv.pip_install ["foo", "bar"]
      end
    end

    describe "#pip_install with a Resource" do
      let(:pip_arguments) do
        receive(:std_pip_args).with(prefix:          false,
                                    build_isolation: true).and_return(["--std-pip-args"])
      end

      let(:system_call) do
        receive(:system)
          .with("python", "-m", "pip", "--python=#{dir}/bin/python", "install", "--std-pip-args", Pathname.pwd)
          .and_return(true)
      end

      it "installs the resource", :aggregate_failures do
        res = Resource.new("test")

        expect(res).to receive(:stage).and_yield
        expect(formula).to pip_arguments
        expect(formula).to system_call

        virtualenv.pip_install res
      end
    end

    shared_context "for #pip_install_and_link" do
      let(:dest_bin) { formula.bin }

      let(:dest_man) { formula.man }

      def add_files(directory, *paths)
        paths.each { |path| write_test_file(directory/path, "") }
        Dir.glob(directory/"**/*")
      end

      def expect_link(source, destination)
        expect(destination).to exist.and be_a_symlink
        expect(destination.realpath).to eq(source.realpath)
      end
    end

    describe "#pip_install_and_link with new scripts" do
      include_context "for #pip_install_and_link"

      before { src_bin.mkpath }

      it "starts without the new script", :aggregate_failures do
        expect(src_bin/"kilroy").not_to exist
        expect(dest_bin/"kilroy").not_to exist
      end
    end

    describe "#pip_install_and_link script installation" do
      include_context "for #pip_install_and_link"

      before do
        src_bin.mkpath
        bin_before = add_files(src_bin, "irrelevant")
        bin_after = add_files(src_bin, "kilroy")

        allow(virtualenv).to receive(:pip_install).with("foo", { build_isolation: true })
        allow(Dir).to receive(:[]).with(src_bin/"*").twice.and_return(bin_before, bin_after)
      end

      it "links only the newly installed script", :aggregate_failures do
        expect(virtualenv).to receive(:pip_install).with("foo", { build_isolation: true })
        expect(Dir).to receive(:[]).with(src_bin/"*").twice
        virtualenv.pip_install_and_link("foo", link_manpages: false)
        expect(src_bin/"kilroy").to exist
        expect_link(src_bin/"kilroy", dest_bin/"kilroy")
      end

      it "does not link a pre-existing script" do
        virtualenv.pip_install_and_link("foo", link_manpages: false)
        expect(dest_bin/"irrelevant").not_to exist
      end
    end

    describe "#pip_install_and_link with manpages" do
      include_context "for #pip_install_and_link"

      let(:src_man) { dir/"share/man" }

      it "starts without the new manpages", :aggregate_failures do
        expect(src_man/"man1/kilroy.1").not_to exist
        expect([dest_man/"man1", dest_man/"man3", dest_man/"man5"]).to all(not_to_exist)
      end
    end

    describe "#pip_install_and_link manpage installation" do
      include_context "for #pip_install_and_link"

      let(:src_man) { dir/"share/man" }

      before do
        man_before = add_files(src_man, "man1/irrelevant.1", "man3/irrelevant.3")
        man_after = add_files(src_man, "man1/kilroy.1", "man5/kilroy.5")

        allow(virtualenv).to receive(:pip_install).with("foo", { build_isolation: true })
        allow(Dir).to receive(:[]).with(src_bin/"*").twice.and_return([])
        allow(Dir).to receive(:[]).with(src_man/"man*/*").twice.and_return(man_before, man_after)
      end

      it "checks the script and manpage directories around installation", :aggregate_failures do
        expect(virtualenv).to receive(:pip_install).with("foo", { build_isolation: true })
        expect(Dir).to receive(:[]).with(src_bin/"*").twice
        expect(Dir).to receive(:[]).with(src_man/"man*/*").twice
        virtualenv.pip_install_and_link("foo", link_manpages: true)
      end

      it "links only the newly installed manpages", :aggregate_failures do
        virtualenv.pip_install_and_link("foo", link_manpages: true)
        expect(src_man/"man1/kilroy.1").to exist
        %w[man1/kilroy.1 man5/kilroy.5].each { |page| expect_link(src_man/page, dest_man/page) }
        expect([dest_man/"man1/irrelevant.1", dest_man/"man3"]).to all(not_to_exist)
      end
    end
  end
end
