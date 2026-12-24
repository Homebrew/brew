# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_conflicts
      tap = formula.tap
      return if tap.nil?

      formula.conflicts.each do |conflict|
        conflicting_formula = Formulary.factory(conflict.name)
        next if tap != conflicting_formula.tap

        problem "Formula should not conflict with itself" if formula == conflicting_formula

        if tap.formula_renames.key?(conflict.name) || tap.aliases.include?(conflict.name)
          problem "Formula conflict should be declared using " \
                  "canonical name (#{conflicting_formula.name}) instead of '#{conflict.name}'"
        end

        reverse_conflict_found = T.let(false, T::Boolean)
        conflicting_formula.conflicts.each do |reverse_conflict|
          reverse_conflict_formula = Formulary.factory(reverse_conflict.name)
          if tap.formula_renames.key?(reverse_conflict.name) || tap.aliases.include?(reverse_conflict.name)
            problem "Formula #{conflicting_formula.name} conflict should be declared using " \
                    "canonical name (#{reverse_conflict_formula.name}) instead of '#{reverse_conflict.name}'"
          end

          reverse_conflict_found ||= reverse_conflict_formula == formula
        end
        unless reverse_conflict_found
          problem "Formula #{conflicting_formula.name} should also have a conflict declared with #{formula.name}"
        end
      rescue TapFormulaUnavailableError
        # Don't complain about missing cross-tap conflicts.
        next
      rescue FormulaUnavailableError
        problem "Can't find conflicting formula #{conflict.name.inspect}."
      rescue TapFormulaAmbiguityError
        problem "Ambiguous conflicting formula #{conflict.name.inspect}."
      end
    end

    sig { void }
    def audit_bottle_spec
      return if !@core_tap || !formula.bottle_defined?

      # special case: new versioned formulae should be audited
      if @new_formula_inclusive
        new_formula_problem "New formulae in homebrew/core should not have a `bottle do` block"
      elsif formula.bottle_specification.manifest_sha256.nil?
        problem "`bottle do` blocks in homebrew/core should keep the `manifest_sha256` that `brew pr-upload` writes"
      end
    end

    sig { void }
    def audit_eol
      return unless @online
      return unless @core_tap

      return if formula.deprecated? || formula.disabled?

      name = if formula.versioned_formula?
        formula.name.split("@").fetch(0)
      else
        formula.name
      end

      return if formula.tap&.audit_exception :eol_date_blocklist, name

      metadata = SharedAudits.eol_data(name, formula.version.major.to_s)
      metadata ||= SharedAudits.eol_data(name, formula.version.major_minor.to_s)

      return if metadata.blank? || (metadata.dig("result", "isEol") != true)

      eol_from = metadata.dig("result", "eolFrom")
      eol_date = Date.parse(eol_from) if eol_from.present?

      message = "Product is EOL"
      message += " since #{eol_date}" if eol_date.present?
      message += ", see #{Formatter.url("https://endoflife.date/#{name}")}"

      problem message
    end

    sig { void }
    def audit_deprecate_disable
      error = SharedAudits.check_deprecate_disable_reason(formula)
      problem error if error
    end

    # CI does not build bottles for a disabled formula, so once its version or
    # revision changes its bottle block names bottles that will never exist.
    sig { void }
    def audit_disabled_bottle
      return if !formula.disabled? || formula.bottle_specification.checksums.empty?

      tap = formula.tap
      return if tap.nil? || !tap.git?

      # Few formulae get this far, so unlike the other history checks this does not need `--git`.
      base_pkg_version = FormulaVersions.new(formula).formula_at_revision(git_audit_base_ref(tap), &:pkg_version)
      # Compared as strings because bottle filenames differ for versions that compare equal, e.g. 1.0 and 1.0.0.
      return if base_pkg_version.nil? || base_pkg_version.to_s == formula.pkg_version.to_s

      problem "Disabled formulae are not rebottled: remove the bottle block when changing the version or revision " \
              "(from #{base_pkg_version} to #{formula.pkg_version}), e.g. `brew bump-revision --remove-bottle-block`."
    end
  end
end
