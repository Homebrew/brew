# typed: strict
# frozen_string_literal: true

require "json"
require "fileutils"
require "pkg_version"
require "uri"
require "vulns/osv"
require "vulns/scanner"
require "vulns/osv_export/ranges"
require "vulns/osv_export/records"
require "vulns/osv_export/transitions"

module Homebrew
  module Vulns
    # Emits OSV-schema records for the `Homebrew` ecosystem describing CVEs that
    # homebrew-core formulae resolve via shipped patches.
    #
    # One record is written per (formula, vulnerability id) pair found in
    # `serialized_patches[].resolves`. The record states that the formula was
    # affected up to (but not including) the currently shipped version+revision;
    # this is a "fixed at or before what we ship today" approximation, since the
    # precise fix boundary requires homebrew-core git archaeology.
    #
    # Record shape follows the OSV 1.7 schema and mirrors the Debian DSA layout
    # (`upstream` listing the source CVE, `affected[].ranges` of type
    # `ECOSYSTEM`, `ecosystem_specific` carrying the resolving patch detail).
    #
    # See {Homebrew::DevCmd::GenerateVulnsAdvisories} for the entry point and
    # https://github.com/Homebrew/advisory-database for the published
    # feed.
    module OsvExport
      # https://ossf.github.io/osv-schema/ — value of the emitted
      # `schema_version` field, pinning the OSV schema release these records
      # target. `Homebrew` and `BREW` were registered in that schema in
      # ossf/osv-schema#576.
      SCHEMA_VERSION = "1.7.3"
      ECOSYSTEM = "Homebrew"
      ID_PREFIX = "BREW"
      RANGE_EVENT_KEYS = %w[introduced fixed last_affected limit].freeze
      TERMINAL_EVENT_KEYS = %w[fixed last_affected limit].freeze
      private_constant :RANGE_EVENT_KEYS, :TERMINAL_EVENT_KEYS

      # `annotated` is a list of `[formula, serialized_patches]` pairs. The
      # patches are passed in rather than read from the formula so callers can
      # supply the union across OS/architecture variations (a `patch` inside an
      # `on_linux`/`on_intel` block only appears in `Formula#serialized_patches`
      # under the matching {SimulateSystem}).
      #
      # `first_fixed`, when given, is called `(formula, vuln_id) -> String?` for
      # records with no readable existing file to derive an accurate `fixed` boundary
      # (e.g. via {FormulaVersions} git history). It may return
      # `:history_unavailable` to skip a new record when no boundary can be
      # verified; existing records preserve their on-disk `ranges` regardless.
      sig {
        params(annotated:   T::Array[[Formula, T::Array[T::Hash[String, T.untyped]]]],
               dir:         T.any(String, Pathname),
               first_fixed: T.nilable(T.proc
                                         .params(formula: Formula, vuln_id: String)
                                         .returns(T.nilable(T.any(String, Symbol)))),
               now:         Time)
          .returns(T::Array[String])
      }
      def self.run(annotated, dir, first_fixed: nil, now: Time.now.utc)
        FileUtils.mkdir_p(dir)
        written = []
        upstream_cache = T.let({}, T::Hash[String, T.any(T::Hash[String, T.untyped], Symbol)])

        annotated.each do |formula, patches|
          Scanner.resolved_ids(patches).each do |vuln_id|
            upstream = upstream_cache.fetch(vuln_id) { upstream_cache[vuln_id] = fetch_upstream(vuln_id) }
            path = File.join(dir, "#{record_id(formula, vuln_id)}.json")
            # A transient OSV outage would otherwise strip summary/severity/etc.
            # from an existing enriched record; leave it untouched instead.
            next if upstream == :failed && File.file?(path)

            fixed_result = T.let(nil, T.nilable(T.any(String, Symbol)))
            fixed_result = first_fixed.call(formula, vuln_id) if first_fixed && !existing_record?(path)
            fixed = case fixed_result
            when String
              fixed_result
            when nil
              formula.pkg_version.to_s
            when :history_unavailable
              next
            else
              raise TypeError, "unexpected first-fixed result: #{fixed_result.inspect}"
            end
            record = record_for(formula, vuln_id, patches:, fixed:,
                                upstream: upstream.is_a?(Hash) ? upstream : nil, now:)
            merged = merge_existing(path, record)
            next if merged.nil?

            File.write(path, "#{JSON.pretty_generate(merged)}\n")
            written << path
          end
        end

        written
      end

      # If a record already exists at `path`, carry forward its `published`
      # timestamp and `affected[].ranges` (so a terminal boundary does not
      # drift to today's `pkg_version`), and skip the write entirely when
      # nothing else has changed. `close_open_ranges` lets the matcher merge a
      # newly discovered `fixed` or reintroduced event into an existing range
      # while preserving its reviewed history. `initial_introduction` repairs
      # unreviewed ranges without reopening valid terminal ranges. Records for
      # annotations no longer in core are simply not visited, so they persist.
      sig {
        params(path: String, record: T::Hash[Symbol, T.untyped], close_open_ranges: T::Boolean,
               initial_introduction: T::Boolean)
          .returns(T.nilable(T::Hash[Symbol, T.untyped]))
      }
      def self.merge_existing(path, record, close_open_ranges: false, initial_introduction: false)
        return record unless File.file?(path)

        existing = JSON.parse(File.read(path))
        return record unless existing.is_a?(Hash)

        preserve_publication_date(record, existing)
        affected_records = Array(record[:affected])
        if close_open_ranges
          affected_records.each_with_index do |affected, index|
            # Complete histories are not single boundary transitions. Only an
            # initial repair may copy their events into unreviewed ranges.
            if multiple_intervals?(affected[:ranges])
              return nil unless initial_introduction

              next
            end

            existing_ranges = existing.dig("affected", index, "ranges")
            next unless existing_ranges

            return nil unless valid_transition?(existing_ranges, affected[:ranges], initial_introduction:)
          end
        end

        affected_records.each_with_index do |affected, index|
          existing_ranges = existing.dig("affected", index, "ranges")
          next unless existing_ranges

          affected[:ranges] = if close_open_ranges
            merge_range_transitions(existing_ranges, affected[:ranges], initial_introduction:)
          else
            existing_ranges
          end
        end

        # Compare as parsed structures so key ordering (which JSON does not
        # define but Ruby serialisation preserves) does not cause spurious
        # rewrites of a hand-formatted or differently-serialised existing file.
        return if JSON.parse(JSON.generate(record)).except("modified") == existing.except("modified")

        record
      rescue JSON::ParserError
        record
      end

      sig { params(record: T::Hash[Symbol, Object], existing: T::Hash[String, Object]).void }
      private_class_method def self.preserve_publication_date(record, existing)
        # Records written before `published` was introduced only have
        # `modified`; use it as the migration value so `published` does not
        # jump forward to today on first rewrite.
        if (existing_published = existing["published"] || existing["modified"])
          record[:published] = existing_published
        end
      end

      sig { params(existing_ranges: Object, ranges: Object, initial_introduction: T::Boolean).returns(T::Boolean) }
      private_class_method def self.valid_transition?(existing_ranges, ranges, initial_introduction:)
        fixed = explicit_fixed(ranges)
        return false if fixed && !fixed_follows?(existing_ranges, fixed)
        return true if initial_introduction

        introduced = explicit_reintroduction(ranges)
        !introduced || reintroduction_follows?(existing_ranges, introduced)
      end

      # A file that is not a record, or is too damaged to parse, has no boundary to keep, so it is a new record.
      sig { params(path: String).returns(T::Boolean) }
      def self.existing_record?(path)
        File.file?(path) && JSON.parse(File.read(path)).is_a?(Hash)
      rescue JSON::ParserError
        false
      end
      private_class_method :existing_record?

      # Returns `:failed` (not `nil`) on error so callers can distinguish a
      # transient outage from a successful fetch that returned no enrichment.
      sig { params(vuln_id: String).returns(T.any(T::Hash[String, T.untyped], Symbol)) }
      def self.fetch_upstream(vuln_id)
        OSV.vulnerability(vuln_id)
      rescue OSV::Error
        :failed
      end
    end
  end
end
