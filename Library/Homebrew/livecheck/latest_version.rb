# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Identifies the latest version of the formula/cask and returns a Hash containing
    # the version information. Returns nil if a latest version couldn't be found.
    sig {
      params(
        formula_or_cask:            T.any(Formula, Cask::Cask),
        referenced_formula_or_cask: T.nilable(T.any(Formula, Cask::Cask)),
        livecheck_references:       T::Array[T.any(Formula, Cask::Cask)],
        json:                       T::Boolean,
        full_name:                  T::Boolean,
        verbose:                    T::Boolean,
        debug:                      T::Boolean,
      ).returns(T.nilable(T::Hash[Symbol, T.untyped]))
    }
    def self.latest_version(
      formula_or_cask,
      referenced_formula_or_cask: nil,
      livecheck_references: [],
      json: false, full_name: false, verbose: false, debug: false
    )
      formula = formula_or_cask if formula_or_cask.is_a?(Formula)
      cask = formula_or_cask if formula_or_cask.is_a?(Cask::Cask)

      livecheck_defined = formula_or_cask.livecheck_defined?
      livecheck = formula_or_cask.livecheck
      referenced_livecheck = referenced_formula_or_cask&.livecheck

      livecheck_throttle = livecheck.throttle || referenced_livecheck&.throttle
      livecheck_throttle_days = livecheck.throttle_days || referenced_livecheck&.throttle_days

      if debug
        if formula
          puts "Formula:          #{formula_name(formula, full_name:)}"
          puts "Head only?:       true" if formula.head_only?
        elsif cask
          puts "Cask:             #{cask_name(formula_or_cask, full_name:)}"
        end
        defined_label = livecheck_defined ? "Yes" : "No"
        puts "livecheck block?: #{defined_label}"
        if livecheck_throttle || livecheck_throttle_days
          throttle_items = []
          if livecheck_throttle
            throttle_items << "#{livecheck_throttle} #{Utils.pluralize("version", livecheck_throttle)}"
          end
          if livecheck_throttle_days
            throttle_items << "#{livecheck_throttle_days} #{Utils.pluralize("day", livecheck_throttle_days)}"
          end
          puts "Throttle:         #{throttle_items.join(" or ")}"
        end

        livecheck_references.each do |ref_formula_or_cask|
          reference_label = ref_formula_or_cask.is_a?(Formula) ? "Formula Ref:      " : "Cask Ref:         "
          puts "#{reference_label}#{package_or_resource_name(ref_formula_or_cask, full_name:)}"
        end
      end

      find_versions(formula_or_cask, reference_package: referenced_formula_or_cask,
                     full_name:, json:, debug:, verbose:) do |matches, meta, content|
        latest = latest_match(formula_or_cask, matches)
        next unless latest

        version_info = { latest: }

        if livecheck_throttle || livecheck_throttle_days
          version_info[:latest_throttled] = throttled_version(
            formula_or_cask, matches, version_info[:latest],
            throttle_rate: livecheck_throttle, throttle_days: livecheck_throttle_days, debug:, verbose:
          )
        end

        if json && verbose
          version_info[:meta] = {}

          if livecheck_references.present?
            version_info[:meta][:references] = livecheck_references.map do |ref_formula_or_cask|
              case ref_formula_or_cask
              when Formula
                { formula: formula_name(ref_formula_or_cask, full_name:) }
              when Cask::Cask
                { cask: cask_name(ref_formula_or_cask, full_name:) }
              else
                T.absurd(ref_formula_or_cask) # simplecov:disable
              end
            end
          end

          version_info[:meta].merge!(meta)
          version_info[:meta][:throttle] = livecheck_throttle if livecheck_throttle
          version_info[:meta][:throttle_days] = livecheck_throttle_days if livecheck_throttle_days

          version_info[:content] = content if content
        end

        return version_info
      end
    end
  end
end
