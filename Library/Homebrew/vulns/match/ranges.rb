# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Evaluate `hit` against every evidence's subject, each against the
      # record that evidence was matched against, and aggregate: `:affected` if
      # any subject is affected (a fixed primary must not hide an affected
      # resource, or vice versa), else unknown if any subject is unresolved,
      # else `:fixed` if any is fixed, else
      # `:not_applicable` only when every comparable subject says so. Returns
      # `[status, evidence]` where `evidence` is the one whose result was
      # chosen (used by {#first_fixed_version} and for the emitted record's
      # resource attribution), or `nil` if no evidence produced a checkable
      # answer. A current prerelease ambiguity needs an explicit reviewed state.
      sig {
        params(hit: Hit, formula_name: T.nilable(String))
          .returns(T.nilable([Vulnerability::RangeStatus, Evidence]))
      }
      def range_status(hit, formula_name: nil)
        override = @overrides&.advisory_override(formula_name, hit.identifiers) if formula_name
        return if !override&.state && current_prerelease_boundary?(hit)

        subject_range_status(hit, override)
      end

      # Reuse the same ambiguity rule as historical observations for every
      # current subject, including evidence retained from other aliases.
      sig { params(hit: Hit).returns(T::Boolean) }
      def current_prerelease_boundary?(hit)
        hit.evidence.any? { |ev| evidence_prerelease_boundary?(ev, ev.subject_version) }
      end

      # CPANSA uses its own constraints rather than the attached OSV ranges.
      sig { params(evidence: Evidence, version: T.nilable(String)).returns(T::Boolean) }
      def evidence_prerelease_boundary?(evidence, version)
        return false if evidence.strategy == :cpansa || version.nil?

        evidence.source_record&.prerelease_boundary?(evidence.ecosystem, evidence.name, version) || false
      end

      sig {
        params(evidence: Evidence, subject_version: T.nilable(String))
          .returns(T.nilable(Vulnerability::RangeStatus))
      }
      def evidence_range_status(evidence, subject_version)
        return if subject_version.nil?

        if evidence.strategy == :cpansa
          adv = evidence.advisory
          CPANSec.range_status(adv, subject_version) if adv
        else
          evidence.source_record&.range_status(evidence.ecosystem, evidence.name, subject_version)
        end
      end

      # Walk homebrew-core git history (newest first) via {History} and return
      # the `pkg_version` at the oldest revision where the aggregate of every
      # checkable subject is still `:fixed`. Re-running the full per-evidence
      # range check with each revision's subject versions keeps `last_affected`
      # and exclusive-bound semantics intact and stops as soon as any subject
      # (primary or a resource) drops back into `:affected`, so a primary fixed
      # at 2.0 with a resource fixed at 3.0 yields 3.0.
      #
      # Returns:
      # - `nil` when the current aggregate is not `:fixed`.
      # - `:never_affected` when the walk reaches `:not_applicable` (or the
      #   start of the formula's history) without ever seeing `:affected`,
      #   i.e. Homebrew jumped from a version below `introduced` straight past
      #   `fixed` and never shipped an affected build. The caller drops the
      #   candidate rather than emitting `{introduced: "0", fixed: <first>}`.
      # - `:history_unavailable` when the tap is a shallow clone, the formula
      #   has no git history or a revision cannot be loaded or compared, so the
      #   caller can skip the candidate rather than inventing a boundary. This
      #   includes a version that moved backwards, leaving no later fixed
      #   version above the affected one.
      # - `:shared_fixed_version` when the current `pkg_version` also has an
      #   affected build, so no released version is fixed yet.
      # - a `pkg_version` String when the walk hits `:affected`. A fix that
      #   changed a resource without a revision bump shares its version with
      #   affected builds, which the version cannot distinguish, so the boundary
      #   is the next version with only fixed builds.
      sig { params(formula: Formula, hit: Hit).returns(T.nilable(T.any(String, Symbol))) }
      def first_fixed_version(formula, hit)
        return unless range_status(hit, formula_name: formula.name)&.first&.fixed?

        fixed_versions = T.let([formula.pkg_version], T::Array[PkgVersion])
        result = @history.walk(formula) do |old|
          aggregate = aggregate_state_at(old, hit)
          version = old.pkg_version
          case aggregate
          when :fixed
            fixed_versions << version if fixed_versions.last != version
            nil
          when :affected
            later = fixed_versions.take_while { |fixed| fixed != version }
            boundary = later.last
            if boundary.nil?
              :shared_fixed_version
            elsif boundary > version
              boundary.to_s
            else
              :history_unavailable
            end
          when :not_applicable then :never_affected
          when nil then :history_unavailable
          # Unreachable: `aggregate_state_at` only returns the values handled above.
          else raise TypeError, "unexpected historical aggregate: #{aggregate.inspect}" # simplecov:disable
          end
        end
        result || :never_affected
      end

      private

      sig {
        params(hit: Homebrew::Vulns::Match::Hit, override: T.nilable(Homebrew::Vulns::AdvisoryOverrides::Entry))
          .returns(T.nilable([Vulnerability::RangeStatus, Evidence]))
      }
      def subject_range_status(hit, override)
        subjects = hit.versioned_evidence.group_by(&:resource).map do |_, evidence|
          results = evidence.filter_map do |ev|
            status = evidence_range_status(ev, ev.subject_version)
            [status, ev] if status
          end
          preferred_status(results)
        end
        results = subjects.compact
        selected = preferred_status(results, unresolved: subjects.include?(nil))
        return selected unless override

        status, evidence = selected ||
                           (results.find { |candidate, _| candidate.state == override.state } if override.state) ||
                           [nil, hit.primary_evidence]
        state = override.state || status&.state
        return selected unless state

        fixed_in = override.fixed_in_overridden ? override.fixed_in : status&.fixed_in
        [Vulnerability::RangeStatus.new(state:, fixed_in:).freeze, evidence]
      end

      sig {
        params(results: T::Array[[Vulnerability::RangeStatus, Evidence]], unresolved: T::Boolean)
          .returns(T.nilable([Vulnerability::RangeStatus, Evidence]))
      }
      def preferred_status(results, unresolved: false)
        affected = results.find { |status, _| status.affected? }
        return affected if affected || unresolved

        results.find { |status, _| status.fixed? } || results.first
      end
    end
  end
end
