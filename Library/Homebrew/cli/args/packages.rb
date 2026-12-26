# typed: strict
# frozen_string_literal: true

module Homebrew
  module CLI
    class Args
      sig { returns(T::Boolean) }
      def cask_require_sha?
        !!(@table[:require_sha?] == true && (@table[:force?] != true || @env_options.exclude?("require_sha")))
      end

      sig { returns(T::Array[String]) }
      def build_from_source_formulae
        if @table[:build_from_source?] || @table[:HEAD?] || @table[:build_bottle?]
          named.to_formulae.map(&:full_name)
        else
          []
        end
      end

      sig { returns(T::Array[String]) }
      def include_test_formulae
        if @table[:include_test?]
          named.to_formulae.map(&:full_name)
        else
          []
        end
      end

      sig { returns(T.nilable(Symbol)) }
      def only_formula_or_cask
        if @table[:formula?] && !@table[:cask?]
          :formula
        elsif @table[:cask?] && !@table[:formula?]
          :cask
        end
      end

      sig { params(allow_all: T::Boolean).returns(T::Array[[Symbol, Symbol]]) }
      def os_arch_combinations(allow_all: true)
        # `--all-platforms` is equivalent to `--os=all --arch=all`.
        all_platforms = @table[:all_platforms?]

        os_sym = all_platforms ? :all : @table[:os]&.to_sym
        oses = if os_sym.nil?
          [SimulateSystem.current_os]
        elsif os_sym == :all && allow_all
          OnSystem::ALL_OS_OPTIONS
        elsif os_sym == :macos || OnSystem::ALL_OS_OPTIONS.include?(os_sym)
          [os_sym]
        else
          os_choices = OnSystem::BASE_OS_OPTIONS.dup
          os_choices << :all if allow_all
          raise UsageError, "`--os` does not accept #{os_sym.to_s.inspect}.\n" \
                            "Use #{os_choices.join(", ")} or one of the following macOS versions.\n  " \
                            "#{MacOSVersion::SYMBOLS.keys.join(", ")}"
        end

        arch_sym = all_platforms ? :all : @table[:arch]&.to_sym
        arches = if arch_sym.nil?
          [SimulateSystem.current_arch]
        elsif arch_sym == :all && allow_all
          OnSystem::ARCH_OPTIONS
        elsif OnSystem::ARCH_OPTIONS.include?(arch_sym)
          [arch_sym]
        else
          arch_choices = OnSystem::ARCH_OPTIONS.sort
          arch_choices << :all if allow_all
          raise UsageError, "`--arch` does not accept #{arch_sym.to_s.inspect}.\n" \
                            "Use #{Utils::Text.to_sentence(arch_choices, conjunction: "or")}."
        end

        oses.product(arches)
      end
    end
  end
end
