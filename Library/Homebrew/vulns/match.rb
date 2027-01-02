# typed: strict
# frozen_string_literal: true

require "utils/output"

require "formula_versions"
require "vulns/advisory_overrides"
require "vulns/cpan_sec"
require "vulns/history"
require "vulns/identify"
require "vulns/osv"
require "vulns/osv_export"
require "vulns/repology"
require "vulns/scanner"
require "vulns/vulnerability"

module Homebrew
  module Vulns
    # Authoring-time advisory matcher. For a given {Formula} it derives every
    # OSV.dev query key it can (forge repository, language-registry package for
    # the primary URL and each `resource`, distro source packages via
    # {Repology}, CPAN distribution via {CPANSec}), issues *versionless* queries
    # against each, resolves distro advisories to their upstream CVEs, and
    # evaluates each hit's affected range against the version we ship.
    #
    # Runs in `Homebrew/advisory-database` CI and the homebrew-core PR bot to
    # produce candidate `BREW-*` records for human review; never on a user's
    # machine, so request volume is traded for recall and every candidate
    # carries a strategy/confidence label for the reviewer.
    class Match
      include Utils::Output::Mixin

      # Descending precision. When several strategies reach the same CVE the
      # highest is reported as the hit's primary strategy; the rest are kept as
      # supporting evidence.
      STRATEGY_PRECISION = T.let(
        { git: 4, registry: 3, cpansa: 2, distro: 1 }.freeze,
        T::Hash[Symbol, Integer],
      )

      # Recorded in `database_specific.confidence` for the reviewer.
      CONFIDENCE = T.let(
        { git: "high", registry: "high", cpansa: "medium", distro: "low" }.freeze,
        T::Hash[Symbol, String],
      )

      # An affected Homebrew interval. A missing fix leaves the interval open.
      class Interval < T::Struct
        const :introduced, String
        const :fixed, T.nilable(String)

        sig { returns(T::Boolean) }
        def valid?
          return false if introduced.blank?

          introduced_version = PkgVersion.parse(introduced)
          fixed = self.fixed
          return true if fixed.nil?

          fixed.present? && introduced_version < PkgVersion.parse(fixed)
        rescue ArgumentError
          false
        end

        sig { returns(T::Array[T::Hash[Symbol, String]]) }
        def events
          events = T.let([{ introduced: }], T::Array[T::Hash[Symbol, String]])
          fixed = self.fixed
          events << { fixed: } if fixed
          events
        end

        # Union copies and platforms before choosing Homebrew label boundaries.
        sig { params(intervals: T::Array[Interval]).returns(T::Array[Interval]) }
        def self.union(intervals)
          merged = T.let([], T::Array[Interval])
          intervals.sort_by { |interval| PkgVersion.parse(interval.introduced) }
                   .each_with_object(merged) do |interval, merged|
            previous = merged.last
            if previous.nil?
              merged << interval
            elsif (fixed = previous.fixed)
              if PkgVersion.parse(interval.introduced) > PkgVersion.parse(fixed)
                merged << interval
              else
                last_fixed = interval.fixed
                last_fixed = fixed if last_fixed && PkgVersion.parse(last_fixed) < PkgVersion.parse(fixed)
                merged[-1] = previous.with(fixed: last_fixed)
              end
            end
          end
        end
      end

      # A history decision, not permission to replace a stored record. Callers
      # must also validate its provenance and observe every required platform.
      class ReconciledHistory < T::Struct
        const :state, Symbol
        const :intervals, T::Array[Interval], default: []
        const :reasons, T::Array[Symbol]

        sig { returns(T.nilable(String)) }
        def introduced = intervals.first&.introduced

        sig { returns(T.nilable(String)) }
        def fixed = intervals.last&.fixed

        sig { returns(T::Array[T::Hash[Symbol, String]]) }
        def events = intervals.flat_map(&:events)

        sig { params(results: T::Array[ReconciledHistory]).returns(ReconciledHistory) }
        def self.combine(results)
          reasons = results.flat_map(&:reasons)
          reasons << :preserved if results.any? { |result| result.state == :preserved }
          if (results.empty? || results.any? do |result|
            [:range, :never_affected].exclude?(result.state)
          end) && reasons.empty?
            reasons << :unsupported_result
          end
          combine_ranges(results, reasons)
        end

        sig {
          params(results: T::Array[Homebrew::Vulns::Match::ReconciledHistory], reasons: T::Array[Symbol])
            .returns(ReconciledHistory)
        }
        private_class_method def self.combine_ranges(results, reasons)
          ranges = results.select { |result| result.state == :range }
          if ranges.any? { |result| result.intervals.empty? || result.intervals.any? { |interval| !interval.valid? } }
            reasons << :invalid_interval
          end
          return new(state: :unresolved, reasons: reasons.uniq.sort) if reasons.any?

          intervals = Interval.union(ranges.flat_map(&:intervals))
          new(state: intervals.empty? ? :never_affected : :range, intervals:, reasons: [])
        end
      end

      class HistoricalObservation < T::Struct
        const :version, PkgVersion
        const :state, Symbol
        const :patched, T::Boolean
        const :reasons, T::Array[Symbol]
      end

      Identity = Struct.new(
        :git_repo, :git_tag, :primary_package, :resource_packages, :distro_packages,
        keyword_init: true
      ) do
        sig { returns(T::Boolean) }
        def identifiable?
          !git_repo.nil? || !primary_package.nil? || resource_packages.any? || distro_packages.any?
        end
      end

      # `ecosystem`/`name` are the OSV `package` fields queried, so a hit's
      # `affected[]` entry can be matched back to this evidence.
      # `subject_version` is the version to evaluate that entry's ranges
      # against: the formula version for the primary source, the pinned
      # resource version for a resource, `nil` for distro (whose versions are
      # not comparable to ours). `advisory` carries the CPANSA record for
      # `:cpansa` evidence so its constraint strings survive to
      # {#range_status}. `source_record` is the {Vulnerability} this evidence
      # was matched against (attached at hit-construction time), so after
      # {#dedup_by_aliases} merges hits each evidence still points at the record
      # whose `affected[]` it should be checked against.
      Evidence = Struct.new(:strategy, :ecosystem, :name, :subject_version, :key, :resource,
                            :advisory, :source_record, keyword_init: true) do
        sig { params(record: Vulnerability).returns(T.untyped) }
        def with_source(record)
          if source_record
            self
          else
            self.class.new(**to_h, source_record: record).freeze
          end
        end
      end

      # Stored resource provenance is a query hint, never a historical verdict.
      class ResourceRecord < T::Struct
        const :id, String
        const :upstream, T::Array[String]
        const :evidence, T::Array[Evidence]
      end

      class Hit
        sig { returns(Vulnerability) }
        attr_reader :vulnerability

        sig { returns(T::Array[Evidence]) }
        attr_reader :evidence

        sig { params(vulnerability: Vulnerability, evidence: T::Array[Evidence]).void }
        def initialize(vulnerability:, evidence:)
          raise ArgumentError, "Hit requires at least one Evidence" if evidence.empty?

          @vulnerability = vulnerability
          resolved_evidence = evidence.map { |e| e.with_source(vulnerability) }
                                      .sort_by { |e| -STRATEGY_PRECISION.fetch(e.strategy) }
                                      .freeze
          @evidence = T.let(resolved_evidence, T::Array[Evidence])
        end

        # Distro matches without a subject version cannot contribute to version comparisons.
        sig { returns(T::Array[Evidence]) }
        def versioned_evidence
          evidence.reject { |ev| ev.strategy == :distro && ev.subject_version.nil? }
        end

        sig { returns(Evidence) }
        def primary_evidence
          evidence.fetch(0)
        end

        sig { returns(Symbol) }
        def strategy
          primary_evidence.strategy
        end

        sig { returns(T.nilable(String)) }
        def resource
          primary_evidence.resource
        end

        sig { returns(String) }
        def canonical_id
          vulnerability.cve_ids.min || vulnerability.id
        end

        sig { returns(T::Array[String]) }
        def identifiers
          (vulnerability.identifiers + evidence.flat_map { |item| item.source_record&.identifiers || [] }).uniq
        end
      end

      sig {
        params(repology: T.nilable(Repology), cpan_sec: T.nilable(CPANSec),
               overrides: T.nilable(AdvisoryOverrides), bulk: T::Boolean, strict_upstream: T::Boolean).void
      }
      def initialize(repology: nil, cpan_sec: nil, overrides: nil, bulk: false, strict_upstream: false)
        @repology = repology
        @cpan_sec = cpan_sec
        @overrides = overrides
        @bulk = bulk
        @strict_upstream = strict_upstream
        @vuln_cache = T.let({}, T::Hash[String, T.nilable(Vulnerability)])
        @vuln_errors = T.let({}, T::Hash[String, OSV::Error])
        @history = T.let(History.new, History)
        @reconciliation_observations = T.let(
          {}.compare_by_identity,
          T::Hash[Formula, T::Hash[[T::Array[String], T::Array[Evidence]], HistoricalObservation]],
        )
      end

      sig { returns(T::Array[History::LoadFailure]) }
      def history_load_failures = @history.load_failures

      sig { returns(Repology) }
      def repology
        @repology ||= Repology.load
      end

      sig { returns(CPANSec) }
      def cpan_sec
        @cpan_sec ||= CPANSec.load
      end

      sig { params(formula: Formula).returns(Identity) }
      def identify(formula)
        stable = formula.stable
        stable_url = stable&.url
        Identity.new(
          git_repo:          Identify.repo_url(stable_url, formula.head&.url, formula.homepage),
          git_tag:           Identify.tag(stable_url) || stable&.specs&.dig(:tag) || stable&.version&.to_s,
          primary_package:   primary_registry_package(formula),
          resource_packages: formula.resources.filter_map do |r|
            pkg = Identify.registry_package(r.url)
            [r.name, pkg] if pkg
          end.to_h.freeze,
          distro_packages:   distro_packages_for(formula.name),
        ).freeze
      end

      # Return the formula's source-derived registry package, unless a reviewed
      # override supplies an identity for formulae built from non-registry URLs.
      # Historical conflicts are uncheckable so one stale override cannot abort
      # matching every formula.
      sig {
        params(formula: Formula, strict: T::Boolean).returns(T.nilable(Identify::RegistryPackage))
      }
      def primary_registry_package(formula, strict: true)
        derived = Identify.registry_package(formula.stable&.url)
        override = @overrides&.registry_package_override(formula.name)
        return derived unless override

        if derived
          if derived.ecosystem != override.ecosystem || derived.name != override.name
            raise AdvisoryOverrides::Error, "#{formula.name}.registry_package conflicts with its source URL" if strict

            return
          end
          return derived
        end

        version = formula.stable&.version&.to_s
        return if version.nil?

        Identify.registry_package_for(ecosystem: override.ecosystem, name: override.name, version:)
      end

      sig { params(formula_name: String, identifiers: T::Array[String]).returns(T::Boolean) }
      def preserve_homebrew_ranges?(formula_name, identifiers)
        !!@overrides&.preserve_homebrew_ranges?(formula_name, identifiers)
      end

      sig { params(formula_name: String).returns(T::Boolean) }
      def skip_formula?(formula_name)
        !!@overrides&.skip_formula?(formula_name)
      end
    end

    require_relative "match/queries"
    require_relative "match/resources"
    require_relative "match/upstream"
    require_relative "match/fetch"
    require_relative "match/ranges"
    require_relative "match/records"
    require_relative "match/history"
    require_relative "match/observations"
    require_relative "match/boundaries"
  end
end
