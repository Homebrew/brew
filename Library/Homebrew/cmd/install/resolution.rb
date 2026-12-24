# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class InstallCmd
      sig { override.void }
      def run
        args = self.args
        named = args.named
        dry_run = args.dry_run?
        ask = !args.no_ask? && !dry_run

        if args.env.present?
          # Can't use `replacement: false` because `install_args` are used by
          # `build.rb`. Instead, `hide_from_man_page` and don't do anything with
          # this argument here.
          # This odisabled should stick around indefinitely.
          odisabled "`brew install --env`", "`env :std` in specific formula files"
        end

        unless dry_run
          named.each { |name| Tap.with_formula_name(name)&.first&.ensure_installed! }
          Homebrew::Trust.trust_fully_qualified_items!(named, type: args.only_formula_or_cask, ask:)
        end

        if args.ignore_dependencies?
          opoo <<~EOS
            #{Tty.bold}`--ignore-dependencies` is an unsupported Homebrew developer option.#{Tty.reset}
            Adjust your PATH to put any preferred versions of applications earlier in the
            PATH rather than using this unsupported option.

          EOS
        end

        packages_by_type = named.to_formulae_and_casks(method: :bottle, warn: false).partition do
          it.is_a?(Formula)
        end
        formulae, casks = T.cast(packages_by_type, [T::Array[Formula], T::Array[Cask::Cask]])
        install_packages(formulae, casks, ask:)
      rescue Homebrew::UntrustedTapError => e
        raise unless dry_run

        Homebrew::Trust.print_incomplete_plan(named)
        ofail e.message
      rescue FormulaUnreadableError, FormulaClassUnavailableError,
             TapFormulaUnreadableError, TapFormulaClassUnavailableError => e
        require "utils/backtrace"

        # Need to rescue before `FormulaUnavailableError` (superclass of this)
        # is handled, as searching for a formula doesn't make sense here (the
        # formula was found, but there's a problem with its implementation).
        $stderr.puts Utils::Backtrace.clean(e) if Homebrew::EnvConfig.developer?
        ofail e.message
      rescue FormulaOrCaskUnavailableError, Cask::CaskUnavailableError => e
        Homebrew.failed = true

        # formula name or cask token
        name = case e
        when FormulaOrCaskUnavailableError then e.name
        when Cask::CaskUnavailableError then e.token
        else T.absurd(e)
        end

        report_missing_package(name, e)
      end

      # Explain a missing package and suggest matching names where applicable.
      sig { params(name: String, error: Exception).void }
      def report_missing_package(name, error)
        if name == "updog"
          ofail "What's updog?"
          return
        end

        opoo error

        require "missing_formula"
        reason = MissingFormula.reason(name, silent: true)
        if !args.cask? && reason
          $stderr.puts reason
          return
        end

        # We don't seem to get good search results when the tap is specified
        # so we might as well return early.
        return if name.include?("/")

        require "deprecate_disable"
        require "search"

        package_types = []
        package_types << "formulae" unless args.cask?
        package_types << "casks" unless args.formula?

        ohai "Searching for similarly named #{package_types.join(" and ")}..."

        # Don't treat formula/cask name as a regex
        string_or_regex = name
        all_formulae, all_casks = Search.search_names(string_or_regex, args, loadable_only: true)

        if all_formulae.any?
          print_similar_names("Formulae", all_formulae, "brew install") { |name| Formulary.factory(name) }
        end
        puts if all_formulae.any? && all_casks.any?
        if all_casks.any?
          print_similar_names("Casks", all_casks, "brew install --cask") { |name| Cask::CaskLoader.load(name) }
        end
        return if all_formulae.any? || all_casks.any?

        odie "No #{package_types.join(" or ")} found for #{name}."
      end

      sig {
        params(title: String, names: T::Array[String], install_command: String,
               _block: T.proc.params(name: String).returns(T.any(Formula, Cask::Cask))).void
      }
      def print_similar_names(title, names, install_command, &_block)
        # Core packages take precedence over ones in taps.
        core_names, tap_names = names.partition { |name| name.exclude?("/") }
        names = core_names + tap_names
        ohai title, Formatter.columns(names)
        # The names are styled for a terminal and may carry a status label.
        first_name = Tty.strip_ansi(names.first.to_s).split.first.to_s
        package = yield(first_name)
        # A package that is installed, deprecated, disabled or unable to run here is listed but not suggested.
        return if package.any_version_installed?(from_tap: true) || package.incompatible?
        return if DeprecateDisable.type(package)

        puts <<~EOS

          To install #{first_name}, run:
            #{install_command} #{first_name}
        EOS
      end
    end
  end
end
