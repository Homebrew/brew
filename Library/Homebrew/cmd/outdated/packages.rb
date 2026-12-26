# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Outdated
      private

      sig { returns(T::Array[Formula]) }
      def outdated_formulae
        formulae = select_outdated(args.named.to_resolved_formulae.presence || Formula.installed).sort
        formulae = T.cast(formulae, T::Array[Formula])
        return formulae unless args.vulnerable?

        require "vulns"
        Homebrew::Vulns.select_vulnerable(formulae, severity: args.severity)
      end

      sig { returns(T::Array[Cask::Cask]) }
      def outdated_casks
        outdated = if args.named.present?
          select_outdated(args.named.to_resolved_formulae_to_casks(only: :cask).last)
        else
          select_outdated(Cask::Caskroom.casks)
        end

        T.cast(outdated, T::Array[Cask::Cask])
      end

      sig { returns([T::Array[T.any(Formula, Cask::Cask)], T::Array[T.any(Formula, Cask::Cask)]]) }
      def outdated_formulae_casks
        formulae, casks = args.named.to_resolved_formulae_to_casks

        if formulae.blank? && casks.blank?
          formulae = Formula.installed
          casks = Cask::Caskroom.casks
        end

        [select_outdated(formulae).sort, select_outdated(casks)]
      end

      sig { params(formula: Formula).returns(T::Array[Keg]) }
      def formula_outdated_kegs(formula)
        MinimumVersion.formula_outdated_kegs(formula, minimum_version, fetch_head: args.fetch_HEAD?)
      end

      sig { params(greedy: T::Boolean, cask: Cask::Cask).returns(T::Boolean) }
      def upgrade_greedy_cask?(greedy, cask)
        return true if greedy

        @greedy_list ||= T.let(nil, T.nilable(T::Array[String]))
        @greedy_list ||= Homebrew::EnvConfig.upgrade_greedy_casks.to_s.split

        @greedy_list.include?(cask.token)
      end
    end
  end
end
