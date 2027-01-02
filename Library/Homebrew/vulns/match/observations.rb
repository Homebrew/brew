# typed: strict
# frozen_string_literal: true

module Homebrew
  module Vulns
    class Match
      # Preserve disagreements within an upstream alias family and unknown
      # subjects even when another subject is affected. Both prevent a history
      # rewrite, although ordinary matching can still report the affected hit.
      sig { params(formula: Formula, hit: Hit).returns(HistoricalObservation) }
      def reconciliation_observation(formula, hit)
        reasons = T.let([], T::Array[Symbol])
        subjects = hit.versioned_evidence.group_by(&:resource).flat_map do |resource, evidence|
          unversioned, versioned = evidence.partition { |ev| ev.subject_version.nil? }
          states = subject_states(formula, versioned)
          states << :unknown if unversioned.any?
          states.map! do |state|
            next state if state != :absent

            resource ? :fixed : :subject_changed
          end
          reasons << :uncomparable_source if states.include?(:unknown)
          reasons.concat([:subject_changed, :prerelease_boundary].freeze & states)
          if states.include?(:affected) && states.intersect?([:fixed, :not_applicable])
            reasons << :conflicting_upstream
          end
          states
        end
        reasons << :uncomparable_source if subjects.empty?
        state = aggregate_subject_state(subjects)

        resolved = resolved_ids(formula)
        HistoricalObservation.new(version: formula.pkg_version, state:,
                                  patched: resolved.intersect?(hit.identifiers.map(&:upcase)), reasons:)
      end

      # Resolve a historical subject by upstream package identity so resource
      # label changes do not look like removals. The boolean distinguishes a
      # package that was absent (not affected at that revision) from one that
      # was present but had no comparable version (uncheckable).
      sig { params(formula: Formula, evidence: Evidence).returns([T::Boolean, T.nilable(String)]) }
      def subject_version_at(formula, evidence)
        return primary_subject_version(formula, evidence) unless evidence.resource

        exact_resource = formula.resources.find { |resource| resource.name == evidence.resource }
        exact_identity_unknown = T.let(false, T::Boolean)
        if exact_resource
          exact_package = Identify.registry_package(exact_resource.url)
          if exact_package.nil?
            # A reused resource label is not enough to prove package identity.
            # Search the remaining resources in case the package was renamed,
            # then leave this revision uncheckable if no identity can be found.
            exact_identity_unknown = true
          elsif exact_package.ecosystem == evidence.ecosystem && exact_package.name == evidence.name
            return [true, exact_package.version]
          end
        end

        formula.resources.each do |resource|
          next if resource.equal?(exact_resource)

          package = Identify.registry_package(resource.url)
          next if package.nil?
          next if package.ecosystem != evidence.ecosystem || package.name != evidence.name

          return [true, package.version]
        end

        return [true, nil] if exact_identity_unknown

        [false, nil]
      end

      private

      sig { params(subjects: T::Array[Symbol]).returns(Symbol) }
      def aggregate_subject_state(subjects)
        if subjects.include?(:affected)
          :affected
        elsif subjects.intersect?([:unknown, :subject_changed, :prerelease_boundary]) || subjects.empty?
          :unknown
        elsif subjects.include?(:fixed)
          :fixed
        else
          :not_applicable
        end
      end

      sig { params(formula: Formula).returns(T::Array[String]) }
      def resolved_ids(formula)
        resolved = Scanner.resolved_ids(formula.serialized_patches).map(&:upcase)
        formula.resources.each do |resource|
          resource.patches.each do |patch|
            resolved.concat(patch.resolves.map(&:upcase)) if patch.is_a?(ExternalPatch) || patch.is_a?(LocalPatch)
          end
        end
        resolved
      end

      # The state of one subject in `formula` according to each source. As in
      # `range_status`, a source that cannot be compared (such as a commit-only
      # GIT range) does not hide a comparison of the same subject from another
      # source. Absence is not a comparison, so callers must interpret it.
      sig { params(formula: Formula, evidence: T::Array[Evidence]).returns(T::Array[Symbol]) }
      def subject_states(formula, evidence)
        states = evidence.map do |ev|
          present, version = subject_version_at(formula, ev)
          next :absent unless present
          next :unknown if version.nil?
          next :prerelease_boundary if evidence_prerelease_boundary?(ev, version)

          evidence_range_status(ev, version)&.state || :unknown
        end
        states -= [:unknown] if states.intersect?([:affected, :fixed, :not_applicable])
        states
      end

      sig { params(formula: Formula, evidence: Evidence).returns([T::Boolean, T.nilable(String)]) }
      def primary_subject_version(formula, evidence)
        stable = formula.stable
        stable_url = stable&.url
        if evidence.ecosystem == "GIT"
          repo = Identify.repo_url(stable_url, formula.head&.url, formula.homepage)
          return [true, nil] if repo.nil?
          return [true, nil] if repo != evidence.name

          version = Identify.tag(stable_url) || stable&.specs&.dig(:tag) || stable&.version&.to_s
          return [true, version]
        end

        primary_package = primary_registry_package(formula, strict: false)
        return [true, nil] if primary_package.nil?
        if primary_package.ecosystem != evidence.ecosystem || primary_package.name != evidence.name
          return [false, nil]
        end

        [true, primary_package.version]
      end
    end
  end
end
