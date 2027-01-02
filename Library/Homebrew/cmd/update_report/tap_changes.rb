# typed: strict
# frozen_string_literal: true

module Homebrew
  module Cmd
    class UpdateReport
      sig { params(hub: ReporterHub).returns(T::Array[String]) }
      def updated_taps(hub)
        updated_taps = []
        Tap.installed.each do |tap|
          next if !tap.git? || tap.git_repository.origin_url.nil?
          next if core_tap_using_api?(tap)

          begin
            reporter = Reporter.new(tap)
          rescue Reporter::ReporterRevisionUnsetError => e
            if Homebrew::EnvConfig.developer?
              require "utils/backtrace"
              onoe [e.message, Utils::Backtrace.clean(e)].join("\n")
            end
            next
          end
          next unless reporter.updated?

          updated_taps << tap.name
          hub.add(reporter, auto_update: args.auto_update?)
        end

        # If we're installing from the API: we cannot use Git to check for #
        # differences in packages so instead use {formula,cask}_names.txt to do so.
        # The first time this runs: we won't yet have a base state
        # ({formula,cask}_names.before.txt) to compare against so we don't output a
        # anything and just copy the files for next time.
        unless Homebrew::EnvConfig.no_install_from_api?
          api_cache = Homebrew::API::HOMEBREW_CACHE_API
          core_tap = CoreTap.instance
          cask_tap = CoreCaskTap.instance
          [
            [:formula, core_tap, core_tap.formula_dir],
            [:cask,    cask_tap, cask_tap.cask_dir],
          ].each do |type, tap, dir|
            names_txt = api_cache/"#{type}_names.txt"
            next unless names_txt.exist?

            names_before_txt = api_cache/"#{type}_names.before.txt"
            if names_before_txt.exist?
              reporter = Reporter.new(
                tap,
                api_names_txt:        names_txt,
                api_names_before_txt: names_before_txt,
                api_dir_prefix:       dir,
              )
              if reporter.updated?
                updated_taps << tap.name
                hub.add(reporter, auto_update: args.auto_update?)
              end
            else
              FileUtils.cp names_txt, names_before_txt
            end
          end
        end

        updated_taps
      end

      sig { void }
      def initial_messages
        %w[HOMEBREW_ADDITIONAL_GOOGLE_ANALYTICS_ID HOMEBREW_NO_GOOGLE_ANALYTICS].each do |variable|
          next if ENV[variable].blank?

          opoo "#{variable} has no effect and can be unset."
          puts "All Homebrew Google Analytics code and data was destroyed."
        end

        return if args.quiet?

        analytics_message
        donation_message
        install_from_api_message
      end

      private

      sig { params(tap: Tap).returns(T::Boolean) }
      def core_tap_using_api?(tap)
        (tap.core_tap? || tap.core_cask_tap?) && !Homebrew::EnvConfig.no_install_from_api?
      end
    end
  end
end
