# typed: strict
# frozen_string_literal: true

require "api/env"
require "test_bot/test"

module Homebrew
  module TestBot
    class PackagesDetect < Test
      # Formulae must have GitHub homepages and stable URLs, no dependencies,
      # one executable and one library between them.
      DEFAULT_TEST_FORMULAE = %w[termbox bats-core].freeze

      sig { returns(T::Array[String]) }
      attr_reader :testing_formulae, :added_formulae, :deleted_formulae, :testing_casks, :added_casks, :deleted_casks

      sig {
        params(
          argument:  String,
          tap:       T.nilable(Tap),
          git:       String,
          dry_run:   T::Boolean,
          fail_fast: T::Boolean,
          verbose:   T::Boolean,
        ).void
      }
      def initialize(argument, tap:, git:, dry_run:, fail_fast:, verbose:)
        super(tap:, git:, dry_run:, fail_fast:, verbose:)

        @testing_casks = T.let([], T::Array[String])
        @added_casks = T.let([], T::Array[String])
        @deleted_casks = T.let([], T::Array[String])
        @argument = argument
        @added_formulae = T.let([], T::Array[String])
        @deleted_formulae = T.let([], T::Array[String])
        @formulae_to_fetch = T.let([], T::Array[String])
        @testing_formulae = T.let([], T::Array[String])
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def run!(args:)
        name = @argument
        if name == "HEAD"
          raise UsageError, "Please specify a cask or a tap with --tap." if args.only_casks? && !tap

          detect_packages!(args:)
        elsif args.only_casks?
          name = "#{@tap.name}/#{name}" if @tap && name.exclude?("/")
          @testing_casks = [name]
        else
          only = :formula if args.only_formulae?
          package = CLI::NamedArgs.new(name, parent: args, without_api: true).to_formulae_and_casks(only:).fetch(0)
          case package
          when Formula
            if package.tap&.core_tap?
              ENV["HOMEBREW_NO_INSTALL_FROM_API"] = "1"
              CoreTap.instance.ensure_installed!
            end
            @testing_formulae = [package.full_name]
            @testing_formulae |= DEFAULT_TEST_FORMULAE if args.test_default_formula?
          when Cask::Cask
            @testing_casks = [package.full_name]
          end
        end

        return unless GitHub::Actions.env_set?

        File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |f|
          f.puts "testing_casks=#{@testing_casks.join(",")}"
          f.puts "added_casks=#{@added_casks.join(",")}"
          f.puts "deleted_casks=#{@deleted_casks.join(",")}"
          f.puts "testing_formulae=#{@testing_formulae.join(",")}"
          f.puts "added_formulae=#{@added_formulae.join(",")}"
          f.puts "deleted_formulae=#{@deleted_formulae.join(",")}"
          f.puts "formulae_to_fetch=#{@formulae_to_fetch.join(",")}"
        end
      end
    end

    require_relative "packages_detect/detection"
    require_relative "packages_detect/revisions"
    require_relative "packages_detect/changes"
  end
end
