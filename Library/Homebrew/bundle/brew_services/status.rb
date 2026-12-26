# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Brew
      class Services
        sig { override.params(name: Object, no_upgrade: T::Boolean).returns(String) }
        def failure_reason(name, no_upgrade:)
          _ = no_upgrade

          "Service #{name} needs to be started."
        end

        sig { override.params(formula: Object, no_upgrade: T::Boolean).returns(T::Boolean) }
        def installed_and_up_to_date?(formula, no_upgrade: false)
          _ = no_upgrade
          entry = T.cast(formula, Homebrew::Bundle::Dsl::Entry)

          return true unless formula_needs_to_start?(entry_to_formula(entry))

          name = entry.name
          return true if self.class.started?(name)

          # `brew services list` returns base names, so fall back to the last
          # path component for tap-qualified entries (e.g., "user/tap/formula").
          base_name = Utils.name_from_full_name(name)
          return true if base_name != name && self.class.started?(base_name)

          old_name = lookup_old_name(name)
          return true if old_name && self.class.started?(old_name)

          false
        end

        sig { params(entry: Homebrew::Bundle::Dsl::Entry).returns(Homebrew::Bundle::Brew) }
        def entry_to_formula(entry)
          Homebrew::Bundle::Brew.new(entry.name, entry.options)
        end

        sig { params(formula: Homebrew::Bundle::Brew).returns(T::Boolean) }
        def formula_needs_to_start?(formula)
          formula.start_service? || formula.restart_service?
        end

        sig { params(service_name: String).returns(T.nilable(String)) }
        def lookup_old_name(service_name)
          @old_names ||= T.let(Homebrew::Bundle::Brew.formula_oldnames, T.nilable(T::Hash[String, String]))
          old_name = @old_names[service_name]
          old_name ||= @old_names[Utils.name_from_full_name(service_name)]
          old_name
        end

        sig { params(entries: T::Array[Dsl::Entry]).returns(T::Array[Object]) }
        def format_checkable(entries)
          checkable_entries(entries)
        end
      end
    end
  end
end
