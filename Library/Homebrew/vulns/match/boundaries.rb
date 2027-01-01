# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Return the earliest affected `pkg_version` for a new record. Check all
      # history: one interval must cover every affected version and no version
      # with only non-affected builds. A resource change without a revision bump
      # leaves the shared version affected if any of its builds were affected.
      # Unreadable history and unrepresentable intervals require manual review.
      sig { params(formula: Formula, hit: Hit, first_fixed: T.nilable(String)).returns(T.any(String, Symbol)) }
      def first_introduced_version(formula, hit, first_fixed: nil)
        current_state = aggregate_state_at(formula, hit)
        return :history_unavailable unless [:affected, :fixed].include?(current_state)

        affected_versions = T.let([], T::Array[PkgVersion])
        unaffected_versions = T.let([], T::Array[PkgVersion])
        if current_state == :affected
          affected_versions << formula.pkg_version
        else
          unaffected_versions << formula.pkg_version
        end
        result = @history.walk(formula) do |old|
          case aggregate_state_at(old, hit)
          when :affected then affected_versions << old.pkg_version
          when :fixed, :not_applicable then unaffected_versions << old.pkg_version
          else next :history_unavailable
          end
          nil
        end
        return :history_unavailable unless result.nil?

        introduced = affected_versions.min
        return :history_unavailable unless introduced

        fixed = PkgVersion.parse(first_fixed) if first_fixed
        return :history_unavailable if affected_after_fix?(affected_versions, fixed)

        unaffected_versions -= affected_versions
        if unaffected_versions.any? { |version| version >= introduced && (!fixed || version < fixed) }
          return :history_unavailable
        end

        introduced.to_s
      rescue ArgumentError
        :history_unavailable
      end

      # Return the lowest representable formula `pkg_version` in the newest
      # contiguous affected run. This is the `introduced` boundary when a
      # reviewed fixed range becomes affected again after a formula or resource
      # regression, including a run whose version strings move backwards after
      # a `version_scheme` change. After finding the transition, the remaining
      # history is checked so the new interval cannot cover a known
      # non-affected formula version.
      # `:history_unavailable` means a revision could not be loaded or compared,
      # or the formula's history is missing or shallow. `:not_reintroduced`
      # means no representable transition was found in the available history.
      sig { params(formula: Formula, hit: Hit).returns(T.nilable(T.any(String, Symbol))) }
      def first_reintroduced_version(formula, hit)
        return unless range_status(hit, formula_name: formula.name)&.first&.affected?

        first_affected = T.let(formula.pkg_version.to_s, String)
        transition_found = T.let(false, T::Boolean)
        result = @history.walk(formula) do |old|
          aggregate = aggregate_state_at(old, hit)
          next :history_unavailable if aggregate.nil?

          pkg_version = old.pkg_version.to_s
          begin
            historical = PkgVersion.parse(pkg_version)
            boundary = PkgVersion.parse(first_affected)
            if transition_found
              next :not_reintroduced if aggregate != :affected && historical >= boundary
            elsif aggregate == :affected
              first_affected = pkg_version if historical < boundary
            else
              next :not_reintroduced if historical >= boundary

              transition_found = true
            end
          rescue ArgumentError
            next :history_unavailable
          end
          nil
        end
        return result unless result.nil?

        transition_found ? first_affected : :not_reintroduced
      end

      private

      sig { params(affected_versions: T::Array[PkgVersion], fixed: T.nilable(PkgVersion)).returns(T::Boolean) }
      def affected_after_fix?(affected_versions, fixed)
        fixed.present? && affected_versions.any? { |version| version >= fixed }
      end
    end
  end
end
