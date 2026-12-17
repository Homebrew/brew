# typed: strict
# frozen_string_literal: true

module Homebrew
  module Trust
    sig { params(type: Symbol).returns(String) }
    def self.setting_key(type)
      SETTING_KEYS.fetch(type).to_s
    end

    sig { params(type: Symbol).returns(T::Array[String]) }
    def self.trusted_entries(type)
      trust_store.fetch(setting_key(type), [])
    end

    sig {
      params(
        type: Symbol, name: String, include_existing: T::Boolean, tap_remote: T.nilable(String),
      ).returns(String)
    }
    def self.trust_name(type, name, include_existing: false, tap_remote: nil)
      case type
      when :tap
        if Tap.remote_reference?(name)
          reference = Tap.remote_to_reference(name)
          raise UsageError, "Invalid tap remote URL: #{name}" if reference.nil?

          reference
        else
          normalise_name(Tap.fetch(name).reference(remote: tap_remote))
        end
      when :formula
        tap, formula_name = fully_qualified_package_name(name, "Formulae")
        if include_existing
          existing_name = item_trust_name(type, tap, formula_name, include_existing:, tap_remote:)
          return existing_name if trusted_entries(type).include?(existing_name)
        end

        if tap_remote.nil? || Tap.same_remote?(tap_remote, tap.remote)
          canonical_name = tap_formula_name(tap, formula_name)
          if !include_existing && canonical_name != formula_name
            raise UsageError, "#{name} resolves to #{tap.name}/#{canonical_name}.\n" \
                              "Trust the canonical formula explicitly:\n  " \
                              "brew trust --formula #{tap.name}/#{canonical_name}"
          end
          formula_name = canonical_name
        end
        item_trust_name(type, tap, formula_name, include_existing:, tap_remote:)
      when :cask
        tap, token = fully_qualified_package_name(name, "Casks")
        item_trust_name(type, tap, token, include_existing:, tap_remote:)
      when :command
        tap, command_name = fully_qualified_package_name(name, "Commands")
        item_trust_name(type, tap, command_name, include_existing:, tap_remote:)
      else
        raise UsageError, "Unsupported trust target type: #{type}"
      end
    rescue Tap::InvalidNameError => e
      raise UsageError, e.message
    end
    private_class_method :trust_name

    sig {
      params(
        type: Symbol, tap: Tap, item_name: String, include_existing: T::Boolean, tap_remote: T.nilable(String),
      ).returns(String)
    }
    def self.item_trust_name(type, tap, item_name, include_existing: false, tap_remote: nil)
      item_name = normalise_name(item_name)
      full_name = "#{tap.name}/#{item_name}"
      return full_name if include_existing && trusted_entries(type).include?(normalise_name(full_name))

      reference = tap.reference(remote: tap_remote)
      return full_name if reference == tap.name

      "#{normalise_name(reference)}/#{item_name}"
    end
    private_class_method :item_trust_name

    # Match Formulary.tap_formula_name_type without loading Ruby or following tap migrations.
    sig { params(tap: Tap, name: String).returns(String) }
    def self.tap_formula_name(tap, name)
      name = name.downcase
      if (alias_target = tap.alias_table[tap.core_tap? ? name : "#{tap.name}/#{name}"].presence)
        name = ::Utils.name_from_full_name(alias_target)
      elsif (new_name = tap.formula_renames[name].presence)
        name = new_name
      end
      name
    end
    private_class_method :tap_formula_name

    sig { params(type: Symbol, tap: Tap).returns(T::Boolean) }
    def self.trusted_entry_prefix?(type, tap)
      prefixes = T.let([normalise_name(tap.reference)], T::Array[String])
      prefixes << tap.name if tap.uses_custom_remote?
      trusted_entries(type).any? do |entry|
        prefixes.any? { |prefix| entry.start_with?("#{prefix}/") }
      end
    end
    private_class_method :trusted_entry_prefix?
  end
end
