# typed: strict
# frozen_string_literal: true

module Homebrew
  module DevCmd
    class Audit
      sig { returns([T::Array[Formula], T::Array[Cask::Cask]]) }
      def audit_targets
        tap_name = args.tap
        os_arch_combinations = args.os_arch_combinations
        cask_audit_os, cask_audit_arch =
          os_arch_combinations.find { |os, _arch| os != :linux } || os_arch_combinations.fetch(0)

        Homebrew::API.with_no_api_env do # audit requires full Ruby source
          if args.changed?
            changed_packages(cask_audit_os, cask_audit_arch)
          elsif tap_name
            Tap.fetch(tap_name).then do |tap|
              [
                tap.formula_files.map { |path| Formulary.from_path(path) },
                tap.cask_files.filter_map { |path| cask_for_audit(path, cask_audit_os, cask_audit_arch) },
              ]
            end
          elsif args.installed?
            [Formula.installed, Cask::Caskroom.casks]
          elsif args.no_named?
            [Formula.all, Cask::Cask.all]
          else
            if args.named.any? { |named_arg| named_arg.end_with?(".rb") }
              # This odisabled should probably stick around indefinitely,
              # until at least we have a way to exclude error on these in the CLI parser.
              odisabled "`brew audit [path ...]`",
                        "`brew audit [name ...]`"
            end

            args.named
                .to_formulae_and_casks_with_taps
                .partition { |formula_or_cask| formula_or_cask.is_a?(Formula) }
          end
        end
      end
    end
  end
end
