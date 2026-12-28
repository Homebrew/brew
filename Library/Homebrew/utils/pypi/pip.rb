# typed: strict
# frozen_string_literal: true

module PyPI
  sig { params(name: String).returns(String) }
  def self.normalize_python_package(name)
    # This normalization is defined in the PyPA packaging specifications;
    # https://packaging.python.org/en/latest/specifications/name-normalization/#name-normalization
    name.gsub(/[-_.]+/, "-").downcase
  end

  # Render source resources as URLs in pip command diagnostics.
  sig { params(command: T::Array[T.any(String, Pathname, Resource)]).returns(String) }
  def self.format_pip_command(command)
    command.map { |argument| argument.is_a?(Resource) ? argument.url : argument }.join(" ")
  end

  sig { params(command: T::Array[T.any(String, Pathname, Resource)], print_stderr: T::Boolean).returns(String) }
  def self.pip_output(command, print_stderr: false)
    Sandbox.ensure_sandbox_available!
    if Sandbox.avoid_nested_sandboxing?
      raise "Python metadata inspection needs Homebrew's sandbox, which cannot run inside another sandbox."
    end

    unless Sandbox.full_write_isolation?
      opoo <<~EOS
        The sandbox cannot restrict file permissions or ownership.
        Python metadata inspection uses the available sandbox protections.
      EOS
    end

    Dir.mktmpdir("homebrew-pypi", HOMEBREW_TEMP) do |directory|
      directory = Pathname(directory)
      command = command.each_with_index.map do |argument, index|
        next argument unless argument.is_a?(Resource)

        argument.fetch(quiet: !print_stderr, skip_patches: true)
        source = directory/"source-#{index}"
        source.mkpath
        source.cd { argument.downloader.stage { source = Pathname.pwd } }
        source
      end

      sandbox_env = ENV.to_h.select do |key, _value|
        key.match?(/\A(?:HOMEBREW_(?:LIBRARY|PREFIX|GIT)|(?:https?|all|no)_proxy)\z/i)
      end
      secrets = sandbox_env.filter_map { |key, value| value.presence if key.match?(/\A(?:https?|all)_proxy\z/i) }
      # Command diagnostics shell-escape URLs, but printed output can contain the original values.
      secrets += secrets.map { |secret| secret.shellescape.gsub('\=', "=") }
      sandbox_env = sandbox_env.map { |key, value| "#{key}=#{value}" }
      Sandbox.for_operation(write_paths: [directory], network_access: true)
             .capture("/usr/bin/env", args: ["-i", "PATH=#{ENV.fetch("PATH")}", *sandbox_env, "HOME=#{directory}",
                                             "TMPDIR=#{directory}", "PIP_CACHE_DIR=#{directory}/cache",
                                             "PIP_CONFIG_FILE=#{File::NULL}", "PIP_REQUIRE_VIRTUALENV=false",
                                             *command],
                                     chdir: directory, print_stderr:, secrets:).stdout
    end
  end

  sig {
    params(
      packages: T::Array[Package], python_name: String, print_stderr: T::Boolean,
      ignore_cooldown_package: T.nilable(Package)
    ).returns(T::Array[Package])
  }
  def self.pip_report(packages, python_name: "python", print_stderr: false, ignore_cooldown_package: nil)
    return [] if packages.blank?

    # Delay packages published in the last day so resource resolution is less
    # likely to pick a freshly compromised PyPI release. A cooldown-exempt main
    # package (third-party taps only) is passed by its direct sdist URL so pip's
    # index upload-time filter cannot hide a just-published release; its
    # dependencies stay index-resolved and cooled.
    requirements = packages.map do |package|
      exempt = ignore_cooldown_package && package == ignore_cooldown_package && package.valid_pypi_package?
      next package.requirement unless exempt

      name, sdist_url = package.pypi_info
      next package.to_s if sdist_url.blank?

      # PEP 508 direct reference. Any extras are preserved so their dependencies
      # still resolve, while the URL bypasses the index upload-time filter.
      extras = package.extras.presence
      next sdist_url unless extras

      "#{name}[#{extras.join(",")}] @ #{sdist_url}"
    end

    command = [
      Utils::Path.formula_opt_libexec(python_name)/"bin/python",
      "-m", "pip", "install", "-q", "--disable-pip-version-check",
      "--dry-run", "--ignore-installed",
      "--uploaded-prior-to=P#{Homebrew::RELEASE_COOLDOWN_DAYS}D",
      "--report=/dev/stdout", *requirements
    ]
    pip_output = begin
      PyPI.pip_output(command, print_stderr:)
    rescue ErrorDuringExecution => e
      check_main_source(packages, python_name:)

      pip_errors = if print_stderr
        []
      else
        Tty.strip_ansi(e.stderr).lines(chomp: true)
      end
      if e.stderr.include?("No matching distribution found")
        cooldown = Utils.pluralize("day", Homebrew::RELEASE_COOLDOWN_DAYS, include_count: true)
        pip_errors << "PyPI releases uploaded in the last #{cooldown} are skipped."
      end
      odie <<~EOS
        Unable to determine dependencies for "#{packages.join(" ")}" because of a failure when running
        `#{format_pip_command(command)}`.
        #{[*pip_errors, "Please update the resources manually."].join("\n")}
      EOS
    end
    pip_report_to_packages(JSON.parse(pip_output)).uniq
  end

  # Check whether a non-PyPI main package fails by itself or conflicts with the extra packages.
  sig { params(packages: T::Array[Package], python_name: String).void }
  private_class_method def self.check_main_source(packages, python_name:)
    main_package, *extra_packages = packages
    return if main_package.nil? || extra_packages.empty?
    return if main_package.valid_pypi_package?

    command =
      [Utils::Path.formula_opt_libexec(python_name)/"bin/python", "-m", "pip", "install", "-q", "--no-deps",
       "--dry-run", "--ignore-installed", "--report", "/dev/stdout", main_package.requirement]
    pip_output = begin
      PyPI.pip_output(command)
    rescue ErrorDuringExecution
      raise ArgumentError, <<~EOS
        Unable to determine metadata for "#{main_package}" because of a failure when running
        `#{format_pip_command(command)}`.
      EOS
    end
    input_packages(pip_report_to_packages(JSON.parse(pip_output)).first, extra_packages,
                   ignore_non_pypi_packages: true)
  end

  sig { params(report: T::Hash[String, T.untyped]).returns(T::Array[Package]) }
  def self.pip_report_to_packages(report)
    return [] if report.blank?

    report["install"].filter_map do |package|
      name = normalize_python_package(package["metadata"]["name"])
      version = package["metadata"]["version"]

      url = package.dig("download_info", "url")
      checksum = package.dig("download_info", "archive_info", "hashes", "sha256")
      if package["is_direct"] == false && package["is_yanked"] == false &&
         url&.start_with?(PYTHONHOSTED_URL_PREFIX) && url.end_with?(".tar.gz", ".zip") && checksum.present?
        reported_archive = [url, checksum]
      end
      Package.new("#{name}==#{version}", reported_archive:, direct: package.values_at("is_direct", "requested").all?)
    end
  end
end
