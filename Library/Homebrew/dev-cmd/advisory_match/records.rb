# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hits: T::Array[Homebrew::Vulns::Match::Hit],
               emitter: Emitter, overrides: T.nilable(Homebrew::Vulns::AdvisoryOverrides), latest_macos: Symbol,
               rejected_candidates: T::Set[String], prefiltered: T::Array[String]).void
      }
      def emit_formula_records(matcher, formula, hits, emitter, overrides:, latest_macos:, rejected_candidates:,
                               prefiltered:)
        report(matcher, formula, hits) if text_mode?
        # A below-introduced hit would otherwise look open to OSV
        # consumers; it must not participate in alias maintenance.
        actionable = hits.filter_map do |hit|
          status, = matcher.range_status(hit, formula_name: formula.name)
          [hit, status] if status&.state != :not_applicable
        end
        return unless prepare_aliases?(matcher, formula, actionable.map(&:first), emitter)

        # Alias preparation must still see every actionable hit. Only
        # absent records can be rejected before their initial history;
        # existing records remain subject to the database's checks.
        if rejected_candidates.any? && !args.no_history? && emitter.is_a?(DirEmitter)
          actionable.reject! do |hit, status|
            next false unless status

            id = matcher.record_id(formula, hit)
            next false unless reject_new_record?(emitter, id, rejected_candidates)

            prefiltered << id
            true
          end
        end

        new_histories = T.let({}, T::Hash[String, Homebrew::Vulns::Match::ReconciledHistory])
        actionable.each do |hit, status|
          emit_record(matcher, formula, hit, status, emitter, overrides:) do |record_id|
            if new_histories.empty?
              new_hits = new_record_hits(actionable, matcher, formula, emitter)
              new_histories = new_record_histories(matcher, formula, new_hits, emitter, latest_macos:)
            end
            new_histories.fetch(record_id)
          end
        end
      end

      # Query each platform once per formula. Stop visiting platforms for a
      # candidate as soon as its history or provenance requires review.
      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hits: T::Array[Homebrew::Vulns::Match::Hit],
               emitter: Emitter, latest_macos: Symbol)
          .returns(T::Hash[String, Homebrew::Vulns::Match::ReconciledHistory])
      }
      def new_record_histories(matcher, formula, hits, emitter, latest_macos:)
        independent = Homebrew::Vulns::PlatformIndependence.formula?(formula)
        records = hits.to_h { |hit| [matcher.record_id(formula, hit), matcher.to_brew_record(formula, hit)] }
        outcomes = T.let({}, T::Hash[String, T::Array[Homebrew::Vulns::Match::ReconciledHistory]])
        records.each_key { |id| outcomes[id] = [] }
        each_platform(matcher, formula, hits, outcomes, latest_macos:, independent:) do |view, platform_hits, pending|
          hits.each do |hit|
            id = matcher.record_id(formula, hit)
            next unless pending.include?(id)

            family = platform_hits.select { |other| other.identifiers.intersect?(hit.identifiers) }
            # Missing query results alone never prove absence. A resource-only
            # hit can reuse its upstream constraints when every subject is
            # demonstrably absent; the full walk still checks older builds.
            absent_resources = family.empty? && hit.evidence.present? && hit.evidence.all? do |evidence|
              evidence.resource && !matcher.subject_version_at(view, evidence).first
            end
            if absent_resources
              platform_hit = hit
            elsif platform_provenance_changed?(matcher, emitter, records.fetch(id), view, family)
              outcomes.fetch(id) << Homebrew::Vulns::Match::ReconciledHistory.new(
                state: :unresolved, reasons: [:platform_provenance_changed],
              )
              next
            else
              platform_hit = family.fetch(0)
            end
            emitter.record_history_walk
            outcomes.fetch(id) << matcher.reconcile_history(view, platform_hit, reuse_platforms: true)
          end
        end
        outcomes.transform_values { |results| Homebrew::Vulns::Match::ReconciledHistory.combine(results) }
      end

      private

      sig {
        params(actionable: T::Array[[Homebrew::Vulns::Match::Hit, T.nilable(Homebrew::Vulns::Vulnerability::RangeStatus)]],
               matcher: Homebrew::Vulns::Match, formula: Formula, emitter: Emitter)
          .returns(T::Array[Homebrew::Vulns::Match::Hit])
      }
      def new_record_hits(actionable, matcher, formula, emitter)
        actionable.filter_map do |candidate_hit, candidate_status|
          id = matcher.record_id(formula, candidate_hit)
          next if !candidate_status || !new_record?(emitter, id)

          candidate_hit
        end
      end

      sig { params(emitter: DirEmitter, id: String, rejected_candidates: T::Set[String]).returns(T::Boolean) }
      def reject_new_record?(emitter, id, rejected_candidates)
        return false unless rejected_candidates.include?(id)
        return false unless new_record?(emitter, id)

        emitter.alias_target_paths(id).none? { |target| File.exist?(target) }
      end

      sig { params(emitter: Emitter, id: String).returns(T::Boolean) }
      def new_record?(emitter, id)
        !emitter.alias_protected?(id) && !emitter.reviewed_range_state(id)
      end
    end
  end
end
