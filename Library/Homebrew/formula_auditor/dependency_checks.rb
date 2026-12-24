# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { params(dep: Dependency, spec: SoftwareSpec).void }
    def check_dependency(dep, spec)
      formula = self.formula
      begin
        dep_f = dep.to_formula
      rescue TapFormulaUnavailableError
        # Don't complain about missing cross-tap dependencies
        return
      rescue FormulaUnavailableError
        problem "Can't find dependency '#{dep.name}'."
        return
      rescue TapFormulaAmbiguityError
        problem "Ambiguous dependency '#{dep.name}'."
        return
      end

      if dep_f.oldnames.include?(Utils.name_from_full_name(dep.name))
        problem "Dependency '#{dep.name}' was renamed; use new name '#{dep_f.name}'."
      end

      if @core_tap &&
         @new_formula &&
         !dep.uses_from_macos? &&
         dep_f.keg_only? &&
         dep_f.keg_only_reason&.provided_by_macos? &&
         formula.requirements.none?(LinuxRequirement) &&
         !formula.tap&.audit_exception(:provided_by_macos_depends_on_allowlist, dep.name)
        new_formula_problem(
          "Dependency '#{dep.name}' is provided by macOS; " \
          "please replace 'depends_on' with 'uses_from_macos'.",
        )
      end

      dep.options.each do |opt|
        next if @core_tap
        next if dep_f.option_defined?(opt)
        next if dep_f.requirements.find do |r|
          if r.recommended?
            opt.name == "with-#{r.name}"
          elsif r.optional?
            opt.name == "without-#{r.name}"
          end
        end

        problem "Dependency '#{dep}' does not define option: #{opt.name.inspect}"
      end

      problem "Don't use 'git' as a dependency (it's always available)" if @new_formula && dep.name == "git"

      dep.tags.each do |tag|
        if [:run, :linked].include?(tag)
          problem "Dependency '#{dep.name}' is marked as :#{tag}. Remove :#{tag}; it is a no-op."
        elsif tag.is_a?(Symbol) && Dependable::RESERVED_TAGS.exclude?(tag)
          problem "Dependency '#{dep.name}' is marked as :#{tag} which is not a valid tag."
        end
      end

      return unless @core_tap

      if dep_f.tap.nil?
        problem <<~EOS
          Dependency '#{dep.name}' does not exist in any tap.
        EOS
      elsif !dep_f.tap!.core_tap?
        problem <<~EOS
          Dependency '#{dep.name}' is not in homebrew/core. Formulae in homebrew/core
          should not have dependencies in external taps.
        EOS
      end

      if dep_f.disabled? && !formula.disabled?
        problem <<~EOS
          Dependency '#{dep.name}' is disabled but has un-disabled dependents. Either
          un-disable '#{dep.name}' or disable it and all of its dependents.
        EOS
      elsif dep_f.deprecated? && !formula.deprecated? && !formula.disabled?
        problem <<~EOS
          Dependency '#{dep.name}' is deprecated but has un-deprecated dependents. Either
          un-deprecate '#{dep.name}' or deprecate it and all of its dependents.
        EOS
      end

      # we can only verify the OS requirement of the currently running platform
      os_req = if Homebrew::SimulateSystem.simulating_or_running_on_linux? &&
                  !dep_f.supports_linux? && !spec.requires_macos?
        "macOS"
      elsif Homebrew::SimulateSystem.simulating_or_running_on_macos? &&
            !dep_f.supports_macos? && !spec.requires_linux?
        "Linux"
      end
      problem <<~EOS if os_req
        Dependency '#{dep.name}' has a #{os_req} requirement. Either move the
        dependency inside an `on_#{os_req.downcase}` block or add `depends_on :#{os_req.downcase}`.
      EOS

      # we want to allow uses_from_macos for aliases but not bare dependencies.
      # we also allow `pkg-config` for backwards compatibility in external taps.
      if self.class.aliases.include?(dep.name) && !dep.uses_from_macos? && (dep.name != "pkg-config" || @core_tap)
        problem "Dependency '#{dep.name}' is an alias; use the canonical name '#{dep_f.full_name}'."
      end

      if dep.tags.intersect?([:recommended, :optional])
        problem "Formulae in homebrew/core should not have optional or recommended dependencies"
      end

      return if dep.name != "libomp" || !Homebrew::SimulateSystem.simulating_or_running_on_linux?

      problem "Formulae in homebrew/core should not use 'libomp' on Linux"
    end
  end
end
