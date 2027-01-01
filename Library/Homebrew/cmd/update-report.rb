# typed: strict
# frozen_string_literal: true

require "system_command"
require "utils/output"

require "utils/text"

require "abstract_command"
require "migrator"
require "formulary"
require "cask/cask_loader"
require "cask/caskroom"
require "cask/migrator"
require "descriptions"
require "cleanup"
require "description_cache_store"
require "settings"
require "reinstall"
require "version"

module Homebrew
  module Cmd
    class UpdateReport < AbstractCommand
      cmd_args do
        description <<~EOS
          The Ruby implementation of `brew update`. Never called manually.
        EOS
        switch "--auto-update", "--preinstall",
               description: "Run in 'auto-update' mode (faster, less output)."
        switch "-f", "--force",
               description: "Treat installed and updated formulae as if they are from " \
                            "the same taps and migrate them anyway."

        hide_from_man_page!
      end

      sig { override.void }
      def run
        return output_update_report if $stdout.tty?

        Utils::Output.redirect_stdout($stderr) do
          output_update_report
        end
      end

      sig { void }
      def migrate_cellar_formulae_to_json
        require "formulary/installed_json"

        HOMEBREW_CELLAR.glob("*/*/.brew/*.rb").each do |source|
          Formulary::InstalledJSON.migrate(source)
        rescue OperationInProgressError
          next
        rescue => e
          opoo "Failed to migrate #{source} to JSON metadata: #{e}"
        end
      end

      sig { void }
      def migrate_caskroom_caskfiles_to_json
        return unless Cask::Caskroom.path.directory?

        Cask::Caskroom.path.glob("*/.metadata/*/*/Casks/*.{json,rb}").each do |caskfile|
          next if caskfile.dirname.dirname.dirname.extname == ".upgrading"
          # Other caskfiles fail to load as installed metadata, and the rollback after
          # failing through a renamed cask's old token symlink deletes the current file.
          next if caskfile != Cask::Caskroom.cask_installed_caskfile(Cask::CaskLoader.token_from_path(caskfile))

          Cask::Caskroom.migrate_caskfile_to_json(caskfile)
        rescue => e
          opoo "Failed to migrate #{caskfile} to JSON metadata: #{e}"
        end
      end

      sig { void }
      def donation_message
        return if Settings.read("donationmessage") == "true"

        ohai "Homebrew is run entirely by unpaid volunteers. Please consider donating:"
        puts "  #{Formatter.url("https://github.com/Homebrew/brew#-donations")}\n\n"

        # Consider the message possibly missed if not a TTY.
        Settings.write "donationmessage", true if $stdout.tty?
      end

      # `update.sh` updates the upstream branch and then checks out the original
      # branch again, e.g. for developers, which leaves that branch unchanged.
      sig { params(name: String, repository: GitRepository, updated_revision: String).void }
      def warn_if_branch_not_updated(name, repository, updated_revision)
        return if updated_revision == repository.head_ref

        opoo "#{name} is on branch '#{repository.branch_name}'"
      end

      private

      sig { void }
      def auto_update_header
        return if @auto_update_header

        ohai "Auto-updated Homebrew." if args.auto_update?
        @auto_update_header = T.let(true, T.nilable(T::Boolean))
      end

      sig { returns(String) }
      def no_changes_message
        "No changes to formulae or casks."
      end

      sig { params(revision: String).returns(String) }
      def shorten_revision(revision)
        Utils.popen_read("git", "-C", HOMEBREW_REPOSITORY, "rev-parse", "--short", revision).chomp
      end

      sig { void }
      def analytics_message
        return if Utils::Analytics.messages_displayed?
        return if Utils::Analytics.no_message_output?

        if Utils::Analytics.disabled? && !Utils::Analytics.influx_message_displayed?
          ohai "Analytics have moved to Homebrew's InfluxDB instance in the EU."
          puts <<~EOS
            Homebrew collects less data than before and has deleted all Google Analytics data.
              #{Formatter.url("https://docs.brew.sh/Analytics")}#{Tty.reset}
            To help Homebrew's volunteer maintainers, consider re-enabling analytics:
              brew analytics on
          EOS
        elsif !Utils::Analytics.disabled?
          ENV["HOMEBREW_NO_ANALYTICS_THIS_RUN"] = "1"
          # Use the shell's audible bell.
          print "\a"

          # Use an extra newline and bold to avoid this being missed.
          ohai "Homebrew collects anonymous analytics."
          puts <<~EOS
            #{Tty.bold}Learn what Homebrew collects and how to opt out:
              #{Formatter.url("https://docs.brew.sh/Analytics")}#{Tty.reset}
            No analytics have been recorded yet (nor will be during this `brew` run).

          EOS
        end

        # Consider the messages possibly missed if not a TTY.
        Utils::Analytics.messages_displayed! if $stdout.tty?
      end

      sig { void }
      def install_from_api_message
        return if Settings.read("installfromapimessage") == "true"

        no_install_from_api_set = Homebrew::EnvConfig.no_install_from_api? &&
                                  !Homebrew::EnvConfig.automatically_set_no_install_from_api?
        return unless no_install_from_api_set

        ohai "You have `$HOMEBREW_NO_INSTALL_FROM_API` set"
        puts "Homebrew >=4.1.0 is dramatically faster and less error-prone when installing"
        puts "from the JSON API. Please consider unsetting `$HOMEBREW_NO_INSTALL_FROM_API`."
        puts "This message will only be printed once."
        puts "\n\n"

        # Consider the message possibly missed if not a TTY.
        Settings.write "installfromapimessage", true if $stdout.tty?
      end
    end

    require_relative "update_report/redirects"
    require_relative "update_report/report"
    require_relative "update_report/tap_changes"
    require_relative "update_report/taps"
  end
end

require "cmd/update_report/reporter"
require "cmd/update_report/reporter_hub"
