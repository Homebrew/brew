# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        sig { params(record: T::Hash[Symbol, T.untyped], result: Homebrew::Vulns::Match::ReconciledHistory).void }
        def reconcile(record, result)
          existing = reconciliation_record(record)
          return unless existing

          id = record.fetch(:id)
          path = alias_target_paths(id).fetch(0)
          updated = existing.deep_dup
          if result.state == :range
            if (reason = invalid_interval_reason(result.intervals))
              skip_reconciliation(id, [reason])
              return
            end
            reviewed = terminal_intervals(existing)
            return unless reviewed

            if expands_ranges?(result.intervals, reviewed)
              skip_reconciliation(id, [:range_expansion])
              return
            end
            if result.events == reviewed.flat_map(&:events)
              @unchanged += 1
              return
            end
            updated.fetch("affected").fetch(0)["ranges"] = [
              { "type" => "ECOSYSTEM", "events" => result.events },
            ]
            updated["modified"] = Time.now.utc.strftime("%Y-%m-%dT%H:%M:%SZ")
          elsif result.state != :never_affected
            skip_reconciliation(id, result.reasons.presence || [:unsupported_result])
            return
          end

          # A full walk can be slow. Do not overwrite an intervening review edit.
          if !File.file?(path) || JSON.parse(File.read(path)) != existing
            skip_reconciliation(id, [:record_changed])
            return
          end
          apply_reconciliation(result, path, updated)
        rescue JSON::ParserError
          skip_reconciliation(record.fetch(:id), [:record_changed])
        end

        sig { override.params(record: T::Hash[Symbol, T.untyped]).returns(T::Boolean) }
        def range_basis_changed?(record)
          alias_target_paths(record.fetch(:id)).any? do |path|
            next false unless File.file?(path)

            existing = alias_record(path)
            existing.is_a?(Hash) && range_basis(existing) != range_basis(record)
          end
        end

        sig { params(path: String).returns(T.nilable(T::Array[Symbol])) }
        def reviewed_states(path)
          existing = alias_record(path)
          return unless existing.is_a?(Hash)

          affected = existing["affected"]
          return unless affected.is_a?(Array)
          return if affected.empty?

          states = affected.filter_map do |entry|
            next unless entry.is_a?(Hash)

            ranges = homebrew_ranges(entry["ranges"])
            if Homebrew::Vulns::OsvExport.ranges_terminal?(ranges)
              :terminal
            elsif Homebrew::Vulns::OsvExport.ranges_open?(ranges)
              :open
            end
          end
          return if states.length != affected.length

          states
        end

        private

        sig {
          params(result: Homebrew::Vulns::Match::ReconciledHistory, path: String,
                 updated: T::Hash[String, T.untyped])
            .void
        }
        def apply_reconciliation(result, path, updated)
          if result.state == :never_affected
            File.unlink(path)
            @deleted += 1
            puts "  deleted #{path}" if @verbose
          else
            File.write(path, "#{JSON.pretty_generate(updated)}\n")
            @written += 1
            puts "  reconciled #{path}" if @verbose
          end
        end

        sig { params(intervals: T::Array[Homebrew::Vulns::Match::Interval]).returns(T.nilable(Symbol)) }
        def invalid_interval_reason(intervals)
          return :invalid_interval if intervals.empty? || intervals.any? { |interval| !interval.valid? }
          return :reopened if intervals.any? { |interval| interval.fixed.nil? }

          nil
        end

        sig {
          params(intervals: T::Array[Homebrew::Vulns::Match::Interval],
                 reviewed:  T::Array[Homebrew::Vulns::Match::Interval]).returns(T::Boolean)
        }
        def expands_ranges?(intervals, reviewed)
          intervals.any? do |interval|
            reviewed.none? do |old|
              fixed = interval.fixed
              old_fixed = old.fixed
              fixed && old_fixed && PkgVersion.parse(interval.introduced) >= PkgVersion.parse(old.introduced) &&
                PkgVersion.parse(fixed) <= PkgVersion.parse(old_fixed)
            end
          end
        end
      end
    end
  end
end
