# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Reconstruct every representable affected interval from complete history.
      # Callers can emit new candidates or reconcile matched records; generated
      # patch-fix records must retain their annotation-based ranges.
      # Unlike first_fixed_version, this must visit builds before the first
      # transition, including below-introduced versions and removed resources.
      # An unresolved or protected result never supplies replacement boundaries.
      sig {
        params(formula: Formula, hit: Hit, require_resource_presence: T::Boolean,
               reuse_platforms: T::Boolean).returns(ReconciledHistory)
      }
      def reconcile_history(formula, hit, require_resource_presence: false, reuse_platforms: false)
        if preserve_homebrew_ranges?(formula.name, hit.identifiers)
          return ReconciledHistory.new(state: :preserved, reasons: [])
        end

        unseen = if require_resource_presence
          hit.evidence.select(&:resource).dup
        else
          []
        end
        # Matching metadata alone does not identify an observation: constraints
        # and the alias family (including patch annotations) must also agree.
        observation_key = [hit.identifiers, hit.evidence]
        observe = lambda do |build|
          unseen.reject! do |ev|
            present, version = subject_version_at(build, ev)
            present && !version.nil?
          end
          if reuse_platforms && @history.platform_independent?(build)
            cached = @reconciliation_observations[build] ||= {}
            cached[observation_key] ||= reconciliation_observation(build, hit)
          else
            reconciliation_observation(build, hit)
          end
        end
        observations = [observe.call(formula)]
        result = @history.walk(formula, complete: true, reuse_platforms:) do |old|
          observations << observe.call(old)
          nil
        end
        reasons = observations.flat_map(&:reasons)
        reasons << :resource_not_found if unseen.any?
        reasons << :history_unavailable unless result.nil?
        if @overrides&.advisory_override(formula.name, hit.identifiers)
          reasons << :upstream_override_requires_review
        end

        intervals = affected_intervals(observations)
        if intervals.last&.fixed.nil? && intervals.any? &&
           observations.none? { |row| row.version == formula.pkg_version && row.state == :affected }
          reasons << :unrepresentable_interval
        end

        reasons << :advisory_patch_requires_review if patched_in_interval?(observations, intervals)

        return ReconciledHistory.new(state: :unresolved, reasons: reasons.uniq.sort) if reasons.any?
        return ReconciledHistory.new(state: :never_affected, reasons: []) if intervals.empty?

        ReconciledHistory.new(state: :range, intervals:, reasons: [])
      end

      sig { params(formula: Formula, hit: Hit).returns(T.nilable(Symbol)) }
      def aggregate_state_at(formula, hit)
        # Evidence built without a subject_version (distro queries, own-
        # identity rows for a formula with no derivable tag) is deliberately
        # uncheckable and must stay that way at historical revisions too;
        # substituting the historical formula version would compare it
        # against the distro record's distro-versioned range.
        subjects = hit.evidence.reject { |ev| ev.subject_version.nil? }.group_by(&:resource)
        results = subjects.flat_map do |_, evidence|
          states = evidence.map do |ev|
            present, subject = subject_version_at(formula, ev)
            # Absence means this formula revision did not ship the vulnerable
            # package. Treat it as fixed for boundary walking so a temporary
            # removal can be the fix boundary while still allowing the walk to
            # find an older affected revision.
            next :absent unless present
            next :unknown if subject.nil?
            next :prerelease_boundary if evidence_prerelease_boundary?(ev, subject)

            evidence_range_status(ev, subject)&.state || :unknown
          end
          # As in `range_status`, a source that cannot be compared (such as a
          # commit-only GIT range) does not hide a comparison of the same
          # subject from another source. Other subjects still fail closed.
          states -= [:unknown] if states.intersect?([:affected, :fixed, :not_applicable])
          states.map do |state|
            next :fixed if state == :absent

            state
          end
        end
        return if results.empty? || results.include?(:prerelease_boundary)
        return :affected if results.include?(:affected)
        return if results.include?(:unknown)
        return :fixed if results.include?(:fixed)

        :not_applicable
      end

      private

      sig { params(observations: T::Array[HistoricalObservation], intervals: T::Array[Interval]).returns(T::Boolean) }
      def patched_in_interval?(observations, intervals)
        observations.any? do |row|
          row.patched && (intervals.empty? || intervals.any? do |interval|
            fixed = interval.fixed
            row.version >= PkgVersion.parse(interval.introduced) && (!fixed || row.version <= PkgVersion.parse(fixed))
          end)
        end
      end

      sig { params(observations: T::Array[HistoricalObservation]).returns(T::Array[Interval]) }
      def affected_intervals(observations)
        intervals = T.let([], T::Array[Interval])
        observations.sort_by(&:version).chunk_while { |left, right| left.version == right.version }.each do |builds|
          version = builds.fetch(0).version
          previous = intervals.last
          if builds.any? { |build| build.state == :affected }
            intervals << Interval.new(introduced: version.to_s) if previous.nil? || previous.fixed
          elsif previous && previous.fixed.nil?
            intervals[-1] = previous.with(fixed: version.to_s)
          end
        end
        intervals
      end
    end
  end
end
