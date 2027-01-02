# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class AdvisoryMatch
      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hit: Homebrew::Vulns::Match::Hit,
               status: T.nilable(Homebrew::Vulns::Vulnerability::RangeStatus), emitter: Emitter,
               overrides: T.nilable(Homebrew::Vulns::AdvisoryOverrides),
               history: T.proc.params(id: String).returns(Homebrew::Vulns::Match::ReconciledHistory)).void
      }
      def emit_record(matcher, formula, hit, status, emitter, overrides:, &history)
        record_id = matcher.record_id(formula, hit)
        return if emitter.alias_protected?(record_id)

        reviewed_state = emitter.reviewed_range_state(record_id)
        if prerelease_boundary?(matcher, hit, status, reviewed_state)
          opoo "#{record_id}: prerelease_boundary in current version; leaving reviewed record unchanged"
          return
        end
        initial_introduction = initial_introduction?(status, reviewed_state)
        candidate = matcher.to_brew_record(formula, hit)
        basis_changed = emitter.range_basis_changed?(candidate)
        fixed = status&.fixed?
        walk_history = !args.no_history? && fixed
        override = overrides&.advisory_override(formula.name, hit.identifiers)
        if initial_introduction
          emit_initial_record(matcher, formula, hit, emitter, record_id, override:, &history)
          return
        end

        if basis_changed && !walk_history
          emitter.emit(candidate)
          return
        end

        reintroduction = status&.affected? && reviewed_state == :terminal
        if range_transition_requires_history?(fixed, reviewed_state, reintroduction:)
          opoo "#{record_id}: reviewed range transition needs history; leaving it unchanged"
          return
        end

        walk_history &&= basis_changed || emitter.history_required?(record_id) if args.new_history?
        emit_reviewed_record(matcher, formula, hit, emitter, record_id, walk_history:, reintroduction:, override:)
      end

      private

      sig {
        params(fixed: T.nilable(T::Boolean), reviewed_state: T.nilable(Symbol),
               reintroduction: T.nilable(T::Boolean))
          .returns(T::Boolean)
      }
      def range_transition_requires_history?(fixed, reviewed_state, reintroduction:)
        args.no_history? && ((fixed && reviewed_state == :open) || !!reintroduction)
      end

      sig {
        params(status: T.nilable(Homebrew::Vulns::Vulnerability::RangeStatus), reviewed_state: T.nilable(Symbol))
          .returns(T::Boolean)
      }
      def initial_introduction?(status, reviewed_state)
        !args.no_history? && !status.nil? && reviewed_state.nil?
      end

      sig {
        params(
          matcher:        Homebrew::Vulns::Match,
          hit:            Homebrew::Vulns::Match::Hit,
          status:         T.nilable(Homebrew::Vulns::Vulnerability::RangeStatus),
          reviewed_state: T.nilable(Symbol),
        ).returns(T::Boolean)
      }
      def prerelease_boundary?(matcher, hit, status, reviewed_state)
        !reviewed_state.nil? && !status && matcher.current_prerelease_boundary?(hit)
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hit: Homebrew::Vulns::Match::Hit, emitter: Emitter,
               record_id: String, walk_history: T.nilable(T::Boolean), reintroduction: T.nilable(T::Boolean),
               override: T.nilable(Homebrew::Vulns::AdvisoryOverrides::Entry)).void
      }
      def emit_reviewed_record(matcher, formula, hit, emitter, record_id, walk_history:, reintroduction:, override:)
        if walk_history
          emitter.record_history_walk
          fixed_boundary = matcher.first_fixed_version(formula, hit)
          if fixed_boundary.is_a?(Symbol)
            report_fixed_history_error(formula, emitter, record_id, fixed_boundary)
            return
          end
          if fixed_boundary && !emitter.fixed_boundary_valid?(record_id, fixed_boundary)
            ofail "#{record_id}: fixed #{fixed_boundary} does not follow its reviewed range"
            return
          end
        end

        first_introduced = T.let(nil, T.nilable(String))
        if reintroduction
          first_introduced = reintroduced_version(matcher, formula, hit, emitter, record_id)
          return unless first_introduced
        end

        candidate = matcher.to_brew_record(formula, hit, first_fixed: fixed_boundary, first_introduced:)
        # A metadata override does not replace the upstream constraints
        # used by the history walk. Correct its reviewed ranges and
        # provenance together instead of automatically certifying them.
        emitter.emit(candidate, revalidated: !fixed_boundary.nil? && !override&.fixed_in_overridden)
      end

      sig { params(formula: Formula, emitter: Emitter, record_id: String, fixed_boundary: Symbol).void }
      def report_fixed_history_error(formula, emitter, record_id, fixed_boundary)
        message = case fixed_boundary
        when :never_affected
          return
        when :history_unavailable
          "#{record_id}: formula history is unavailable; skipping automatic update"
        when :shared_fixed_version
          "#{record_id}: #{formula.pkg_version} also has an affected build; " \
          "skipping automatic update until a later version"
        else
          raise TypeError, "unexpected fixed-history result: #{fixed_boundary.inspect}"
        end
        emitter.record_held(formula.name, [fixed_boundary])
        opoo message
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hit: Homebrew::Vulns::Match::Hit,
               emitter: Emitter, record_id: String,
               override: T.nilable(Homebrew::Vulns::AdvisoryOverrides::Entry),
               _history: T.proc.params(id: String).returns(Homebrew::Vulns::Match::ReconciledHistory))
          .void
      }
      def emit_initial_record(matcher, formula, hit, emitter, record_id, override:, &_history)
        if override&.state
          upstream_state = matcher.aggregate_state_at(formula, hit)
          if override.state != upstream_state
            emitter.record_held(formula.name, [:upstream_override_requires_review])
            comparison = upstream_state.nil? ? "cannot be checked against" : "disagrees with"
            opoo "#{record_id}: reviewed state override #{comparison} upstream history; " \
                 "skipping automatic update. Review its ranges and provenance together."
            return
          end
        end

        history = yield record_id
        return if history.state == :never_affected

        if history.state != :range
          emitter.record_held(formula.name, history.reasons)
          reason = if history.reasons.include?(:history_unavailable)
            "formula history is unavailable"
          else
            "complete history requires review"
          end
          opoo "#{record_id}: #{reason} (#{history.reasons.join(", ")}); skipping automatic update"
          return
        end
        candidate = matcher.to_brew_record(formula, hit, history:)
        emitter.emit(candidate, revalidated:          !history.fixed.nil? && !override&.fixed_in_overridden,
                                initial_introduction: true)
      end

      sig {
        params(matcher: Homebrew::Vulns::Match, formula: Formula, hit: Homebrew::Vulns::Match::Hit,
               emitter: Emitter, record_id: String).returns(T.nilable(String))
      }
      def reintroduced_version(matcher, formula, hit, emitter, record_id)
        emitter.record_history_walk
        reintroduced = matcher.first_reintroduced_version(formula, hit)
        if reintroduced == :history_unavailable
          emitter.record_held(formula.name, [:history_unavailable])
          opoo "#{record_id}: reintroduction history is unavailable; skipping automatic update"
          return
        end
        unless reintroduced.is_a?(String)
          ofail "#{record_id}: could not find a prior non-affected version for its reviewed fixed range"
          return
        end
        unless emitter.reintroduction_boundary_valid?(record_id, reintroduced)
          ofail "#{record_id}: reintroduction #{reintroduced} does not follow its reviewed range"
          return
        end
        reintroduced
      end
    end
  end
end
