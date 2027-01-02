# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class Runner
      sig { params(lib_cellar: Pathname).void }
      def make_cpython_venv_activation_scripts_writable(lib_cellar)
        FileUtils.chmod "u+w", lib_cellar.glob("venv/scripts/**/*").select(&:file?)
      end

      private

      sig { params(step: Step).void }
      def run_install_gzipped_executable(step)
        source = resolve_path(step_path(step, "source"))
        return unless source.exist?

        require "zlib"

        target = resolve_path(step_path(step, "target"))
        target.dirname.mkpath
        temporary_target = target.dirname/".#{target.basename}.install-step"
        FileUtils.rm_f temporary_target
        begin
          Zlib::GzipReader.open(source.to_s) do |gzip|
            IO.copy_stream(gzip, temporary_target.to_s)
          end
          FileUtils.rm_f target
          FileUtils.mv temporary_target, target
          source.unlink
        ensure
          FileUtils.rm_f temporary_target
        end
        target.chmod 0755
      end

      sig { void }
      def run_configure_php
        pear_prefix = context_path("pkgshare")/"pear"
        configure_pear_channels(pear_prefix)

        pecl_path = HOMEBREW_PREFIX/"lib/php/pecl"
        pecl_path.mkpath
        prefix_pecl = context_path("prefix")/"pecl"
        prefix_pecl.unlink if prefix_pecl.symlink?
        File.symlink pecl_path, prefix_pecl unless prefix_pecl.exist?
        php_basename = File.basename(run_command_output(context_path("bin")/"php-config", "--extension-dir").strip)
        (pecl_path/php_basename).mkpath

        version_major_minor = context_version_major_minor
        raise ArgumentError, "PHP configuration requires a version" if version_major_minor.nil?

        pear_dir = if context_name == "php"
          "pear"
        else
          "pear@#{version_major_minor}"
        end
        pear_path = HOMEBREW_PREFIX/"share"/pear_dir
        FileUtils.cp_r "#{pear_prefix}/.", pear_path
        php_ext_dir = context_path("opt_prefix")/"lib/php"/php_basename
        {
          "php_ini"  => context_path("etc")/"php/#{version_major_minor}/php.ini",
          "php_dir"  => pear_path,
          "doc_dir"  => pear_path/"doc",
          "ext_dir"  => pecl_path/php_basename,
          "bin_dir"  => context_path("opt_prefix")/"bin",
          "data_dir" => pear_path/"data",
          "cfg_dir"  => pear_path/"cfg",
          "www_dir"  => pear_path/"htdocs",
          "man_dir"  => HOMEBREW_PREFIX/"share/man",
          "test_dir" => pear_path/"test",
          "php_bin"  => context_path("opt_prefix")/"bin/php",
        }.each do |key, value|
          value.mkpath if /(?<!bin|man)_dir$/.match?(key)
          run_command context_path("bin")/"pear", "config-set", key, value, "system"
        end
        run_command context_path("bin")/"pear", "update-channels"

        conf_d_path = context_path("etc")/"php/#{version_major_minor}/conf.d"
        conf_d_path.mkpath

        # OPcache is part of the PHP binary as of PHP 8.5.
        return unless (php_ext_dir/"opcache.so").exist?

        ext_config_path = conf_d_path/"ext-opcache.ini"
        zend_extension_line = %Q(zend_extension="#{php_ext_dir}/opcache.so")
        if ext_config_path.exist?
          require "utils/inreplace"
          Utils::Inreplace.inreplace(ext_config_path, /^\s*zend_extension\s*=.*$/, zend_extension_line)
        else
          ext_config_path.atomic_write <<~INI
            [opcache]
            #{zend_extension_line}
          INI
        end
      end

      sig { params(pear_prefix: Pathname).void }
      def configure_pear_channels(pear_prefix)
        channels = [pear_prefix/".channels", pear_prefix/".channels/.alias"]
        channels.select(&:directory?).each { |directory| FileUtils.chmod 0755, directory }
        pear_files = %w[.depdblock .filemap .depdb .lock].map { |file| pear_prefix/file }.select(&:file?)
        pear_files.concat(channels.flat_map do |directory|
          directory.directory? ? directory.children.select(&:file?) : []
        end)
        FileUtils.chmod 0644, pear_files
      end

      sig { void }
      def run_configure_gcc_runtime
        return unless Homebrew::SimulateSystem.simulating_or_running_on_linux?

        version_major = context_version_major
        raise ArgumentError, "GCC runtime configuration requires a version" if version_major.nil?

        gcc = context_path("bin")/"gcc-#{version_major}"
        libgcc = Pathname(run_command_output(gcc, "-print-libgcc-file-name").strip).dirname
        require "utils/path"

        glibc_installed = Utils::Path.formula_any_version_installed?("glibc")
        glibc_lib = Utils::Path.formula_opt_lib("glibc")
        crtdir = if glibc_installed
          glibc_lib
        else
          Pathname(run_command_output("/usr/bin/cc", "-print-file-name=crti.o").strip).dirname
        end
        FileUtils.ln_sf Dir[crtdir/"*crt?.o"], libgcc

        specs = libgcc/"specs"
        ohai "Creating the GCC specs file: #{specs}"
        FileUtils.rm_f ["#{specs}.orig", specs]
        system_header_dirs = [HOMEBREW_PREFIX/"include"]
        if glibc_installed
          system_header_dirs << Utils::Path.formula_opt_include("glibc")
        else
          target = run_command_output(gcc, "-print-multiarch").strip
          system_header_dirs += [Pathname("/usr/include")/target, Pathname("/usr/include")]
        end

        specs_string = run_command_output(gcc, "-dumpspecs")
        Pathname("#{specs}.orig").write specs_string
        libdir = if context_name == "gcc"
          HOMEBREW_PREFIX/"lib/gcc/current"
        else
          HOMEBREW_PREFIX/"lib/gcc"/version_major
        end
        link_libgcc = glibc_installed ? "-nostdlib -L#{libgcc} -L#{glibc_lib}" : "+"
        homebrew_rpath = version_major.to_i >= 11
        include_flags = system_header_dirs.map { |p| "-idirafter #{p}" }.join(" ")
        rpath_flag = homebrew_rpath ? "" : " -rpath #{HOMEBREW_PREFIX}/lib"
        # GCC rejects a specs file with two blank lines in a row as malformed.
        rpath_spec = homebrew_rpath ? "\n*homebrew_rpath:\n-rpath #{HOMEBREW_PREFIX}/lib\n" : ""
        specs_string += <<~EOS
          *cpp_unique_options:
          + -isysroot #{HOMEBREW_PREFIX}/nonexistent #{include_flags}

          *link_libgcc:
          #{link_libgcc} -L#{libdir} -L#{HOMEBREW_PREFIX}/lib

          *link:
          + --dynamic-linker #{HOMEBREW_PREFIX}/lib/ld.so -rpath #{libdir}#{rpath_flag}
          #{rpath_spec}
        EOS
        specs_string.gsub!(" %o ", "\\0%(homebrew_rpath) ") if homebrew_rpath
        specs.write specs_string
      end

      sig { void }
      def run_configure_glibc_runtime
        (context_path("lib")/"locale").mkpath
        legacy_formula = context_name != "glibc"
        locales = ENV.filter_map do |key, value|
          next unless key.match?(legacy_formula ? /^LANG$|^LC_/ : /^HOMEBREW_LANG$|^LANG$|^LC_/)
          next if value == "C" || (legacy_formula && value.start_with?("C."))

          value
        end
        locales = (locales + ["en_US.UTF-8"]).sort.uniq
        ohai "Installing locale data for #{locales.join(" ")}"
        locales.each do |locale|
          lang, charmap = locale.split(".", 2)
          next if lang.nil?

          if charmap.present?
            charmap = "UTF-8" if charmap == "utf8"
            run_command context_path("bin")/"localedef", "-i", lang, "-f", charmap, locale
          else
            run_command context_path("bin")/"localedef", "-i", lang, locale
          end
        end

        [[Pathname("/etc/localtime"), context_path("etc")/"localtime"],
         [Pathname("/usr/share/zoneinfo"), context_path("share")/"zoneinfo"]].each do |source, target|
          File.symlink source, target if source.exist? && !target.exist?
        end
      end

      sig { void }
      def run_configure_clang_system
        return unless Homebrew::SimulateSystem.simulating_or_running_on_macos?

        macos_version = MacOS.version
        kernel_version = OS.kernel_version.major
        raise ArgumentError, "Clang system configuration requires a kernel version" if kernel_version.nil?

        kernel_version = kernel_version.to_s
        arch = Hardware::CPU.arch
        config_dir = context_path("etc")/"clang"
        return if [:arm64, :x86_64, :aarch64, arch].uniq.product(
          ["darwin#{kernel_version}", "macosx#{macos_version}"],
        ).all? do |target_arch, system|
          (config_dir/"#{target_arch}-apple-#{system}.cfg").exist?
        end

        require "utils/clang"
        Utils::Clang.write_system_config_files(config_dir:, macos_version:, kernel_version:, arch:)
      end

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

        # Run `pip` from its own wheel, as `ensurepip` does, so it is only installed once.
        pip_wheel = wheels.fetch(1)
        run_command python, "-I", pip_wheel/"pip", "install", "-v", "--no-deps", "--no-index", "--upgrade",
                    "--isolated", "--target=#{site_packages}", *wheels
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
