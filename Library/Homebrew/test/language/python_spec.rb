# typed: strict
# frozen_string_literal: true

require "language/python"

RSpec.describe Language::Python do
  sig { params(python: String, version_output: String).void }
  def stub_python_version(python, version_output)
    allow(Utils).to receive(:popen_read_text).with(python, "--version", err: :out).and_return(version_output)
  end

  describe ".direct_dependency_paths" do
    it "returns unique stable paths for tap-qualified direct Python dependencies" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tgz"

        depends_on "homebrew/core/python@3.14" => :build
        depends_on "homebrew/core/python@3.14" => :test
        depends_on "python-setuptools"
      end

      expect(described_class.direct_dependency_paths(f)).to eq(
        "python@3.14" => HOMEBREW_PREFIX/"opt/python@3.14/bin/python3.14",
      )
    end

    it "can limit paths to required Python dependencies" do
      f = formula "foo" do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tgz"

        depends_on "python@3.13"
        depends_on "python@3.14" => :build
      end

      expect(described_class.direct_dependency_paths(f, required: true)).to eq(
        "python@3.13" => HOMEBREW_PREFIX/"opt/python@3.13/bin/python3.13",
      )
    end
  end

  describe "#major_minor_version" do
    it "returns a Version for Python 2" do
      allow(Utils).to receive(:popen_read_text).with("python", "--version", err: :out).and_return("Python 2.7.18\n")

      expect(described_class.major_minor_version("python")).to eq(Version.new("2.7"))
    end
  end

  describe ".each_python" do
    it "deprecates implicit Python dependency iteration" do
      allow(Formulary).to receive(:factory).and_return(instance_double(Formula, to_s: "python"))

      expect { described_class.each_python(instance_double(BuildOptions, without?: true)) }
        .to raise_error(MethodDeprecatedError, /Language::Python.each_python.*Formula#python3/)
    end

    context "when the deprecation only warns" do
      sig { returns(BuildOptions) }
      def build_without_pypy3
        BuildOptions.new(Options.create(%w[--with-python@3 --with-pypy]),
                         Options.create(%w[--with-python@3 --with-pypy --with-pypy3]))
      end

      before do
        Homebrew.raise_deprecation_exceptions = false
        %w[python@3 pypy pypy3].each { |name| stub_formula_loader formula(name, url: "https://brew.sh/#{name}-1.0.tgz") }
        (HOMEBREW_CELLAR/"python@3/1.0/bin").mkpath
        stub_python_version("python3", "Python 3.14.2\n")
        stub_python_version("pypy", "Python 2.7.18\n")
        ENV["PYTHONPATH"] = "/original/pythonpath"
      end

      it "yields each wanted Python with its version and the PYTHONPATH it needs", :aggregate_failures do
        yielded = T.let([], T::Array[[String, T.nilable(Version), T.nilable(String)]])

        expect do
          described_class.each_python(build_without_pypy3) do |python, version|
            yielded << [python, version, ENV.fetch("PYTHONPATH", nil)]
          end
        end.to output(/Language::Python.each_python is deprecated/).to_stderr
        expect(yielded).to eq([
          ["python3", Version.new("3.14"), nil],
          ["pypy", Version.new("2.7"), "#{HOMEBREW_PREFIX}/site-packages"],
        ])
      end

      it "restores PYTHONPATH afterwards", :aggregate_failures do
        expect { described_class.each_python(build_without_pypy3) }
          .to output(/Language::Python.each_python is deprecated/).to_stderr
        expect(ENV.fetch("PYTHONPATH")).to eq("/original/pythonpath")
      end
    end
  end

  describe "#site_packages" do
    it "gives a different location between PyPy and Python 2" do
      allow(described_class).to receive(:major_minor_version).with("python").and_return(Version.new("2.7"))

      expect(described_class.site_packages("python")).not_to eql(described_class.site_packages("pypy"))
    end

    it "deprecates the implicit Python interpreter" do
      allow(described_class).to receive(:major_minor_version).and_return(Version.new("3.7"))

      expect { described_class.site_packages }
        .to raise_error(MethodDeprecatedError, /Language::Python.site_packages.*explicit Python interpreter/)
    end

    it "falls back to Python 3.7 for the implicit Python interpreter", :aggregate_failures do
      Homebrew.raise_deprecation_exceptions = false
      stub_python_version("python3.7", "Python 3.7.17\n")

      expect { expect(described_class.site_packages).to eq("lib/python3.7/site-packages") }
        .to output(/Language::Python.site_packages without an interpreter is deprecated/).to_stderr
    end
  end

  describe ".homebrew_site_packages" do
    before do
      allow(described_class).to receive(:major_minor_version).and_return(Version.new("3.14"))
    end

    it "deprecates the Homebrew site packages helper" do
      expect { described_class.homebrew_site_packages("python3") }
        .to raise_error(MethodDeprecatedError, %r{Language::Python.homebrew_site_packages.*HOMEBREW_PREFIX/})
    end

    it "still returns the Homebrew site packages location" do
      allow(described_class).to receive(:odeprecated)

      expect(described_class.homebrew_site_packages("python3")).to eq(HOMEBREW_PREFIX/"lib/python3.14/site-packages")
    end
  end

  describe ".reads_brewed_pth_files?" do
    it "deprecates the brewed pth file probe" do
      allow(described_class).to receive(:major_minor_version).and_return(Version.new("3.14"))

      expect { described_class.reads_brewed_pth_files?("python3") }
        .to raise_error(MethodDeprecatedError, /Language::Python.reads_brewed_pth_files\?.*virtualenv/)
    end

    context "when the deprecation only warns" do
      sig { returns(Pathname) }
      def site_packages = HOMEBREW_PREFIX/"lib/python3.14/site-packages"

      sig { returns(Pathname) }
      def probe_file = site_packages/"homebrew-pth-probe.pth"

      before do
        Homebrew.raise_deprecation_exceptions = false
        stub_python_version("python3", "Python 3.14.2\n")
      end

      it "is false without a brewed site-packages directory", :aggregate_failures do
        expect(SystemCommand).not_to receive(:quiet_system)

        expect { expect(described_class.reads_brewed_pth_files?("python3")).to be(false) }
          .to output(/Language::Python.reads_brewed_pth_files\? is deprecated/).to_stderr
      end

      it "is false when the brewed site-packages directory is not writable", :aggregate_failures do
        site_packages.mkpath
        site_packages.chmod 0555
        skip "The current user can still write to site-packages." if site_packages.writable?
        expect(SystemCommand).not_to receive(:quiet_system)

        expect { expect(described_class.reads_brewed_pth_files?("python3")).to be(false) }
          .to output(/Language::Python.reads_brewed_pth_files\? is deprecated/).to_stderr
      end

      it "asks Python whether it loaded a temporary probe pth file", :aggregate_failures do
        site_packages.mkpath
        expect(SystemCommand).to receive(:quiet_system)
          .with("python3", "-c", "import site; assert(site.homebrew_was_here)") do
            expect(probe_file.read).to eq("import site; site.homebrew_was_here = True")
            true
          end

        expect { expect(described_class.reads_brewed_pth_files?("python3")).to be(true) }
          .to output(/Language::Python.reads_brewed_pth_files\? is deprecated/).to_stderr
        expect(probe_file).not_to exist
      end

      it "removes the probe pth file when Python did not load it", :aggregate_failures do
        site_packages.mkpath
        allow(SystemCommand).to receive(:quiet_system).and_return(false)

        expect { expect(described_class.reads_brewed_pth_files?("python3")).to be(false) }
          .to output(/Language::Python.reads_brewed_pth_files\? is deprecated/).to_stderr
        expect(probe_file).not_to exist
      end
    end
  end

  describe ".in_sys_path?" do
    it "deprecates the Python path probe" do
      allow(SystemCommand).to receive(:quiet_system).and_return(true)

      expect { described_class.in_sys_path?("python3", Pathname("/tmp/site-packages")) }
        .to raise_error(MethodDeprecatedError, /Language::Python.in_sys_path\?.*sys.path/)
    end

    it "still asks Python whether the path is in sys.path", :aggregate_failures do
      Homebrew.raise_deprecation_exceptions = false
      allow(SystemCommand).to receive(:quiet_system)
        .with("python3", "-c", %r{sys\.path\]\.index\(os\.path\.realpath\("/tmp/site-packages"\)\)})
        .and_return(true)

      expect { expect(described_class.in_sys_path?("python3", Pathname("/tmp/site-packages"))).to be(true) }
        .to output(/Language::Python.in_sys_path\? is deprecated/).to_stderr
    end
  end

  describe ".user_site_packages" do
    it "deprecates the user site packages helper" do
      allow(Utils).to receive(:popen_read_text).and_return("/tmp/site-packages\n")

      expect { described_class.user_site_packages("python3") }
        .to raise_error(MethodDeprecatedError, /Language::Python.user_site_packages.*site.getusersitepackages/)
    end

    it "still returns the user site packages path" do
      allow(described_class).to receive(:odeprecated)
      allow(Utils).to receive(:popen_read_text)
        .with("python3", "-c", "import site; print(site.getusersitepackages())", err: :err)
        .and_return("/tmp/site-packages\n")

      expect(described_class.user_site_packages("python3")).to eq(Pathname("/tmp/site-packages"))
    end
  end
end
