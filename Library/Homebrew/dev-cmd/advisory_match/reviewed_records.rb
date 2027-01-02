# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        # Only pure registry-resource records can supply fallback query hints.
        # Mixed or incomplete provenance retains the ordinary discovery guard.
        sig { params(formula_name: String).returns(T::Array[Homebrew::Vulns::Match::ResourceRecord]) }
        def reconciliation_resource_records(formula_name)
          fields = %w[ecosystem name resource subject_version key]
          Dir.glob(File.join(@dir, "BREW-#{formula_name}-*.json")).filter_map do |path|
            record = alias_record(path)
            next unless record.is_a?(Hash)
            next unless reconcilable_record?(record)
            next unless terminal_intervals(record)
            next if affected_formula_names(record) != [formula_name]
            next if record["id"] != File.basename(path, ".json")

            upstream = record["upstream"]
            next unless upstream.is_a?(Array)
            next if upstream.empty? || !upstream.all?(String)

            rows = record.dig("database_specific", "upstream_evidence")
            next unless rows.is_a?(Array)
            next if rows.empty?

            evidence = resource_evidence(fields, rows)
            next if evidence.length != rows.length

            Homebrew::Vulns::Match::ResourceRecord.new(id: record.fetch("id"), upstream:, evidence: evidence.uniq)
          end
        end

        # Reconciliation never creates a record or changes its matching provenance.
        sig { params(record: T::Hash[Symbol, T.untyped]).returns(T.nilable(T::Hash[String, T.untyped])) }
        def reconciliation_record(record)
          id = record.fetch(:id)
          if alias_protected?(id)
            skip_reconciliation(id, [:alias_protected])
            return
          end

          paths = alias_target_paths(id)
          return unless File.file?(paths.fetch(0))

          path = paths.fetch(0)
          @reconciliation_seen[path] = true
          existing = alias_record(path)
          unless reconcilable_record?(existing)
            skip_reconciliation(id, [:unsupported_record])
            return
          end
          unless terminal_intervals(existing)
            skip_reconciliation(id, [:unsupported_range])
            return
          end
          unless provenance_matches?(existing, record)
            skip_reconciliation(id, [:provenance_changed])
            return
          end
          existing
        end

        # Only matched, bump-fixed records are reconciled; generated patch
        # fixes and withdrawn records keep their annotation-based ranges.
        sig { params(existing: T.untyped).returns(T::Boolean) }
        def reconcilable_record?(existing)
          !!(existing.is_a?(Hash) &&
            existing.dig("database_specific", "source") == "matched" &&
            existing["withdrawn"].blank? &&
            existing.dig("affected", 0, "ecosystem_specific", "fix") == "bump")
        end

        # The stored record must still be reached through the same upstream
        # identifiers with evidence and a range basis the candidate reproduces.
        sig { params(existing: T::Hash[String, T.untyped], record: T::Hash[Symbol, T.untyped]).returns(T::Boolean) }
        def provenance_matches?(existing, record)
          upstream = existing["upstream"]
          return false if !upstream.is_a?(Array) || upstream.empty?
          return false if (upstream - record.fetch(:upstream)).any?
          return false if Array(existing.dig("database_specific", "upstream_evidence")).empty?

          range_basis(existing) == range_basis(record)
        end

        sig { params(record_id: String, reasons: T::Array[Symbol]).void }
        def skip_reconciliation(record_id, reasons)
          reasons.each { |reason| @reconciliation_skips[reason] = @reconciliation_skips.fetch(reason, 0) + 1 }
          Utils::Output.opoo "#{record_id}: #{reasons.join(", ")}; leaving it unchanged" if @verbose
        end

        private

        sig {
          params(fields: T::Array[String], rows: T::Array[Object])
            .returns(T::Array[Homebrew::Vulns::Match::Evidence])
        }
        def resource_evidence(fields, rows)
          rows.filter_map do |row|
            next unless row.is_a?(Hash)
            next if row["strategy"] != "registry"
            next unless fields.all? do |field|
              row[field].is_a?(String) && row[field].present?
            end

            Homebrew::Vulns::Match::Evidence.new(
              strategy: :registry, ecosystem: row.fetch("ecosystem"), name: row.fetch("name"),
              resource: row.fetch("resource"), subject_version: row.fetch("subject_version"), key: row.fetch("key")
            ).freeze
          end
        end
      end
    end
  end
end
