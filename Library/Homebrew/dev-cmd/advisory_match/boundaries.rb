# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      class DirEmitter
        sig { override.params(record_id: String).returns(T::Boolean) }
        def history_required?(record_id)
          alias_target_paths(record_id).any? do |path|
            next true unless File.file?(path)

            existing = alias_record(path)
            next true unless existing.is_a?(Hash)

            affected = existing["affected"]
            next true unless affected.is_a?(Array)
            next true if affected.empty?

            affected.any? do |entry|
              !entry.is_a?(Hash) ||
                !Homebrew::Vulns::OsvExport.ranges_terminal?(homebrew_ranges(entry["ranges"]))
            end
          end
        end

        sig { override.params(record_id: String, boundary: String).returns(T::Boolean) }
        def fixed_boundary_valid?(record_id, boundary)
          alias_target_paths(record_id).all? do |path|
            next true unless File.file?(path)

            existing = alias_record(path)
            next false unless existing.is_a?(Hash)

            affected = existing["affected"]
            next false unless affected.is_a?(Array)

            affected.all? do |entry|
              entry.is_a?(Hash) &&
                Homebrew::Vulns::OsvExport.fixed_follows?(homebrew_ranges(entry["ranges"]), boundary)
            end
          end
        end

        sig { override.params(record_id: String).returns(T.nilable(Symbol)) }
        def reviewed_range_state(record_id)
          paths = alias_target_paths(record_id).select { |path| File.file?(path) }
          states_by_path = paths.map { |path| reviewed_states(path) }
          return if states_by_path.any?(&:nil?)

          states = states_by_path.flatten
          return if states.empty?

          states.fetch(0)
        end

        sig { override.params(record_id: String, boundary: String).returns(T::Boolean) }
        def reintroduction_boundary_valid?(record_id, boundary)
          alias_target_paths(record_id).all? do |path|
            next true unless File.file?(path)

            existing = alias_record(path)
            next false unless existing.is_a?(Hash)

            affected = existing["affected"]
            next false unless affected.is_a?(Array)

            affected.all? do |entry|
              next false unless entry.is_a?(Hash)

              ranges = homebrew_ranges(entry["ranges"])
              Homebrew::Vulns::OsvExport.reintroduction_follows?(ranges, boundary)
            end
          end
        end

        sig { override.void }
        def record_history_walk
          @history_walks += 1
          puts "  #{@history_walks} history walks" if @verbose && (@history_walks % 100).zero?
        end

        # A candidate can be held for several reasons, so their counts overlap.
        sig { override.params(formula_name: String, reasons: T::Array[Symbol]).void }
        def record_held(formula_name, reasons)
          @held += 1
          reasons.each do |reason|
            formulae = @held_by_reason[reason] ||= {}
            formulae[formula_name] = formulae.fetch(formula_name, 0) + 1
          end
        end

        sig { params(formula_name: String).void }
        def record_upstream_unavailable(formula_name)
          ensure_alias_index
          @alias_records.each do |path, record|
            next unless record.is_a?(Hash)
            next if record.dig("database_specific", "source") != "matched"
            next unless affected_formula_names(record).include?(formula_name)

            @reconciliation_seen[path] = true
            skip_reconciliation(record.fetch("id"), [:upstream_unavailable])
          end
        end
      end
    end
  end
end
