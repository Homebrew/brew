# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      private

      sig { params(abi_version: String).void }
      def run_bootstrap_pypy(abi_version)
        pypy = context_path("bin")/"pypy#{abi_version}"
        %w[_sqlite3 _curses syslog gdbm _tkinter].each do |module_name|
          @command.run(pypy, args: ["-c", "import #{module_name}"], print_stdout: false, print_stderr: false)
        end
        site_packages = HOMEBREW_PREFIX/"lib/pypy#{abi_version}/site-packages"
        libexec_site_packages = context_path("libexec")/"lib/pypy#{abi_version}/site-packages"
        scripts_folder = HOMEBREW_PREFIX/"share/pypy#{abi_version}"
        site_packages.mkpath
        FileUtils.touch site_packages/".keepme"
        FileUtils.rm_rf libexec_site_packages
        libexec_site_packages.parent.install_symlink site_packages
        if abi_version == "3.9"
          if scripts_folder.symlink?
            scripts_folder.unlink
            scripts_folder.install_symlink context_path("pkgshare").children
          end
          unless (context_path("libexec")/"bin").exist?
            context_path("libexec").install_symlink scripts_folder => "bin"
          end
        end
        scripts_folder.mkpath
        (libexec_site_packages.parent/"distutils/distutils.cfg").atomic_write <<~INI
          [install]
          install-scripts=#{scripts_folder}
        INI
        require "unpack_strategy"
        %w[setuptools pip].each do |package|
          archive = context_path("libexec")/"post-install-resources/#{package}.tar.gz"
          raise ArgumentError, "PyPy bootstrap archive is missing: #{archive}" unless archive.file?

          Dir.mktmpdir("homebrew-pypy-#{package}", HOMEBREW_TEMP) do |temporary_directory|
            temporary_path = Pathname(temporary_directory)
            UnpackStrategy.detect(archive).extract(to: temporary_path)
            children = temporary_path.children
            source_path = if children.one? && children.fetch(0).directory?
              children.fetch(0)
            else
              temporary_path
            end
            Dir.chdir(source_path) do
              run_command pypy, "-s", "setup.py", "--no-user-cfg", "install", "--force", "--verbose"
            end
          end
        end
        context_path("bin").install_symlink scripts_folder/"pip#{abi_version}" => "pip_pypy#{abi_version}"
        prefix_links = [context_path("bin")/"pip_pypy#{abi_version}"]
        if context_name == "pypy3"
          context_path("bin").install_symlink "pip_pypy#{abi_version}" => "pip_pypy3"
          prefix_links << (context_path("bin")/"pip_pypy3")
        end
        (HOMEBREW_PREFIX/"bin").install_symlink prefix_links
      end
    end
  end
end
