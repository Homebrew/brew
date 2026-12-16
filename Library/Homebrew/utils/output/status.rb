# typed: strict
# frozen_string_literal: true

module Utils
  module Output
    module Mixin
      # Keep status labels, colours and emoji in sync with
      # `pretty_installed` in Library/Homebrew/utils.sh.
      sig { params(string: String).returns(String) }
      def pretty_installed(string)
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.success("#{Tty.bold}#{string} (installed)#{Tty.reset}")
        else
          "#{Tty.bold}#{string} #{Formatter.success("✔")}#{Tty.reset}"
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_upgradable(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          "#{weight}#{string} (upgradable)#{Tty.reset}"
        else
          "#{weight}#{string} #{Formatter.success("↑")}#{Tty.reset}"
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_deprecated(string)
        if $stdout.tty?
          "#{string} #{Formatter.warning("(deprecated)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_disabled(string)
        if $stdout.tty?
          "#{string} #{Formatter.error("(disabled)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_incompatible(string)
        if $stdout.tty?
          "#{string} #{Formatter.error("(incompatible)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_removed(string)
        if $stdout.tty?
          "#{string} #{Formatter.warning("(removed from tap)")}"
        else
          string
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_cannot_install(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.error("#{weight}#{string} (can't be installed)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.error("⊘")}#{Tty.reset}"
        end
      end

      # Keep status labels, colours and emoji in sync with
      # `pretty_uninstalled` in Library/Homebrew/utils.sh.
      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_uninstalled(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.error("#{weight}#{string} (uninstalled)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.error("✘")}#{Tty.reset}"
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_unmarked(string, bold: true)
        if bold && $stdout.tty?
          "#{Tty.bold}#{string}#{Tty.reset}"
        else
          string
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_warning(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.warning("#{weight}#{string} (warning)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.warning("⚠")}#{Tty.reset}"
        end
      end
    end
  end
end
