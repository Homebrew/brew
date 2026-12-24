# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class Bundle
      class CleanupSubcommand
        sig {
          params(global: T::Boolean, file: T.nilable(String), force: T::Boolean, zap: T::Boolean,
                 dsl: T.nilable(Homebrew::Bundle::Dsl), formulae: T::Boolean, casks: T::Boolean, taps: T::Boolean,
                 ask: T::Boolean, extension_types: Homebrew::Bundle::ExtensionTypes).void
        }
        def self.cleanup(global: false, file: nil, force: false, zap: false, dsl: nil,
                         formulae: true, casks: true, taps: true, ask: false, extension_types: {})
          read_dsl_from_brewfile!(global:, file:, dsl:)

          cleanup_formulae = formulae
          cleanup_casks = casks
          cleanup_taps = taps
          extension_types = Homebrew::Bundle.extensions.select(&:cleanup_supported?).to_h do |extension|
            [extension.type, true]
          end.merge(extension_types)
          casks = casks ? casks_to_uninstall(global:, file:) : []
          formulae = formulae ? formulae_to_uninstall(global:, file:) : []
          taps = taps ? taps_to_untap(global:, file:) : []
          dsl = @dsl
          raise ArgumentError, "dsl is unset!" unless dsl

          cleanup_extensions = Homebrew::Bundle.extensions.select(&:cleanup_supported?).filter_map do |extension|
            next unless extension_types.fetch(extension.type, false)

            [extension, extension.cleanup_items(dsl.entries)]
          end
          if force
            Homebrew::Trust.replace!(Homebrew::Bundle::Trust.entries(dsl.entries))

            # Protect Brewfile formulae from autoremove during uninstall and cleanup.
            Homebrew::Bundle.mark_as_installed_on_request!(dsl.entries)

            if casks.any?
              args = if zap
                ["--zap"]
              else
                []
              end
              if Kernel.system HOMEBREW_BREW_FILE, "uninstall", "--cask", *args, "--force", *casks
                cask_count = Utils.pluralize("cask", casks.size, include_count: true)
                puts "Uninstalled #{cask_count}"
              else
                ofail "Failed to uninstall casks. Some may have been removed."
              end
            end

            if formulae.any?
              if Kernel.system HOMEBREW_BREW_FILE, "uninstall", "--formula", "--force", *formulae
                formula_count = Utils.pluralize("formula", formulae.size, include_count: true)
                puts "Uninstalled #{formula_count}"
              else
                ofail "Failed to uninstall formulae. Some may have been removed."
              end
            end

            if taps.any? && !Kernel.system(HOMEBREW_BREW_FILE, "untap", *taps)
              ofail "Failed to untap. Some taps may have been removed."
            end

            cleanup_extensions.each do |extension, items|
              next if items.empty?

              extension.cleanup!(items)
            end

            cleanup = system_output_no_stderr(HOMEBREW_BREW_FILE, "cleanup")
            puts cleanup unless cleanup.empty?
          else
            would_uninstall = false

            if casks.any?
              puts "Would uninstall casks:"
              puts Formatter.columns casks
              would_uninstall = true
            end

            if formulae.any?
              puts "Would uninstall formulae:"
              puts Formatter.columns formulae
              would_uninstall = true
            end

            if taps.any?
              puts "Would untap:"
              puts Formatter.columns taps
              would_uninstall = true
            end

            cleanup_extensions.each do |extension, items|
              next if items.empty?

              puts "Would uninstall #{extension.cleanup_heading}:"
              puts Formatter.columns items.map { |item| extension.cleanup_item_name(item) }
              would_uninstall = true
            end

            would_cleanup = Cleanup.printed_dry_run_output?(Cleanup.dry_run_output(quiet: true))
            return if !would_uninstall && !would_cleanup

            untrusted, trusted = Homebrew::Trust.replacement_changes(Homebrew::Bundle::Trust.entries(dsl.entries))
            { "untrust" => untrusted, "trust" => trusted }.each do |action, entries|
              entries.group_by(&:first).each do |type, typed_entries|
                puts "Would #{action} #{Utils.pluralize(type.to_s, 2)}:"
                puts Formatter.columns typed_entries.map(&:last)
              end
            end

            # `Ask.confirm?` only prints a prompt on a TTY; when it does, don't
            # also tell the user to rerun with `--force`.
            if ask && Homebrew::Ask.confirm?(action: "cleanup")
              cleanup(global:, file:, force: true, zap:, dsl:, formulae: cleanup_formulae, casks: cleanup_casks,
                      taps: cleanup_taps, extension_types:)
              return
            end

            puts "Run `brew bundle cleanup --force` with the same options to make these changes."
            exit 1 if would_uninstall
          end
        end
      end
    end
  end
end
