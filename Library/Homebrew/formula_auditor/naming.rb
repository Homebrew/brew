# typed: strict
# frozen_string_literal: true

module Homebrew
  class FormulaAuditor
    sig { void }
    def audit_synced_versions_formulae
      return unless formula.synced_with_other_formulae?

      name = formula.name
      version = formula.version

      formula.tap!.synced_versions_formulae.each do |synced_version_formulae|
        next unless synced_version_formulae.include?(name)

        synced_version_formulae.each do |synced_formula|
          next if synced_formula == name

          if (synced_version = Formulary.factory(synced_formula).version) != version
            problem "Version of #{synced_formula} (#{synced_version}) should match version of #{name} (#{version})"
          end
        end

        break
      end
    end

    sig { void }
    def audit_name
      name = formula.name

      name_auditor = Homebrew::FormulaNameCaskTokenAuditor.new(name)
      if (errors = name_auditor.errors).any?
        problem "Formula name '#{name}' must not contain " \
                "#{Utils::Text.to_sentence(errors, conjunction: "or")}."
      end

      return unless @core_tap
      return unless @strict

      require "missing_formula"
      problem "'#{name}' is not allowed in homebrew/core." if MissingFormula.disallowed_reason(name)

      if Formula.aliases.include? name
        problem "Formula name conflicts with existing aliases in homebrew/core."
        return
      end

      if (oldname = CoreTap.instance.formula_renames[name])
        problem "'#{name}' is reserved as the old name of #{oldname} in homebrew/core."
        return
      end

      cask_tokens = CoreCaskTap.instance.cask_tokens.presence
      cask_tokens ||= Homebrew::API.cask_tokens

      if cask_tokens.include?(name)
        problem "Formula name conflicts with an existing Homebrew/cask cask's token."
        return
      end

      return if formula.core_formula?
      return unless Formula.core_names.include?(name)

      problem "Formula name conflicts with an existing formula in homebrew/core."
    end

    sig { void }
    def audit_versioned_keg_only
      return unless @versioned_formula
      return unless @core_tap

      if formula.keg_only?
        return if formula.keg_only_reason&.versioned_formula?
        return if formula.name.start_with?("openssl", "libressl") && formula.keg_only_reason&.by_macos?
      end

      return if formula.tap&.audit_exception :versioned_keg_only_allowlist, formula.name

      problem "Versioned formulae in homebrew/core should use `keg_only :versioned_formula`"
    end

    sig { void }
    def audit_duplicate_formula
      return unless @core_tap
      return unless @new_formula

      # Using internal API here as using `Formulary.factory` is too slow
      return if !@online && !Homebrew::API::Internal.cached_packages_json_file_path.exist?

      formula_url = formula.stable&.url
      return unless formula_url

      formula_hashes = Homebrew::API::Internal.formula_hashes
      duplicate_formula_name = formula_hashes.find do |name, formula_hash|
        formula_hash["stable_url_args"].any?(formula_url) && name != formula.name
      end&.first

      return unless duplicate_formula_name

      new_formula_problem "Possible duplicate, this formula has the same stable URL as `#{duplicate_formula_name}`"
    end

    sig { void }
    def audit_reverse_migration
      # Only enforce for new formula being re-added to core
      return if !@strict || !@core_tap
      return unless formula.tap!.tap_migrations.key?(formula.name)

      problem <<~EOS
        #{formula.name} seems to be listed in tap_migrations.json!
        Please remove #{formula.name} from present tap & tap_migrations.json
        before submitting it to Homebrew/homebrew-#{formula.tap!.repository}.
      EOS
    end
  end
end
