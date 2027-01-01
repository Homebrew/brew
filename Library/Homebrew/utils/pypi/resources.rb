# typed: strict
# frozen_string_literal: true

module PyPI
  # Keep unchanged, test and livechecked resources intact while rebuilding the resource list.
  class ResourceSection
    include Utils::Output::Mixin

    sig { returns(T::Set[String]) }
    attr_reader :non_pypi_resource_names

    # Patched resources that were removed, renamed or need a new block.
    sig { returns(T::Array[String]) }
    attr_reader :dropped_patches

    sig { returns(String) }
    attr_reader :errors

    sig { params(formula: Formula).void }
    def initialize(formula)
      @formula_name = T.let(formula.name, String)
      resources = formula.resources
      tests, packages = resources.reject(&:livecheck_defined?).partition(&:test?)
      non_pypi = packages.reject do |resource|
        resource.url&.start_with?(PYTHONHOSTED_URL_PREFIX)
      end
      @non_pypi_resource_names = T.let(non_pypi.to_set(&:name), T::Set[String])
      patched = packages.reject { |resource| resource.patches.empty? }
      @dropped_patches = T.let(patched.map(&:name), T::Array[String])
      @tests = T.let(tests.to_set(&:name), T::Set[String])
      by_name = resources.to_h { |resource| [resource.name, resource] }
      @resources = T.let(by_name, T::Hash[String, Resource])
      @blocks = T.let(Utils::AST.resource_blocks_from_formula(formula.path.read), T::Hash[String, String])
      @stanzas = T.let(+"", String)
      @errors = T.let(+"", String)
    end

    sig { params(package: Package, show_info: T::Boolean, ignore_errors: T::Boolean).void }
    def add(package, show_info:, ignore_errors:)
      package_name = package.name
      existing_resource = @resources[package_name] if package_name
      return if existing_resource&.livecheck_defined?

      ohai "Getting PyPI info for \"#{package}\"" if show_info
      release = package.pypi_info(ignore_errors:, existing_resource:)
      package_error = release&.error
      if package_error.blank?
        # Fail if unable to find name, url or checksum for any resource
        if release.nil?
          unless ignore_errors
            odie "Unable to resolve some dependencies. Please update the resources for \"#{@formula_name}\" manually."
          end

          package_error = "unknown failure"
        elsif (url = release.url).blank? || (checksum = release.checksum).blank?
          unless ignore_errors
            odie <<~EOS
              Unable to find the URL and/or sha256 for the "#{release.name}" resource.
              Please update the resources for "#{@formula_name}" manually.
            EOS
          end

          package_error = "unable to find URL and/or sha256"
        else
          name = release.name
          existing_is_non_pypi = !@non_pypi_resource_names.delete?(name).nil?

          if (existing_resource = @resources[name]) &&
             (existing_block = @blocks[name]) &&
             ((existing_resource.url == url && existing_resource.checksum&.hexdigest == checksum) ||
              (existing_is_non_pypi && existing_resource.version.to_s == release.version) ||
              (existing_block = Utils::AST.update_resource_block(name, existing_block, url:, checksum:)))
            @dropped_patches.delete(name)
            @stanzas << "  #{existing_block}\n\n"
            return
          end
          # Append indented resource block
          @stanzas << <<-EOS
  resource "#{name}" do
    url "#{url}"
    sha256 "#{checksum}"
  end

          EOS
        end
      end

      return if package_error.blank?

      # Leave a placeholder for formula author to investigate
      @errors << "  # RESOURCE-ERROR: Unable to resolve \"#{package}\" (#{package_error})\n"
    end

    sig { params(formula: Formula, print_only: T::Boolean, quiet: T::Boolean).void }
    def write(formula, print_only:, quiet:)
      opoo "Patches not kept for resources: #{dropped_patches.join(", ")}" if dropped_patches.any?

      if print_only
        puts to_s.chomp
        return
      end

      formula_path = formula.path
      odie <<~EOS unless non_pypi_resource_names.empty?
        "#{@formula_name}" contains non-PyPI resources: #{non_pypi_resource_names.sort.join(", ")}
        Please update the resources manually.
      EOS

      ohai "Updating resource blocks" unless quiet
      formula_ast = Utils::AST::FormulaAST.new(formula_path.read)
      if formula_ast.replace_resource_stanzas(
        to_s,
        replace_existing:   formula.resources.any? { |resource| !resource.name.start_with?("homebrew-") },
        preserve_livecheck: true,
      ) == :multiple_groups
        odie "Unable to update resource blocks for \"#{@formula_name}\" automatically. Please update them manually."
      end
      formula_path.atomic_write(formula_ast.process)

      ofail "Unable to resolve some dependencies. Please check #{formula_path} for RESOURCE-ERROR comments." if
        errors.present?
    end

    sig { returns(String) }
    def to_s
      tests = @tests.sort.map { |name| "  #{@blocks[name]}\n\n" }.join
      [errors.presence, @stanzas + tests].compact.join("\n")
    end
  end
  private_constant :ResourceSection

  # Return true if resources were checked (even if no change).
  sig {
    params(
      formula:                      Formula,
      version:                      T.nilable(String),
      package_name:                 T.nilable(String),
      extra_packages:               T.nilable(T::Array[String]),
      exclude_packages:             T.nilable(T::Array[String]),
      dependencies:                 T.nilable(T::Array[String]),
      install_dependencies:         T::Boolean,
      print_only:                   T::Boolean,
      quiet:                        T::Boolean,
      verbose:                      T::Boolean,
      ignore_errors:                T::Boolean,
      ignore_non_pypi_packages:     T::Boolean,
      ignore_main_package_cooldown: T::Boolean,
    ).returns(T::Boolean)
  }
  def self.update_python_resources!(formula, version: nil, package_name: nil, extra_packages: nil,
                                    exclude_packages: nil, dependencies: nil, install_dependencies: false,
                                    print_only: false, quiet: false, verbose: false,
                                    ignore_errors: false, ignore_non_pypi_packages: false,
                                    ignore_main_package_cooldown: false)
    pypi_packages_info = formula.pypi_packages_info
    if pypi_packages_info && [package_name, extra_packages, exclude_packages, dependencies].all?(&:blank?)
      package_name = pypi_packages_info.package_name
      extra_packages = pypi_packages_info.extra_packages
      exclude_packages = pypi_packages_info.exclude_packages
      dependencies = pypi_packages_info.dependencies
    end

    ensure_dependencies(formula.name, Array(dependencies), install_dependencies:)

    main_package = self.main_package(formula, package_name:, version:,
                                              ignore_cooldown: ignore_main_package_cooldown)
    main_is_source = main_package.is_a?(Resource) || main_package == formula.stable&.url
    if main_package.nil?
      odie "The main package was skipped but no PyPI `extra_packages` were provided." if extra_packages.blank?
    elsif version.present? && main_is_source && (pypi_packages_info.nil? || formula.version.to_s != version)
      return false if ignore_non_pypi_packages

      odie "The main package is not a PyPI package, meaning that version-only updates cannot be \
        performed. Please update its URL manually."
    end

    python_name, newest_python = python_interpreter(formula)

    extra_packages = Array(extra_packages).map { |package| package_requirement(package) }
    exclude_packages = (Array(exclude_packages) + %w[argparse pip wsgiref])
                       .map { |package| package_requirement(package) }
    if newest_python && newest_python.version < Version.new("3.12")
      exclude_packages.append("setuptools")
    end

    input_packages = self.input_packages(main_package, extra_packages)

    section = ResourceSection.new(formula)

    require "formula"
    Formula[python_name].ensure_installed!

    # Resolve the dependency tree of all input packages
    show_info = !print_only && !quiet
    ohai "Retrieving PyPI dependencies for \"#{format_pip_command(input_packages)}\"..." if show_info

    print_stderr = verbose && show_info

    found_packages = pip_report(input_packages, python_name:, print_stderr:)
    found_main_package = resolved_main_package(main_package, extra_packages, found_packages)

    # Resolve the dependency tree of excluded packages to prune the above
    populate_resources(section, found_packages, exclude_packages, extra_packages, found_main_package,
                       python_name:, print_stderr:, show_info:, ignore_errors:)

    section.write(formula, print_only:, quiet:)

    true
  end

  sig { params(formula: Formula).returns([String, T.nilable(Formula)]) }
  def self.python_interpreter(formula)
    python_deps = formula.deps
                         .select { |d| d.name.match?(/^python(@.+)?$/) }
                         .map(&:to_formula)
                         .sort_by(&:version)
                         .reverse
    python_name = (python_deps.find(&:any_version_installed?) || python_deps.first)&.name || "python"
    [python_name, python_deps.first]
  end
  private_class_method :python_interpreter

  sig {
    params(section: ResourceSection, found_packages: T::Array[Package], exclude_packages: T::Array[String],
           extra_packages: T::Array[String], main_package: T.nilable(Package), python_name: String,
           print_stderr: T::Boolean, show_info: T::Boolean, ignore_errors: T::Boolean)
      .void
  }
  def self.populate_resources(section, found_packages, exclude_packages, extra_packages, main_package,
                              python_name:, print_stderr:, show_info:, ignore_errors:)
    extra_names = extra_packages.map { |requirement| requirement_name(requirement) }
    exclude_names = [main_package&.name].compact

    # Keep packages we've explicitly requested as an extra package
    excludable_names = found_packages.map(&:name) - extra_names
    exclude_packages.select! { |requirement| excludable_names.include?(requirement_name(requirement)) }
    if exclude_packages.present?
      ohai "Retrieving PyPI dependencies for excluded \"#{exclude_packages.join(" ")}\"..." if show_info
      # Keep extra_packages even if they are dependencies of exclude_packages
      exclude_names |= pip_report(exclude_packages, python_name:, print_stderr:).map(&:name) - extra_names
    end

    found_packages.each do |package|
      if exclude_names.delete(package.name)
        ohai "Excluding \"#{package}\"" if show_info
        next
      end
      section.add(package, show_info:, ignore_errors:)
    end

    odie "Excluded superfluous packages: #{exclude_names.join(", ")}" if exclude_names.any?
  end
  private_class_method :populate_resources

  # Get the main package from pip's result, as only pip knows the name and version of a non-PyPI package.
  sig {
    params(main_package: T.nilable(T.any(String, Resource)), extra_packages: T::Array[String],
           found_packages: T::Array[Package]).returns(T.nilable(Package))
  }
  private_class_method def self.resolved_main_package(main_package, extra_packages, found_packages)
    return if main_package.nil?

    main_name = requirement_name(main_package.to_s)
    # Extra packages cannot be URLs, so only the main package can be direct.
    package = found_packages.find(&:direct) || found_packages.find { |found| found.name == main_name }
    odie "Excluded superfluous packages: #{main_name}" if package.nil?

    # The version of a non-PyPI package is only known now, so check for conflicts again.
    input_packages(package.to_s, extra_packages) if package.direct
    package
  end

  sig { params(formula_name: String, dependencies: T::Array[String], install_dependencies: T::Boolean).void }
  private_class_method def self.ensure_dependencies(formula_name, dependencies, install_dependencies:)
    missing_dependencies = dependencies.reject do |dependency|
      Formula[dependency].any_version_installed?
    rescue FormulaUnavailableError
      odie "Formula \"#{dependency}\" not found but it is a dependency to update \"#{formula_name}\" resources."
    end
    return if missing_dependencies.empty?

    missing_msg = "formulae required to update \"#{formula_name}\" resources: #{missing_dependencies.join(", ")}"
    odie "Missing #{missing_msg}" unless install_dependencies
    ohai "Installing #{missing_msg}"
    missing_dependencies.each { |dep| Formula[dep].ensure_installed! }
  end
end
