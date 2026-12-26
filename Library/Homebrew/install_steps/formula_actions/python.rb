# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { void }
      def run_bootstrap_cpython
        ENV.delete("PYTHONPATH")
        version_major_minor = context_version_major_minor
        raise ArgumentError, "CPython bootstrap requires a version" if version_major_minor.nil?

        site_packages = HOMEBREW_PREFIX/"lib/python#{version_major_minor}/site-packages"
        lib_cellar = if Homebrew::SimulateSystem.simulating_or_running_on_macos?
          context_path("frameworks")/"Python.framework/Versions/#{version_major_minor}/lib/python#{version_major_minor}"
        else
          context_path("lib")/"python#{version_major_minor}"
        end
        site_packages_cellar = lib_cellar/"site-packages"
        site_packages.mkpath
        FileUtils.rm_rf site_packages_cellar
        site_packages_cellar.parent.install_symlink site_packages
        FileUtils.rm_r Dir[site_packages/"sitecustomize.py[co]"], force: true
        %w[setuptools distribute pip wheel].each do |package|
          FileUtils.rm_r Dir[site_packages/"#{package}[-_.][0-9]*", site_packages/package], force: true
        end

        python = context_path("bin")/"python#{version_major_minor}"
        run_command python, "-Im", "ensurepip"
        bundled = lib_cellar/"ensurepip/_bundled"
        wheels = [
          bundled/"setuptools-*-py3-none-any.whl",
          bundled/"pip-*-py3-none-any.whl",
          context_path("libexec")/"wheel-*-py3-none-any.whl",
        ].map do |pattern|
          matches = Pathname.glob(pattern)
          raise ArgumentError, "CPython bootstrap wheel must match exactly one path: #{pattern}" unless matches.one?

          matches.fetch(0)
        end

        run_command python, "-Im", "pip", "install", "-v", "--no-deps", "--no-index", "--upgrade", "--isolated",
                    "--target=#{site_packages}", *wheels
        FileUtils.mv (site_packages/"bin").children, context_path("bin")
        (site_packages/"bin").rmdir
        FileUtils.rm_r context_path("bin").glob("pip{,3}"), force: true
        FileUtils.mv context_path("bin")/"wheel", context_path("bin")/"wheel#{version_major_minor}"
        {
          "pip"    => "pip#{version_major_minor}",
          "pip3"   => "pip#{version_major_minor}",
          "wheel"  => "wheel#{version_major_minor}",
          "wheel3" => "wheel#{version_major_minor}",
        }.each do |short_name, long_name|
          (context_path("libexec")/"bin").install_symlink (context_path("bin")/long_name).realpath => short_name
        end
        (HOMEBREW_PREFIX/"bin").install_symlink [context_path("bin")/"wheel#{version_major_minor}",
                                                 context_path("bin")/"pip#{version_major_minor}"]
        make_cpython_venv_activation_scripts_writable(lib_cellar)
        return if version_major_minor != "3.9"

        include_dirs = [HOMEBREW_PREFIX/"include", Utils::Path.formula_opt_include("openssl@3"),
                        Utils::Path.formula_opt_include("sqlite")]
        library_dirs = [HOMEBREW_PREFIX/"lib", Utils::Path.formula_opt_lib("openssl@3"),
                        Utils::Path.formula_opt_lib("sqlite")]
        (lib_cellar/"distutils/distutils.cfg").atomic_write <<~INI
          [install]
          prefix=#{HOMEBREW_PREFIX}
          [build_ext]
          include_dirs=#{include_dirs.join(":")}
          library_dirs=#{library_dirs.join(":")}
        INI
        framework_compat = site_packages/"setuptools/_distutils/command/_framework_compat.py"
        require "utils/inreplace"
        Utils::Inreplace.inreplace(framework_compat, /^(\s+homebrew_prefix\s+=\s+).*/,
                                   "\\1'#{HOMEBREW_PREFIX}'")
      end

      public

      sig { params(lib_cellar: Pathname).void }
      def make_cpython_venv_activation_scripts_writable(lib_cellar)
        FileUtils.chmod "u+w", lib_cellar.glob("venv/scripts/**/*").select(&:file?)
      end
    end
  end
end
