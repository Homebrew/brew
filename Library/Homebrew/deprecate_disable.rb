# typed: strict
# frozen_string_literal: true

# Helper module for handling `disable!` and `deprecate!`.
# @api internal
module DeprecateDisable
  FORMULA_DEPRECATE_DISABLE_REASONS = T.let({
    does_not_build:      "does not build",
    no_license:          "has no license",
    repo_archived:       "has an archived upstream repository",
    repo_removed:        "has a removed upstream repository",
    unmaintained:        "is not maintained upstream",
    unreachable:         "is no longer reliably reachable upstream",
    unsupported:         "is not supported upstream",
    deprecated_upstream: "is deprecated upstream",
    versioned_formula:   "is a versioned formula",
    checksum_mismatch:   "was built with an initially released source file that had " \
                         "a different checksum than the current one. " \
                         "Upstream's repository might have been compromised. " \
                         "Homebrew can repackage this once upstream confirms they retagged the release",
  }.freeze, T::Hash[Symbol, String])

  CASK_DEPRECATE_DISABLE_REASONS = T.let({
    discontinued:             "is discontinued upstream",
    low_use:
      "is not used enough to remain in homebrew/cask. " \
      "See https://docs.brew.sh/How-to-Create-and-Maintain-a-Tap#extracting-a-cask-into-your-tap " \
      "to keep it in your own tap",
    moved_to_mas:             "is now exclusively distributed on the Mac App Store",
    no_longer_available:      "is no longer available upstream",
    no_longer_meets_criteria: "no longer meets the criteria for acceptable casks",
    unmaintained:             "is not maintained upstream",
    fails_gatekeeper_check:   "does not pass the macOS Gatekeeper check",
    unreachable:              "is no longer reliably reachable upstream",
  }.freeze, T::Hash[Symbol, String])

  # One year when << or >> to Date.today.
  # Keep in sync with RemoveDisabledPackages::REMOVE_DISABLED_MONTHS in
  # Homebrew/actions/remove-disabled-packages/main.rb.
  REMOVE_DISABLED_TIME_WINDOW = 12
  remove_disabled_before = Date.today << REMOVE_DISABLED_TIME_WINDOW
  REMOVE_DISABLED_BEFORE = T.let(remove_disabled_before.freeze, Date)

  # Whether a formula or cask is disabled on every OS/architecture combination.
  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Boolean) }
  def self.disabled_on_all_platforms?(formula_or_cask)
    return false unless formula_or_cask.disabled?
    return true unless formula_or_cask.on_system_blocks_exist?

    formula_or_cask.to_hash_with_variations.fetch("variations").each_value.all? do |variation|
      variation.fetch("disabled", true)
    end
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(Symbol)) }
  def self.type(formula_or_cask)
    return :disabled if formula_or_cask.disabled?

    :deprecated if formula_or_cask.deprecated?
  end

  sig { params(formula: T.nilable(String), cask: T.nilable(String)).returns(T.nilable(String)) }
  def self.replacement_with_type(formula, cask)
    if formula && formula == cask
      formula
    elsif formula
      "--formula #{formula}"
    elsif cask
      "--cask #{cask}"
    end
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T::Hash[Symbol, String]) }
  def self.reasons(formula_or_cask)
    formula_or_cask.is_a?(Formula) ? FORMULA_DEPRECATE_DISABLE_REASONS : CASK_DEPRECATE_DISABLE_REASONS
  end

  sig { params(formula_or_cask: T.any(Formula, Cask::Cask)).returns(T.nilable(String)) }
  def self.message(formula_or_cask)
    status = type(formula_or_cask)
    return if status.nil?

    if status == :disabled
      reason = formula_or_cask.disable_reason
      replacement = replacement_with_type(
        formula_or_cask.disable_replacement_formula,
        formula_or_cask.disable_replacement_cask,
      )
    else
      reason = formula_or_cask.deprecation_reason
      replacement = replacement_with_type(
        formula_or_cask.deprecation_replacement_formula,
        formula_or_cask.deprecation_replacement_cask,
      )
    end

    reason = reasons(formula_or_cask).fetch(reason, reason) if reason.is_a?(Symbol)

    message = if reason.present?
      "#{status} because it #{reason}."
    else
      "#{status}."
    end

    disable_date = formula_or_cask.disable_date
    if disable_date
      message += if status == :disabled
        " It was disabled on #{disable_date}."
      else
        " It will be disabled on #{disable_date}."
      end
    elsif (deprecation_date = formula_or_cask.deprecation_date)
      estimated_disable_date = deprecation_date >> REMOVE_DISABLED_TIME_WINDOW
      message += " The estimated disable date is #{estimated_disable_date}." if estimated_disable_date >= Date.today
    end

    if replacement.present?
      message << "\n"
      message << <<~EOS
        Replacement:
          brew install #{replacement}
      EOS
    end

    message
  end

  sig { params(string: T.nilable(T.any(String, Symbol)), type: Symbol).returns(T.nilable(T.any(String, Symbol))) }
  def self.to_reason_string_or_symbol(string, type:)
    return if string.nil?

    if (type == :formula && FORMULA_DEPRECATE_DISABLE_REASONS.key?(string.to_sym)) ||
       (type == :cask && CASK_DEPRECATE_DISABLE_REASONS.key?(string.to_sym))
      return string.to_sym
    end

    string
  end
end
