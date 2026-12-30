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
      livecheck_defined = formula_or_cask.livecheck_defined?
      livecheck = formula_or_cask.livecheck
      referenced_livecheck = referenced_formula_or_cask&.livecheck

      livecheck_throttle = livecheck.throttle || referenced_livecheck&.throttle
      livecheck_throttle_days = livecheck.throttle_days || referenced_livecheck&.throttle_days

      if debug
        case formula_or_cask
        when Formula
          puts "Formula:          #{formula_name(formula_or_cask, full_name:)}"
          puts "Head only?:       true" if formula_or_cask.head_only?
        when Cask::Cask
          puts "Cask:             #{cask_name(formula_or_cask, full_name:)}"
        end
        defined_label = livecheck_defined ? "Yes" : "No"
        puts "livecheck block?: #{defined_label}"
        print_throttle(livecheck_throttle, livecheck_throttle_days)

        livecheck_references.each do |ref_formula_or_cask|
          reference_label = ref_formula_or_cask.is_a?(Formula) ? "Formula Ref:      " : "Cask Ref:         "
          puts "#{reference_label}#{package_or_resource_name(ref_formula_or_cask, full_name:)}"
        end
      end

      include_meta = json && verbose
      source = referenced_formula_or_cask || formula_or_cask
      find_versions(formula_or_cask, source:, reference: referenced_livecheck, full_name:, json:, debug:, verbose:,
                    include_meta:) do |matches, meta, registry|
        latest = latest_match(formula_or_cask, matches)
        next unless latest

        version_info = { latest: }

        if livecheck_throttle || livecheck_throttle_days
          version_info[:latest_throttled] = throttled_version(
            formula_or_cask, matches, version_info[:latest],
            throttle_rate: livecheck_throttle, throttle_days: livecheck_throttle_days, debug:, verbose:
          )
        end

        if include_meta
          version_info[:meta] = {}

          if livecheck_references.present?
            version_info[:meta][:references] = livecheck_references.map do |ref|
              key = ref.is_a?(Formula) ? :formula : :cask
              { key => package_or_resource_name(ref, full_name:) }
            end
          end

          version_info[:meta].merge!(meta)
          version_info[:meta][:throttle] = livecheck_throttle if livecheck_throttle
          version_info[:meta][:throttle_days] = livecheck_throttle_days if livecheck_throttle_days

          version_info.merge!(registry)
        end

        return version_info
      end
    end

    sig { params(livecheck_throttle: T.nilable(Integer), livecheck_throttle_days: T.nilable(Integer)).void }
    def self.print_throttle(livecheck_throttle, livecheck_throttle_days)
      throttle_items = []
      if livecheck_throttle
        throttle_items << "#{livecheck_throttle} #{Utils.pluralize("version", livecheck_throttle)}"
      end
      if livecheck_throttle_days
        throttle_items << "#{livecheck_throttle_days} #{Utils.pluralize("day", livecheck_throttle_days)}"
      end
      puts "Throttle:         #{throttle_items.join(" or ")}" if throttle_items.present?
    end
    private_class_method :print_throttle
  end
end
