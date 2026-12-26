# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class List
      sig { override.void }
      def run
        args = self.args
        if args.json?
          raise UsageError, "`brew list --json` requires `--versions`." unless args.versions?
          raise UsageError, "`brew list --versions --json` does not support named arguments." unless args.no_named?

          raise UsageError, "`brew list --versions --json` is only supported by the fast Bash path with `jq`."
        end

        one_per_line = args.public_send(:"1?")
        installed_as_dependency = args.no_installed_on_request?
        filter_flags = {
          "`--installed-on-request`"    => args.installed_on_request?,
          "`--no-installed-on-request`" => installed_as_dependency,
          "`--poured-from-bottle`"      => args.poured_from_bottle?,
          "`--built-from-source`"       => args.built_from_source?,
        }.select { |_, enabled| enabled }.keys

        include_casks = args.cask? || (!args.formula? && args.no_named?)
        if args.full_name? && filter_flags.empty?
          full_formula_names = if args.cask?
            []
          elsif args.no_named?
            Formula.racks.map do |rack|
              name = rack.basename.to_s
              tap = begin
                Keg.from_rack(rack)&.tab&.tap
              rescue JSON::ParserError, SystemCallError, Tap::InvalidNameError
                opoo "Could not identify the tap for #{name} from its installation receipt."
                nil
              end
              next name if tap.nil? || tap.core_tap?

              "#{tap}/#{name}"
            end
          else
            args.named.to_resolved_formulae.map(&:full_name)
          end
          print_full_names(full_formula_names, one_per_line:)
          if include_casks
            casks = args.no_named? ? Cask::Caskroom.casks : args.named.to_resolved_casks
            print_full_names(casks.map(&:full_name), one_per_line:)
          end
        elsif args.pinned?
          list_pinned
        elsif args.versions? || args.multiple?
          filtered_list unless args.cask?
          list_casks if include_casks && !args.multiple?
        elsif filter_flags.any?
          raise UsageError, "Cannot use #{filter_flags.join(", ")} with formula arguments." unless args.no_named?

          formulae = if args.t?
            Formula.installed.sort_by { |formula| formula.rack.mtime }.reverse!
          elsif args.full_name?
            Formula.installed.sort { |a, b| Cask::List::TAP_AND_NAME_COMPARISON.call(a.full_name, b.full_name) }
          else
            Formula.installed.sort
          end
          formulae.reverse! if args.r?
          formulae.each do |formula|
            tab = Tab.for_formula(formula)

            statuses = []
            statuses << "installed on request" if args.installed_on_request? && tab.installed_on_request
            statuses << "installed as dependency" if installed_as_dependency && !tab.installed_on_request
            statuses << "poured from bottle" if args.poured_from_bottle? && tab.poured_from_bottle
            statuses << "built from source" if args.built_from_source? && !tab.poured_from_bottle
            next if statuses.empty?

            name = args.full_name? ? formula.full_name : formula.name
            if filter_flags.count > 1
              puts "#{name}: #{statuses.join(", ")}"
            else
              puts name
            end
          end
        elsif args.no_named?
          ENV["CLICOLOR"] = nil

          ls_args = []
          ls_args << "-1" if one_per_line
          ls_args << "-l" if args.l?
          ls_args << "-r" if args.r?
          ls_args << "-t" if args.t?

          show_headings = $stdout.tty? && !args.formula? && !args.cask?
          if !args.cask? && HOMEBREW_CELLAR.exist? && HOMEBREW_CELLAR.children.any?
            ohai "Formulae" if show_headings
            system_command! "ls", args: [*ls_args, HOMEBREW_CELLAR], print_stdout: true
            puts if show_headings
          end
          unless args.formula?
            if Cask::Caskroom.any_casks_installed?
              ohai "Casks" if show_headings
              system_command! "ls", args: [*ls_args, Cask::Caskroom.path], print_stdout: true
            end
            warn_about_broken_caskroom_symlinks
          end
        else
          kegs, casks = args.named.to_kegs_to_casks

          if args.verbose? || !$stdout.tty?
            find_args = %w[-not -type d -not -name .DS_Store -print]
            system_command! "find", args: kegs.map(&:to_s) + find_args, print_stdout: true if kegs.present?
            casks.each { |cask| raise Cask::CaskNotInstalledError, cask unless cask.installed? }
            system_command! "find", args: casks.map(&:caskroom_path) + find_args, print_stdout: true if casks.present?
          else
            kegs.each { |keg| PrettyListing.new keg }
            Cask::List.list_casks(*casks, one: one_per_line) if casks.present?
          end
        end
      end
    end
  end
end
