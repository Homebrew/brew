# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Emit a candidate `BREW-*` OSV record for `hit` against `formula`.
      #
      # `first_fixed` is the {PkgVersion} at which Homebrew first shipped a fix
      # (from {#first_fixed_version} or a hand-set value), and
      # `first_introduced` is the first affected Homebrew version (from
      # {#first_introduced_version} or {#first_reintroduced_version}). Otherwise
      # {#range_status} is consulted: `affected? == false` sets
      # `fixed: pkg_version` and `ecosystem_specific.fix: "bump"`;
      # `affected? == true` (or no comparable range) emits no `fixed` event and
      # `fix: null`. As with {OsvExport.record_for}, {OsvExport.merge_existing}
      # preserves on-disk `ranges` on rewrite so a hand-corrected boundary
      # sticks. With `history`, emit all reconstructed intervals and derive
      # fix metadata from the last interval, including a final open interval.
      sig {
        params(formula: Formula, hit: Hit, first_fixed: T.nilable(String),
               first_introduced: T.nilable(String), history: T.nilable(ReconciledHistory), now: Time)
          .returns(T::Hash[Symbol, T.untyped])
      }
      def to_brew_record(formula, hit, first_fixed: nil, first_introduced: nil, history: nil, now: Time.now.utc)
        vuln = hit.vulnerability
        timestamp = now.strftime("%Y-%m-%dT%H:%M:%SZ")
        status, status_evidence = range_status(hit, formula_name: formula.name)

        events = if history
          validate_history!(history)

          fixed = history.fixed
          history.events
        else
          fixed = first_fixed
          fixed ||= formula.pkg_version.to_s if status&.fixed?
          range_events = T.let([], T::Array[T::Hash[Symbol, String]])
          range_events << { introduced: first_introduced || "0" }
          range_events << { fixed: } if fixed
          range_events
        end

        eco = ecosystem_metadata(hit, status, status_evidence, fixed, history)

        record = {
          schema_version:    OsvExport::SCHEMA_VERSION,
          id:                record_id(formula, hit),
          published:         timestamp,
          modified:          timestamp,
          upstream:          hit.identifiers,
          affected:          [{
            package:            {
              ecosystem: OsvExport::ECOSYSTEM,
              name:      formula.name,
              purl:      OsvExport.purl(formula.name),
            },
            ranges:             [{ type: "ECOSYSTEM", events: }],
            ecosystem_specific: eco,
          }],
          database_specific: {
            source:            "matched",
            strategy:          hit.strategy.to_s,
            confidence:        confidence_for(hit, status),
            upstream_evidence: hit.evidence.map { |e| e.to_h.except(:advisory, :source_record).compact }.uniq,
          },
        }

        if status.nil? && current_prerelease_boundary?(hit)
          record[:database_specific][:review_reason] = "prerelease_boundary"
        end

        record.merge!({ summary: vuln.summary, details: vuln.details }.compact)
        record[:severity] = vuln.severity_entries if vuln.severity_entries.any?
        if (refs = vuln.references).any?
          record[:references] = refs.uniq { |r| [r["type"], URI::RFC2396_PARSER.unescape(r["url"].to_s)] }
        end

        record
      end

      sig { params(formula: Formula, hit: Hit).returns(String) }
      def record_id(formula, hit)
        OsvExport.record_id(formula, hit.canonical_id)
      end

      sig { params(formula: Formula, hit: Hit).returns(T::Array[String]) }
      def record_ids(formula, hit)
        ([record_id(formula, hit)] + hit.identifiers.map { |id| OsvExport.record_id(formula, id) }).uniq
      end

      sig {
        params(hit: Hit, status: T.nilable(Vulnerability::RangeStatus)).returns(String)
      }
      def confidence_for(hit, status)
        base = CONFIDENCE.fetch(hit.strategy)
        return base if status

        # No comparable range: the reviewer must set the boundary by hand.
        if base == "high"
          "medium"
        else
          "low"
        end
      end

      private

      sig { params(history: Homebrew::Vulns::Match::ReconciledHistory).void }
      def validate_history!(history)
        return if history.state == :range && history.intervals.any? && history.intervals.all?(&:valid?)

        raise ArgumentError, "Candidate history must contain valid affected intervals"
      end

      sig {
        params(hit: Hit, status: T.nilable(Vulnerability::RangeStatus), status_evidence: T.nilable(Evidence),
               fixed: T.nilable(String), history: T.nilable(ReconciledHistory))
          .returns(T::Hash[Symbol, T.nilable(String)])
      }
      def ecosystem_metadata(hit, status, status_evidence, fixed, history)
        eco = { fix: fixed ? "bump" : nil }
        if history
          eco[:range_state] = fixed ? "fixed" : "affected"
        elsif status
          eco[:range_state] = status.state.to_s
        end
        eco[:upstream_fixed_in] = status.fixed_in if status&.fixed_in
        # Attribute the resource whose subject decided the state, falling back
        # to the highest-precision evidence when nothing was comparable.
        if (resource = status_evidence&.resource || hit.resource)
          eco[:resource] = resource
          eco[:resource_purl] = resource_purl(hit, status_evidence, resource)
        end
        eco
      end

      sig { params(hit: Hit, status_evidence: T.nilable(Evidence), resource: String).returns(T.nilable(String)) }
      def resource_purl(hit, status_evidence, resource)
        return status_evidence.key if status_evidence&.resource && status_evidence.key

        hit.evidence.find { |e| e.resource == resource }&.key
      end
    end
  end
end
