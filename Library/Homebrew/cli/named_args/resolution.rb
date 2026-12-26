# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class NamedArgs
      sig { params(uniq: T::Boolean).returns(T::Array[Formula]) }
      def to_resolved_formulae(uniq: true)
        unless @to_resolved_formulae
          formulae = to_formulae_and_casks(only: :formula, method: :resolve, uniq:).freeze
          @to_resolved_formulae = T.let(formulae, T.nilable(T::Array[T.any(Formula, Keg, Cask::Cask)]))
        end
        T.cast(@to_resolved_formulae, T::Array[Formula])
      end

      sig { returns(T::Array[Cask::Cask]) }
      def to_resolved_casks
        T.cast(to_formulae_and_casks(only: :cask, method: :resolve), T::Array[Cask::Cask])
      end

      # Keep failed lookups so commands can finish working on the packages that did resolve.
      sig {
        returns([T::Array[Formula], T::Array[Cask::Cask],
                 T::Array[T.any(FormulaOrCaskUnavailableError, NoSuchKegError)]])
      }
      def to_resolved_packages
        formulae = T.let([], T::Array[Formula])
        casks = T.let([], T::Array[Cask::Cask])
        unavailable_errors = T.let([], T::Array[T.any(FormulaOrCaskUnavailableError, NoSuchKegError)])
        to_formulae_and_casks_and_unavailable(method: :resolve).each do |item|
          case item
          when FormulaOrCaskUnavailableError, NoSuchKegError
            unavailable_errors << item
          when Formula
            formulae << item
          when Cask::Cask
            casks << item
          end
        end

        [formulae, casks, unavailable_errors]
      end
    end
  end
end
