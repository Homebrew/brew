# typed: strict
# frozen_string_literal: true

module Homebrew
  module TestBot
    class Formulae < TestFormulae
      sig { params(testing_formulae: T::Array[String]).void }
      attr_writer :testing_formulae

      sig { params(added_formulae: T::Array[String]).void }
      attr_writer :added_formulae

      sig { params(deleted_formulae: T::Array[String]).void }
      attr_writer :deleted_formulae

      sig {
        params(
          tap:          T.nilable(Tap),
          git:          String,
          dry_run:      T::Boolean,
          fail_fast:    T::Boolean,
          verbose:      T::Boolean,
          output_paths: T::Hash[Symbol, Pathname],
        ).void
      }
      def initialize(tap:, git:, dry_run:, fail_fast:, verbose:, output_paths:)
        super(tap:, git:, dry_run:, fail_fast:, verbose:)

        @built_formulae = T.let([], T::Array[String])
        @bottle_checksums = T.let({}, T::Hash[Pathname, String])
        @bottle_output_path = T.let(output_paths.fetch(:bottle), Pathname)
        @linkage_output_path = T.let(output_paths.fetch(:linkage), Pathname)
        @skipped_or_failed_formulae_output_path = T.let(output_paths.fetch(:skipped_or_failed_formulae), Pathname)
        @testing_formulae = T.let([], T::Array[String])
        @added_formulae = T.let([], T::Array[String])
        @deleted_formulae = T.let([], T::Array[String])
        @testing_formulae_count = T.let(0, Integer)
        @tested_formulae_count = T.let(0, Integer)
        @unchanged_dependencies = T.let([], T::Array[String])
        @unchanged_build_dependencies = T.let([], T::Array[String])
        @bottle_filename = T.let(nil, T.nilable(Pathname))
        @bottle_json_filename = T.let(nil, T.nilable(Pathname))
        @previous_dependency_formulae = T.let({}, T::Hash[[Pathname, Symbol], Formula])
      end

      sig { params(args: Homebrew::Cmd::TestBotCmd::Args).void }
      def run!(args:)
        test_header(:Formulae)

        verify_local_bottles

        with_env(HOMEBREW_DISABLE_LOAD_FORMULA: "1") do
          # Portable Ruby bottles are handled differently.
          next if testing_portable_ruby?

          download_artifacts_from_previous_run!("bottles{,_#{previous_run_artifact_specifier}*}",
                                                dry_run: args.dry_run?)
        end
        @bottle_checksums.merge!(
          bottle_glob("*", artifact_cache, ".{json,tar.gz}", bottle_tag: "*").to_h do |bottle_file|
            [bottle_file.realpath, bottle_file.sha256]
          end,
        )

        # #run! modifies `@testing_formulae`, so we need to track this separately.
        @testing_formulae_count = @testing_formulae.count
        perform_bash_cleanup = @testing_formulae.include?("bash")
        @tested_formulae_count = 0

        sorted_formulae.each do |f|
          verify_local_bottles
          if testing_portable_ruby?
            portable_formula!(f, args:)
          else
            cleanup_package_manager_caches
            formula!(f, args:)
          end
          puts
          next if @testing_formulae_count < 3

          progress_text = +"Test progress: "
          progress_text += "#{@tested_formulae_count} formula(e) tested, "
          remaining = @testing_formulae_count - @tested_formulae_count
          progress_text += "#{remaining} remaining"
          info_header progress_text
        end

        @deleted_formulae.each do |f|
          deleted_formula!(f)
          verify_local_bottles
          puts
        end

        return unless GitHub::Actions.env_set?

        # Remove `bash` after it is tested, since leaving a broken `bash`
        # installation in the environment can cause issues with subsequent
        # GitHub Actions steps.
        test "brew", "uninstall", "--formula", "--force", "bash" if perform_bash_cleanup

        File.open(ENV.fetch("GITHUB_OUTPUT"), "a") do |f|
          f.puts "skipped_or_failed_formulae=#{@skipped_or_failed_formulae.join(",")}"
        end

        @skipped_or_failed_formulae_output_path.write(@skipped_or_failed_formulae.join(","))
      ensure
        verify_local_bottles
        FileUtils.rm_rf artifact_cache
      end

      private

      sig { params(formula_name: String).void }
      def deleted_formula!(formula_name)
        test_header(:Formulae, method: "deleted_formula!(#{formula_name})")

        test "brew", "uses",
             "--formula",
             "--include-build",
             "--include-optional",
             "--include-test",
             formula_name
      end
    end

    require_relative "formulae/dependencies"
    require_relative "formulae/annotations"
    require_relative "formulae/bottles"
    require_relative "formulae/reinstall"
    require_relative "formulae/impact"
    require_relative "formulae/livecheck"
    require_relative "formulae/test"
    require_relative "formulae/linkage"
    require_relative "formulae/portable"
  end
end
