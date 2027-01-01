# typed: strict
# frozen_string_literal: true

require "cask/cask_loader"
require "cask/ci/check"
require "cask/ci/zap_check"
require "cask/installer"

module Homebrew
  module TestBot
    class Casks < Test
      sig { params(names: T::Array[String], added_casks: T::Array[String], args: Homebrew::Cmd::TestBotCmd::Args).void }
      def run!(names, added_casks:, args:)
        return if names.empty?

        test_header(:Casks)
        default_tap = tap || CoreCaskTap.instance
        added_casks = added_casks.map { |name| name.include?("/") ? name : "#{default_tap}/#{name}" }
        Utils::Shell.with_env(HOMEBREW_TEST_BOT_CASKS: ("1" if CoreCaskTap.instance.installed?)) do
          CoreCaskTap.instance.clear_cache
          names.each do |name|
            name = "#{default_tap}/#{name}" if name.exclude?("/") && !default_tap.core_cask_tap?
            test_cask(name, added_casks:, args:)
          end
        ensure
          CoreCaskTap.instance.clear_cache
        end
      end

      sig { params(name: String, added_casks: T::Array[String], args: Homebrew::Cmd::TestBotCmd::Args).void }
      def test_cask(name, added_casks:, args:)
        cask = load_test_cask(name)
        return unless cask

        fetched = fetch(:cask, name, args:)
        new_cask = added_casks.intersect?(["#{cask.tap}/#{cask.token}", name])
        test(*audit_command(:cask, name, args:, new_package: new_cask), report_analytics: true)
        return if args.skip_install? || !fetched.passed?

        path = cask.sourcefile_path || raise("No tap file for #{cask.full_name}")
        installer = Cask::Installer.new(cask, verbose: args.verbose?)
        dependencies = prepare_cask_test(cask, installer, args)
        return unless dependencies

        snapshot = cask_snapshot(args)
        already_installed = cask.installed?
        install_args = ["brew", "install", "--cask", cask.full_name]
        install_args << "--verbose" if args.verbose?
        begin
          if already_installed && !@dry_run
            test(*install_args) { raise Cask::CaskError, "#{cask} is already installed." }
            return
          end
          installed = test(*install_args,
                           env:              { "HOMEBREW_NO_ASK" => "1", "HOMEBREW_NO_INSTALL_CLEANUP" => "1" },
                           report_analytics: true).passed?
          check_uninstall = installed && snapshot
          if check_uninstall
            test("Check zap stanza", cask.full_name, ignore_failures: true) { Cask::CI::ZapCheck.run(path.to_s) }
          end
        ensure
          uninstall_test_cask(cask, already_installed:, installed:)
          installed_dependencies = dependencies.select(&:installed?).map(&:full_name).reverse
          test "brew", "uninstall", "--cask", *installed_dependencies if installed_dependencies.present?
          check_cask_uninstall(cask, path, check_uninstall) if check_uninstall
        end
      end

      private

      sig { params(cask: Cask::Cask, already_installed: T::Boolean, installed: T.nilable(T::Boolean)).void }
      def uninstall_test_cask(cask, already_installed:, installed:)
        return if already_installed || (!installed && !cask.installed?) || cask.manual_installer?

        test "brew", "uninstall", "--cask", cask.full_name
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).returns(T.nilable(Cask::CI::Check::Snapshot)) }
      def cask_snapshot(args)
        return if !cleanup?(args) || !Utils::Bottles.tag.macos?

        @dry_run ? {} : Cask::CI::Check.all
      end

      sig { params(cask: Cask::Cask, path: Pathname, snapshot: Cask::CI::Check::Snapshot).void }
      def check_cask_uninstall(cask, path, snapshot)
        test("Check uninstall", cask.full_name) do
          errors = Cask::CI::Check.errors(snapshot, Cask::CI::Check.all, cask:)
          errors.each { |error| puts GitHub::Actions::Annotation.new(:error, error, file: path.to_s) }
          raise Cask::CaskError, errors.join("\n") if errors.any?
        end
      end

      sig { params(name: String).returns(T.nilable(Cask::Cask)) }
      def load_test_cask(name)
        begin
          cask = Cask::CaskLoader.load(name)
        rescue => e
          # Even a dry run needs the cask definition to plan its steps.
          test("Load cask", name, dry_run: false) { raise e }
          return
        end

        if cask.disabled? || !cask.meets_platform_requirements?(Utils::Bottles.tag)
          info_header "Skipping #{name} (disabled or unsupported on #{Utils::Bottles.tag})"
          return
        end
        if cask.sourcefile_path&.extname == ".jsonc"
          style = test("brew", "style", "--cask", name, report_analytics: true)
          return unless style.passed?
        end

        cask
      end

      sig {
        params(cask: Cask::Cask, installer: Cask::Installer, args: Homebrew::Cmd::TestBotCmd::Args)
          .returns(T.nilable(T::Array[Cask::Cask]))
      }
      def prepare_cask_test(cask, installer, args)
        if cleanup?(args)
          conflicts = T.let(nil, T.nilable(T::Array[String]))
          test("Resolve conflicts", cask.full_name, dry_run: false) { conflicts = installer.installed_conflicts }
          return unless conflicts

          test "brew", "uninstall", "--cask", *conflicts if conflicts.present?
          test "brew", "uninstall", "--cask", "--force", "--zap", cask.full_name
        end

        dependencies = T.let([], T::Array[Cask::Cask])
        resolved = test("Resolve dependencies", cask.full_name) do
          dependencies = installer.missing_cask_and_formula_dependencies.grep(Cask::Cask)
        end
        dependencies if resolved.passed?
      end
    end
  end
end
