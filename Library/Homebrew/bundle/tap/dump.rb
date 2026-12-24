# typed: strict
# frozen_string_literal: true

module Homebrew
  module Bundle
    class Tap
      sig { override.params(dumped_formulae: T::Array[String], dumped_casks: T::Array[String]).returns(String) }
      def self.dump(dumped_formulae: [], dumped_casks: [])
        taps.map do |tap|
          remote = if (tap_remote = tap.remote) && tap_remote != tap.default_remote
            if (api_token = ENV.fetch("HOMEBREW_GITHUB_API_TOKEN", false).presence)
              # Replace the API token in the remote URL with interpolation.
              # Keep the interpolation unevaluated until the Brewfile is evaluated.
              tap_remote = tap_remote.gsub api_token, "\#{ENV.fetch(\"HOMEBREW_GITHUB_API_TOKEN\")}"
            end
            ", \"#{tap_remote}\""
          end
          tapline = "tap \"#{tap.name}\"#{remote}"
          next "#{tapline}, trusted: true" if Homebrew::Trust.explicitly_trusted_tap?(tap)

          trusted_options = {
            formula: [:formulae, dumped_formulae],
            cask:    [:casks, dumped_casks],
            command: [:commands, []],
          }.filter_map do |type, (key, dumped_items)|
            trusted_items = Homebrew::Trust.trusted_entries(type).filter_map do |entry|
              reference, _, item = entry.rpartition("/")
              next if reference.blank? || item.blank?
              next if reference != tap.name && !tap.matches_reference?(reference)
              next if dumped_items.include?("#{tap.name}/#{item}")

              item
            end.sort.uniq
            next if trusted_items.empty?

            quoted_values = trusted_items.map(&:inspect).join(", ")
            "#{key}: [#{quoted_values}]"
          end
          next tapline if trusted_options.empty?

          "#{tapline}, trusted: { #{trusted_options.join(", ")} }"
        end.sort.uniq.join("\n")
      end

      sig { override.params(describe: T::Boolean, no_restart: T::Boolean).returns(String) }
      def self.dump_output(describe: false, no_restart: false)
        _ = describe
        _ = no_restart

        dump
      end
    end
  end
end
