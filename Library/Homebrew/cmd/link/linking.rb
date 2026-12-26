# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Link
      private

      sig { params(keg: Keg).void }
      def link_keg(keg)
        keg_only = Formulary.keg_only?(keg.rack)
        formula = begin
          keg.to_formula
        rescue FormulaUnavailableError
          # Not all kegs may belong to current formulae
          nil
        end
        versioned_keg_only_formula = formula.present? && formula.keg_only_reason&.versioned_formula?

        if keg.linked?
          opoo "Already linked: #{keg}"
          name_and_flag = +""
          name_and_flag << "--HEAD " if args.HEAD?
          name_and_flag << "--force " if keg_only && !versioned_keg_only_formula
          name_and_flag << keg.name
          puts <<~EOS
            To relink, run:
              brew unlink #{keg.name} && brew link #{name_and_flag}
          EOS
          return
        end

        if args.dry_run?
          puts(args.overwrite? ? "Would remove:" : "Would link:")
          keg.link(overwrite: args.overwrite?, dry_run: args.dry_run?, verbose: args.verbose?)
          puts_keg_only_path_message(keg) if keg_only && !versioned_keg_only_formula
          return
        end

        if keg_only
          if HOMEBREW_PREFIX.to_s == HOMEBREW_DEFAULT_PREFIX && formula.present? &&
             formula.keg_only_reason&.by_macos?
            hints = Caveats.new(formula).keg_only_text(skip_reason: true)&.strip
            message = "Did not link #{keg.name} because it would override software provided by macOS."
            message += "\n#{hints}" if hints.present?
            opoo message
            return
          end

          if !args.force? && !versioned_keg_only_formula
            opoo "#{keg.name} is keg-only and must be linked with `--force`."
            puts_keg_only_path_message(keg)
            return
          end
        end

        Unlink.unlink_link_overwrite_formulae(formula, verbose: args.verbose?) if formula

        keg.lock do
          print "Linking #{keg}... "
          puts if args.verbose?

          begin
            n = keg.link(overwrite: args.overwrite?, dry_run: args.dry_run?, verbose: args.verbose?)
          rescue Keg::LinkError
            puts
            raise
          else
            puts "#{n} symlinks created."
          end

          if keg_only && !versioned_keg_only_formula && !Homebrew::EnvConfig.developer?
            puts_keg_only_path_message(keg)
          end
        end
      end

      sig { params(keg: Keg).void }
      def puts_keg_only_path_message(keg)
        bin = keg/"bin"
        sbin = keg/"sbin"
        return if !bin.directory? && !sbin.directory?

        opt = HOMEBREW_PREFIX/"opt/#{keg.name}"
        puts "\nTo put #{keg.name} first in your PATH, run:"
        if bin.directory?
          bin_profile = Utils::Shell.prepend_path_in_profile((opt/"bin").to_s)
          puts "  #{bin_profile}"
        end
        return unless sbin.directory?

        sbin_profile = Utils::Shell.prepend_path_in_profile((opt/"sbin").to_s)
        puts "  #{sbin_profile}"
      end
    end
  end
end
