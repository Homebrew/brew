# typed: strict
# frozen_string_literal: true

class SoftwareSpec
  sig { params(name: T.any(Option, String)).returns(T::Boolean) }
  def option_defined?(name)
    options.include?(name)
  end

  sig { params(name: String, description: String).void }
  def option(name, description = "")
    raise ArgumentError, "option name is required" if name.empty?
    raise ArgumentError, "option name must be longer than one character: #{name}" if name.length <= 1
    raise ArgumentError, "option name must not start with dashes: #{name}" if name.start_with?("-")

    options << Option.new(name, description)
  end

  sig { params(hash: T::Hash[T.any(String, T::Array[String]), T.any(String, T::Array[String])]).void }
  def deprecated_option(hash)
    raise ArgumentError, "deprecated_option hash must not be empty" if hash.empty?

    hash.each do |old_options, new_options|
      Array(old_options).each do |old_option|
        Array(new_options).each do |new_option|
          deprecated_option = DeprecatedOption.new(old_option, new_option)
          deprecated_options << deprecated_option

          old_flag = deprecated_option.old_flag
          new_flag = deprecated_option.current_flag
          next unless @flags.include? old_flag

          @flags -= [old_flag]
          @flags |= [new_flag]
          @deprecated_flags << deprecated_option
        end
      end
    end
    @build = BuildOptions.new(Options.create(@flags), options)
  end

  sig {
    params(
      spec:         T.nilable(T.any(String, Symbol,
                                    T::Hash[T.any(String, Symbol, T::Class[Requirement]), T.untyped],
                                    T::Class[Requirement], Dependable)),
      set_in_block: T::Boolean,
      os_scoped:    T::Boolean,
      spec_kwargs:  T.anything,
    ).void
  }
  def depends_on(spec = nil, set_in_block: in_on_system_block?, os_scoped: in_on_os_block?, **spec_kwargs)
    spec = spec_kwargs if spec.nil? && spec_kwargs.present?
    dep = dependency_collector.add(spec)
    record_os_requirement(dep, set_in_block:, os_scoped:) if dep.is_a?(Requirement)
    add_dep_option(dep) if dep
  end

  sig {
    params(
      dep:    T.any(String, T::Hash[T.any(String, Symbol), T.any(Symbol, T::Array[Symbol])]),
      bounds: T::Hash[Symbol, Symbol],
    ).void
  }
  def uses_from_macos(dep, bounds = {})
    if dep.is_a?(Hash)
      bounds = dep.dup
      dep, tags = bounds.shift
      dep = T.cast(dep, String)
      tags = [*tags]
      bounds = T.cast(bounds, T::Hash[Symbol, Symbol])
    else
      tags = []
    end

    depends_on UsesFromMacOSDependency.new(dep, tags, bounds:)
  end

  sig { params(name: T.nilable(T.any(String, Regexp))).returns(Dependencies) }
  def deps(name = nil)
    spec_deps = dependency_collector.deps.dup_without_system_deps
    return spec_deps if name.nil?

    pattern = name.is_a?(Regexp) ? name : Version.formula_optionally_versioned_regex(name)
    Dependencies.new(*spec_deps.select do |dependency|
      dependency.name.match?(pattern) || Utils.name_from_full_name(dependency.name).match?(pattern)
    end)
  end

  sig { returns(Dependencies) }
  def declared_deps
    dependency_collector.deps
  end

  sig { returns(T::Array[Dependency]) }
  def recursive_dependencies
    deps_f = []
    recursive_dependencies = deps.filter_map do |dep|
      deps_f << dep.to_formula
      dep
    rescue TapFormulaUnavailableError
      # Don't complain about missing cross-tap dependencies
      next
    end.uniq
    deps_f.compact.each do |f|
      f.recursive_dependencies.each do |dep|
        recursive_dependencies << dep unless recursive_dependencies.include?(dep)
      end
    end
    recursive_dependencies
  end

  sig { returns(Requirements) }
  def requirements
    dependency_collector.requirements
  end

  sig { returns(Requirements) }
  def recursive_requirements
    Requirement.expand(self)
  end
end
