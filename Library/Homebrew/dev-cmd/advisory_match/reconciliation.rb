# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula,
               hits: T::Array[Homebrew::Vulns::Match::Hit], emitter: DirEmitter, latest_macos: Symbol).void
      }
      def reconcile_formula(matcher, formula, hits, emitter, latest_macos:)
        return if matcher.skip_formula?(formula.name)

        resource_records = unmatched_resources(matcher, formula, hits, emitter)
        resource_hits = matcher.resource_advisories_for(resource_records, formula_name: formula.name)
        hits = matcher.dedup_by_aliases(hits + resource_hits)
        report_missing_resources(resource_records, hits, emitter)
        return unless prepare_aliases?(matcher, formula, hits, emitter)

        candidates = hits.to_h { |hit| [matcher.record_id(formula, hit), matcher.to_brew_record(formula, hit)] }
        candidates.select! { |_, record| emitter.reconciliation_record(record) }
        return if candidates.empty?

        outcomes = candidates.transform_values { T.let([], T::Array[Homebrew::Vulns::Match::ReconciledHistory]) }
        each_platform(matcher, formula, hits, outcomes, latest_macos:,
                      resource_hits:) do |view, platform_hits, pending|
          pending.each do |id|
            record = candidates.fetch(id)
            family = platform_hits.select { |hit| hit.identifiers.intersect?(record.fetch(:upstream)) }
            if platform_provenance_changed?(matcher, emitter, record, view, family)
              result = Homebrew::Vulns::Match::ReconciledHistory.new(
                state: :unresolved, reasons: [:platform_provenance_changed],
              )
            else
              hit = family.fetch(0)
              result = reconcile_platform_history(matcher, emitter, view, hit, resource_records)
            end
            outcomes.fetch(id) << result
          end
        end
        candidates.each do |id, record|
          results = outcomes.fetch(id)
          reasons = reconciliation_reasons(results, latest_macos)
          if reasons.any?
            emitter.skip_reconciliation(id, reasons)
          else
            emitter.reconcile(record, Homebrew::Vulns::Match::ReconciledHistory.combine(results))
          end
        end
      rescue Homebrew::Vulns::OSV::Error => e
        hold_upstream_formula(formula, e, emitter)
      end

      # A platform view must rediscover the record through exactly one hit
      # carrying its stored upstream family with the same matching provenance;
      # anything else means the stored ranges cannot be compared across views.
      sig {
        params(matcher: Homebrew::Vulns::Match, emitter: Emitter, record: T::Hash[Symbol, T.untyped],
               view: Formula, family: T::Array[Homebrew::Vulns::Match::Hit]).returns(T::Boolean)
      }
      def platform_provenance_changed?(matcher, emitter, record, view, family)
        hit = family.first
        return true if !family.one? || hit.nil?
        return true if emitter.range_basis(record) != emitter.range_basis(matcher.to_brew_record(view, hit))

        (record.fetch(:upstream) - hit.identifiers).any?
      end

      sig { params(formula: Formula, error: Homebrew::Vulns::OSV::Error, emitter: Emitter).void }
      def hold_upstream_formula(formula, error, emitter)
        emitter.record_upstream_unavailable(formula.name) if emitter.is_a?(DirEmitter)
        opoo "#{formula.name}: upstream unavailable; leaving its records unchanged: #{error.message}"
      end

      # A CI run that has just built the index locally (advisory-database's
      # Ingest) reads it directly instead of fetching the published copy.
      sig { returns(T.nilable(Homebrew::Vulns::Repology)) }
      def local_repology
        return unless (path = args.repology)

        Homebrew::Vulns::Repology.from_file(Pathname(path))
      end

      sig { returns(T.nilable(Homebrew::Vulns::AdvisoryOverrides)) }
      def local_overrides
        return unless (path = args.overrides)

        Homebrew::Vulns::AdvisoryOverrides.from_file(Pathname(path))
      end

      private

      sig {
        params(matcher: Homebrew::Vulns::Match, emitter: Emitter, view: Formula, hit: Homebrew::Vulns::Match::Hit,
               resource_records: T::Array[Homebrew::Vulns::Match::ResourceRecord])
          .returns(Homebrew::Vulns::Match::ReconciledHistory)
      }
      def reconcile_platform_history(matcher, emitter, view, hit, resource_records)
        result = if resource_records.any? { |stored| stored.upstream.intersect?(hit.identifiers) }
          matcher.reconcile_history(view, hit, require_resource_presence: true)
        else
          matcher.reconcile_history(view, hit)
        end
        emitter.record_history_walk if result.state != :preserved
        result
      end

      sig {
        params(
          resource_records: T::Array[Homebrew::Vulns::Match::ResourceRecord],
          hits:             T::Array[Homebrew::Vulns::Match::Hit],
          emitter:          DirEmitter,
        ).void
      }
      def report_missing_resources(resource_records, hits, emitter)
        resource_records.each do |record|
          next if hits.any? { |hit| record.upstream.intersect?(hit.identifiers) }

          emitter.skip_reconciliation(record.id, [:resource_not_rediscovered])
        end
      end

      sig {
        params(results: T::Array[Homebrew::Vulns::Match::ReconciledHistory], latest_macos: Symbol)
          .returns(T::Array[Symbol])
      }
      def reconciliation_reasons(results, latest_macos)
        reasons = results.flat_map(&:reasons)
        reasons << :preserved if results.any? { |result| result.state == :preserved }
        reasons << :platform_unavailable if results.length != platforms(latest_macos).length
        reasons.uniq
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hits: T::Array[Homebrew::Vulns::Match::Hit],
               emitter: Emitter).returns(T::Boolean)
      }
      def prepare_aliases?(matcher, formula, hits, emitter)
        groups = hits.to_h do |hit|
          ids = matcher.record_ids(formula, hit)
          [ids.fetch(0), ids]
        end
        errors = emitter.prepare_aliases(formula.name, groups)
        return true if errors.empty?

        errors.each { |error| onoe error }
        Homebrew.failed = true
        false
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hits: T::Array[Homebrew::Vulns::Match::Hit],
               emitter: DirEmitter)
          .returns(T::Array[Homebrew::Vulns::Match::ResourceRecord])
      }
      def unmatched_resources(matcher, formula, hits, emitter)
        emitter.reconciliation_resource_records(formula.name).reject do |record|
          next true if hits.any? { |hit| record.upstream.intersect?(hit.identifiers) }
          next false unless matcher.preserve_homebrew_ranges?(formula.name, record.upstream)

          emitter.skip_reconciliation(record.id, [:preserved])
          true
        end
      end
    end
  end
end
