# typed: strict
# frozen_string_literal: true

require "api/env"
require "utils/output"

require "abstract_command"
require "extend/object/deep_dup"
require "fileutils"
require "formula"
require "vulns/match"

module Homebrew
  module DevCmd
    class AdvisoryMatch < AbstractCommand
      cmd_args do
        description <<~EOS
          Match <formula> against OSV.dev (GIT, language-registry and distro
          ecosystems) and CPANSA to produce candidate `BREW-*` advisory records
          for <https://github.com/Homebrew/advisory-database>.

          This is authoring-time tooling for the advisory-database CI and the
          `homebrew-core` PR bot; use `brew vulns` to scan installed formulae.
        EOS
        switch "--all",
               description: "Match every formula in `homebrew/core`."
        switch "--index",
               description: "Emit the formula-identity index as JSON and exit."
        switch "--json",
               description: "Output candidate records as a JSON array."
        flag   "--output=",
               description: "Write each record to <directory> as " \
                            "`BREW-<formula>-<id>.json`, preserving existing " \
                            "`published`/`ranges` fields."
        flag   "--repology=",
               description: "Load the formula to distro-package index from " \
                            "<file> instead of the published `data/repology.json`."
        flag   "--overrides=",
               description: "Load reviewed formula and advisory matching overrides from <file>."
        flag   "--rejected-candidates=",
               depends_on:  "--output=",
               description: "Skip new comparable candidates whose record IDs are listed in <file>, before history."
        switch "--no-history",
               description: "Skip `FormulaVersions` walks for new ranges; use " \
                            "zero/current `pkg_version` as unverified boundaries."
        switch "--new-history",
               depends_on:  "--output=",
               description: "Skip `FormulaVersions` for existing terminal ranges " \
                            "unless their matching provenance changes."
        switch "--reconcile-history",
               depends_on:  "--output=",
               description: "Reconcile existing matched terminal ranges against complete history; " \
                            "requires `--overrides`."
        flag   "--formula-list=",
               description: "Match only the core formula names in a newline-separated file with " \
                            "`--new-history` or `--reconcile-history`, using bulk queries."
        conflicts "--formula-list", "--all"
        conflicts "--reconcile-history", "--new-history"
        conflicts "--reconcile-history", "--no-history"
        conflicts "--reconcile-history", "--json"
        conflicts "--reconcile-history", "--index"
        conflicts "--all", "--index"
        conflicts "--all", "--json"
        conflicts "--index", "--json"
        conflicts "--index", "--output"
        conflicts "--no-history", "--new-history"

        named_args [:formula]

        hide_from_man_page!
      end

      sig { override.void }
      def run
        validate_args

        formula_names = if (list = args.formula_list)
          File.readlines(list, chomp: true).reject(&:empty?).uniq
        end
        rejected_candidates = rejected_candidate_ids
        prefiltered = T.let([], T::Array[String])
        Formulary.enable_factory_cache!
        Homebrew::API.with_no_api_env do
          latest_macos = MacOSVersion.new((HOMEBREW_MACOS_NEWEST_UNSUPPORTED.to_i - 1).to_s).to_sym
          Homebrew::SimulateSystem.with(os: latest_macos, arch: :arm) do
            overrides = local_overrides
            matcher = Homebrew::Vulns::Match.new(repology:        local_repology,
                                                 overrides:,
                                                 bulk:            args.all? || args.index? || !formula_names.nil?,
                                                 strict_upstream: args.reconcile_history?)
            next emit_index(matcher) if args.index?

            emitter = build_emitter(formula_names:)
            begin
              if args.reconcile_history?
                on_error = ->(formula, error) { hold_upstream_formula(formula, error, emitter) }
              end
              matcher.each_advisory_batch(each_formula(formula_names:), on_error:) do |formula, hits|
                if args.reconcile_history? && emitter.is_a?(DirEmitter)
                  reconcile_formula(matcher, formula, hits, emitter, latest_macos:)
                else
                  emit_formula_records(matcher, formula, hits, emitter, overrides:, latest_macos:,
                                       rejected_candidates:, prefiltered:)
                end
              end
            rescue Homebrew::Vulns::OSV::Error => e
              onoe "OSV query failed: #{e.message}"
              Homebrew.failed = true
            end
            emitter.finish
            report_history_load_failures(matcher) if args.reconcile_history?
          end
        end
        return if prefiltered.none?

        puts "  #{prefiltered.length} rejected candidates skipped before history"
        prefiltered.sort.each { |id| puts "    #{id}" }
      end

      # `--output` and text mode write per-record and only accumulate counts;
      # `--json` accumulates the array (single-formula / PR-bot use, so bounded).
      class Emitter
        sig { params(_formula_name: String, _groups: T::Hash[String, T::Array[String]]).returns(T::Array[String]) }
        def prepare_aliases(_formula_name, _groups) = []

        sig { params(_record_id: String).returns(T::Boolean) }
        def alias_protected?(_record_id) = false

        # Keep every strategy and runtime subject. Ignore version values and
        # resource labels, but retain checkability and separate copies of the
        # same resource package: either can change the aggregate history.
        sig { params(record: T::Hash[T.untyped, T.untyped]).returns(T::Hash[String, T.untyped]) }
        def range_basis(record)
          record = JSON.parse(JSON.generate(record))
          affected = record["affected"]
          return {} unless affected.is_a?(Array)
          return {} unless affected.one?

          entry = affected.fetch(0)
          return {} unless entry.is_a?(Hash)

          ecosystem_specific = entry["ecosystem_specific"]
          ecosystem_specific = {} unless ecosystem_specific.is_a?(Hash)

          upstream_range_basis(record, ecosystem_specific)
        end

        sig { params(evidence: T::Hash[String, T.untyped]).returns(T::Array[String]) }
        def subject_identity(evidence)
          ecosystem = evidence["ecosystem"]
          name = evidence["name"]
          return [ecosystem, name] if ecosystem.is_a?(String) && name.is_a?(String)

          key = evidence["key"]
          key.is_a?(String) ? [unversioned_key(key)] : []
        end

        sig { params(key: String).returns(String) }
        def unversioned_key(key)
          key = key.delete_prefix("upstream:")
          key.start_with?("pkg:") ? key.sub(%r{@[^/@]*\z}, "") : key
        end

        sig { params(_record: T::Hash[Symbol, T.untyped]).returns(T::Boolean) }
        def range_basis_changed?(_record) = false

        sig { params(_record_id: String).returns(T::Boolean) }
        def history_required?(_record_id) = true

        sig { params(_record_id: String, _boundary: String).returns(T::Boolean) }
        def fixed_boundary_valid?(_record_id, _boundary) = true

        sig { void }
        def record_history_walk; end

        sig { params(_formula_name: String, _reasons: T::Array[Symbol]).void }
        def record_held(_formula_name, _reasons); end

        sig { params(_record_id: String).returns(T.nilable(Symbol)) }
        def reviewed_range_state(_record_id); end

        sig { params(_record_id: String, _boundary: String).returns(T::Boolean) }
        def reintroduction_boundary_valid?(_record_id, _boundary) = true

        sig {
          params(record: T::Hash[Symbol, T.untyped], revalidated: T::Boolean, initial_introduction: T::Boolean).void
        }
        def emit(record, revalidated: false, initial_introduction: false); end

        sig { void }
        def finish; end

        private

        sig {
          params(record: T::Hash[String, T.untyped], ecosystem_specific: T::Hash[String, T.untyped])
            .returns(T::Hash[String, T.untyped])
        }
        def upstream_range_basis(record, ecosystem_specific)
          database_specific = record["database_specific"]
          evidence = Array(database_specific["upstream_evidence"]) if database_specific.is_a?(Hash)
          evidence = Array(evidence).grep(Hash)
          subjects = evidence.group_by { |row| row["resource"] }.map do |resource, rows|
            identities = rows.filter_map do |row|
              identity = subject_identity(row)
              next if identity.empty?

              [row["strategy"].to_s, identity, row["subject_version"].nil? ? "unknown" : "versioned"]
            end
            [resource ? "resource" : "primary", identities.uniq.sort]
          end
          basis = { "subjects" => subjects.sort }
          resource_purl = ecosystem_specific["resource_purl"]
          if resource_purl.is_a?(String)
            resource = evidence.find { |row| row["resource"] && row["key"] == resource_purl }
            basis["resource_purl"] = resource ? subject_identity(resource) : [unversioned_key(resource_purl)]
          end
          upstream_fixed_in = ecosystem_specific["upstream_fixed_in"]
          basis["upstream_fixed_in"] = upstream_fixed_in if upstream_fixed_in.is_a?(String)
          basis
        end
      end

      class DirEmitter < Emitter
        sig {
          params(dir: String, verbose: T::Boolean, close_open_ranges: T::Boolean, reconcile_history: T::Boolean,
                 formula_names: T.nilable(T::Array[String])).void
        }
        def initialize(dir, verbose:, close_open_ranges:, reconcile_history: false, formula_names: nil)
          super()
          FileUtils.mkdir_p(dir)
          @dir = dir
          @verbose = verbose
          @close_open_ranges = close_open_ranges
          @reconcile_history = reconcile_history
          @formula_names = formula_names
          @deleted = T.let(0, Integer)
          @reconciliation_skips = T.let({}, T::Hash[Symbol, Integer])
          @reconciliation_seen = T.let({}, T::Hash[String, T::Boolean])
          @written = T.let(0, Integer)
          @unchanged = T.let(0, Integer)
          @skipped_generated = T.let(0, Integer)
          @basis_changed = T.let(0, Integer)
          @history_walks = T.let(0, Integer)
          @held = T.let(0, Integer)
          @held_by_reason = T.let({}, T::Hash[Symbol, T::Hash[String, Integer]])
          @alias_targets = T.let({}, T::Hash[String, T::Array[String]])
          @protected_aliases = T.let({}, T::Hash[String, T::Boolean])
          @alias_records = T.let({}, T::Hash[String, T.untyped])
          @identity_paths = T.let({}, T::Hash[String, T::Array[String]])
          @path_identities = T.let({}, T::Hash[String, T::Array[String]])
          @alias_index_loaded = T.let(false, T::Boolean)
        end

        sig {
          override.params(record: T::Hash[Symbol, T.untyped], revalidated: T::Boolean, initial_introduction: T::Boolean).void
        }
        def emit(record, revalidated: false, initial_introduction: false)
          updates = alias_target_paths(record.fetch(:id)).filter_map do |path|
            candidate = record.deep_dup
            existing = alias_record(path) if File.file?(path)
            if existing.is_a?(Hash)
              candidate[:id] = existing.fetch("id")
              candidate[:upstream] = (Array(existing["upstream"]) + Array(candidate[:upstream])).uniq
              next unless compatible_ranges?(existing, candidate, revalidated:)
            elsif File.file?(path)
              candidate[:id] = File.basename(path, ".json")
            end
            merged = Homebrew::Vulns::OsvExport.merge_existing(
              path, candidate, close_open_ranges: @close_open_ranges, initial_introduction:
            )
            [path, merged]
          end

          updates.each do |path, merged|
            if merged.nil?
              @unchanged += 1
              next
            end
            File.write(path, "#{JSON.pretty_generate(merged)}\n")
            puts "  wrote #{path}" if @verbose
            @written += 1
          end
        end

        sig { override.void }
        def finish
          # Reconciliation counts the records that it holds in its own summary.
          held = "#{@held} held, " unless @reconcile_history
          Utils::Output.ohai "#{@written} records written to #{@dir} " \
                             "(#{@unchanged} unchanged, #{@skipped_generated} generated left as-is, " \
                             "#{@history_walks} history walks, #{held}" \
                             "#{@basis_changed} range-basis skips)"
          if @reconcile_history
            ensure_alias_index
            formula_names = @formula_names
            unmatched = @alias_records.count do |path, record|
              next false unless record.is_a?(Hash)
              next false if formula_names&.exclude?(record.dig("affected", 0, "package", "name"))

              record.dig("database_specific", "source") == "matched" && !@reconciliation_seen[path]
            end
            puts "  Reconciliation: #{@deleted} deleted; #{unmatched} matched records not revisited"
            @reconciliation_skips.sort.each { |reason, count| puts "    #{reason}: #{count}" }
          end
          return if @held_by_reason.empty?

          puts "  Held candidates by reason:"
          @held_by_reason.sort.each do |reason, formulae|
            puts "    #{reason}: #{formulae.values.sum}"
            formulae.sort.each { |formula, count| puts "      #{formula}: #{count}" }
          end
        end
      end

      require_relative "advisory_match/aliases"
      require_relative "advisory_match/reviewed_records"
      require_relative "advisory_match/intervals"
      require_relative "advisory_match/reconcile"
      require_relative "advisory_match/boundaries"
      require_relative "advisory_match/alias_index"

      class JsonEmitter < Emitter
        sig { void }
        def initialize
          super
          @records = T.let([], T::Array[T::Hash[Symbol, T.untyped]])
        end

        sig {
          override.params(record: T::Hash[Symbol, T.untyped], revalidated: T::Boolean, initial_introduction: T::Boolean).void
        }
        def emit(record, revalidated: false, initial_introduction: false)
          @records << record
        end

        sig { override.void }
        def finish
          puts JSON.pretty_generate(@records)
        end
      end

      class CountEmitter < Emitter
        sig { void }
        def initialize
          super
          @count = T.let(0, Integer)
        end

        sig {
          override.params(_record: T::Hash[Symbol, T.untyped], revalidated: T::Boolean, initial_introduction: T::Boolean).void
        }
        def emit(_record, revalidated: false, initial_introduction: false)
          @count += 1
        end

        sig { override.void }
        def finish
          Utils::Output.ohai "#{@count} candidate records"
        end
      end

      private

      sig { returns(T::Set[String]) }
      def rejected_candidate_ids
        if (path = args.rejected_candidates)
          File.foreach(path, chomp: true).filter_map do |line|
            id = line.sub(/#.*/, "").strip
            id unless id.empty?
          end.to_set
        else
          Set.new
        end
      end

      sig { void }
      def validate_args
        if args.formula_list && !args.reconcile_history? && !args.new_history?
          raise UsageError, "`--formula-list` requires `--new-history` or `--reconcile-history`"
        end
        if args.reconcile_history? && !args.overrides
          raise UsageError, "`--reconcile-history` requires an explicit `--overrides` file"
        end
        return if !args.formula_list || args.named.empty?

        raise UsageError, "`--formula-list` does not take named arguments"
      end
    end

    require_relative "advisory_match/records"
    require_relative "advisory_match/record"
    require_relative "advisory_match/platforms"
    require_relative "advisory_match/reconciliation"
    require_relative "advisory_match/output"
  end
end
