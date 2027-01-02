# typed: strict
# frozen_string_literal: true

require "simulate_system"
require "system_command"
require "utils/output"
require "digest"

module Homebrew
  # Declarative install steps that can be serialised through the JSON APIs.
  module InstallSteps
    PathSpec = T.type_alias { T::Hash[String, String] }
    PathSpecs = T.type_alias { T::Array[PathSpec] }
    StepValue = T.type_alias { T.any(String, Integer, T::Boolean, T::Array[String], PathSpec, PathSpecs) }
    Step = T.type_alias { T::Hash[String, StepValue] }
    Steps = T.type_alias { T::Array[Step] }
    Paths = T.type_alias { T.any(String, Pathname, T::Array[T.any(String, Pathname)]) }
    # Steps loaded from the API can have either key type, so `DSL.normalise_steps` converts the keys to strings.
    RawPathSpec = T.type_alias { T::Hash[T.any(String, Symbol), T.nilable(T.any(String, Symbol, Pathname))] } # rubocop:disable Homebrew/NoUnionHashKeys
    RawPathSpecs = T.type_alias { T::Array[T.any(String, Symbol, Pathname, RawPathSpec)] }
    RawStepValue = T.type_alias do
      T.nilable(T.any(String, Symbol, Integer, T::Boolean, Pathname, RawPathSpec, RawPathSpecs))
    end
    # The keys are converted to strings, as for `RawPathSpec`.
    RawStep = T.type_alias { T::Hash[T.any(String, Symbol), RawStepValue] } # rubocop:disable Homebrew/NoUnionHashKeys
    SystemCommandArg = T.type_alias { T.any(String, Pathname) }

    sig { params(file: Pathname, id: T.any(String, Pathname), resolve_source: T::Boolean).void }
    def self.change_dylib_id(file, id, resolve_source: false)
      file = file.realpath if resolve_source

      require "macho"
      Utils::Path.ensure_writable(file) do
        MachO::Tools.change_dylib_id file, id.to_s
        MachO.codesign! file if Hardware::CPU.arm?
      end
    end

    class DSL < BasicObject
      class TemplateVersion
        sig { returns(String) }
        def to_s
          "{{version}}"
        end

        sig { returns(String) }
        def major
          "{{version.major}}"
        end

        sig { returns(String) }
        def major_minor
          "{{version.major_minor}}"
        end
      end
      private_constant :TemplateVersion

      TEMPLATE_VERSION = TemplateVersion.new.freeze
      private_constant :TEMPLATE_VERSION

      ABSOLUTE_TEMPLATE_TOKENS = %w[
        HOMEBREW_PREFIX HOMEBREW_CELLAR prefix opt_prefix bin sbin lib libexec share pkgshare var etc pkgetc
        staged_path appdir caskroom_path temp rack bash_completion zsh_completion fish_completion pwsh_completion
      ].freeze
      private_constant :ABSOLUTE_TEMPLATE_TOKENS

      PRESERVED_STEP_VALUE_KEYS = %w[after args before content env overwrite].freeze
      private_constant :PRESERVED_STEP_VALUE_KEYS

      sig {
        params(
          default_base:        ::T.nilable(::T.any(::String, ::Symbol)),
          default_source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          default_target_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def initialize(default_base: nil, default_source_base: nil, default_target_base: nil)
        @default_base = default_base
        @default_source_base = default_source_base
        @default_target_base = default_target_base
        @steps = ::T.let([], Steps)
        @guards = ::T.let([], PathSpecs)
        @next_guard_id = ::T.let(0, ::Integer)
      end

      sig { returns(Steps) }
      attr_reader :steps

      sig { returns(::String) }
      def name
        ::Utils::Output.odeprecated "`name` in an install steps block", "`formula_name`"
        "{{name}}"
      end

      sig { returns(::String) }
      def formula_name
        "{{formula_name}}"
      end

      sig { returns(::String) }
      def token
        "{{token}}"
      end

      sig { returns(::String) }
      def arch
        "{{arch}}"
      end

      sig { returns(TemplateVersion) }
      def version
        TEMPLATE_VERSION
      end

      sig {
        params(
          default_base:        ::T.nilable(::T.any(::String, ::Symbol)),
          default_source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          default_target_base: ::T.nilable(::T.any(::String, ::Symbol)),
          block:               ::T.nilable(::T.proc.bind(DSL).void),
        ).returns(Steps)
      }
      def self.build(default_base: nil, default_source_base: nil, default_target_base: nil, &block)
        dsl = new(default_base:, default_source_base:, default_target_base:)
        dsl.instance_eval(&block) if block
        dsl.steps
      end

      sig {
        params(
          path:  ::T.any(::String, ::Pathname),
          base:  ::T.nilable(::T.any(::String, ::Symbol)),
          block: ::T.proc.void,
        ).void
      }
      def if_path_exists(path, base: nil, &block)
        with_guard(path_spec(path, base:, default_base: @default_base).merge("condition" => "if_exists"), &block)
      end

      sig {
        params(
          path:  ::T.any(::String, ::Pathname),
          base:  ::T.nilable(::T.any(::String, ::Symbol)),
          block: ::T.proc.void,
        ).void
      }
      def unless_path_exists(path, base: nil, &block)
        with_guard(path_spec(path, base:, default_base: @default_base).merge("condition" => "unless_exists"), &block)
      end

      sig { params(block: ::T.proc.void).void }
      def on_macos(&block)
        with_guard({ "condition" => "on", "value" => "macos" }, &block)
      end

      sig { params(block: ::T.proc.void).void }
      def on_linux(&block)
        with_guard({ "condition" => "on", "value" => "linux" }, &block)
      end

      private

      sig { params(guard: PathSpec, block: ::T.proc.bind(DSL).void).void }
      def with_guard(guard, &block)
        previous_guards = ::T.let(nil, ::T.nilable(PathSpecs))
        previous_guards = @guards
        @next_guard_id += 1
        @guards = [*@guards, guard.merge("id" => @next_guard_id.to_s)]
        instance_eval(&block)
      ensure
        @guards = previous_guards if previous_guards
      end

      sig { params(type: ::String, fields: ::T.nilable(StepValue)).void }
      def add_step(type, **fields)
        step = fields.transform_keys(&:to_s)
        step["guards"] = @guards unless @guards.empty?
        step["type"] = type
        @steps.concat(::Homebrew::InstallSteps::DSL.normalise_steps([step]))
      end
    end

    require_relative "install_steps/normalisation"
    require_relative "install_steps/file_actions"
    require_relative "install_steps/link_actions"
    require_relative "install_steps/system"
    require_relative "install_steps/commands"

    class Runner
      include SystemCommand::Mixin
      include ::Utils::Output::Mixin

      PRIVILEGED_STEP_REQUEST = "homebrew_cask_privileged_step"
      PRIVILEGED_STEP_SUCCEEDED = "homebrew_cask_privileged_step_succeeded"

      # Path tokens reuse the step base resolution; formula metadata tokens are
      # resolved separately. Anything else is left verbatim so literal braces in
      # templates are never rewritten.
      CONTENT_PATH_TOKENS = %w[
        prefix opt_prefix bin sbin lib libexec share pkgshare var etc pkgetc staged_path appdir caskroom_path
        temp rack
        bash_completion zsh_completion fish_completion pwsh_completion
      ].freeze

      sig { params(context: Object, command: T.class_of(SystemCommand)).void }
      def initialize(context:, command: SystemCommand)
        @context = context
        @command = command
        @guard_results = T.let({}, T::Hash[PathSpec, T::Boolean])
      end

      # `privileged_step_handler` delegates steps that may need `sudo` to the
      # caller (the parent process broker for sandboxed cask steps), and
      # `reset_guard_results: false` lets that broker run steps one at a time
      # while keeping guard snapshots from earlier steps in the same plan.
      sig {
        params(
          steps:                   Steps,
          phase:                   Symbol,
          privileged_step_handler: T.nilable(T.proc.params(index: Integer).void),
          reset_guard_results:     T::Boolean,
        ).void
      }
      def run(steps, phase: :install, privileged_step_handler: nil, reset_guard_results: true)
        @guard_results.clear if reset_guard_results
        DSL.normalise_steps(steps).each_with_index do |step, index|
          if phase != :uninstall
            check_move_source(step)

            guards = T.cast(step["guards"], T.nilable(PathSpecs))
            next if guards && !guards.all? { |guard| guard_matches?(guard) }
          end

          if privileged_step_handler && sudo_required?([step])
            privileged_step_handler.call(index)
          elsif phase == :uninstall
            run_uninstall_step(step)
          else
            run_install_step(step)
          end
        end
      end

      private

      sig { params(step: Step).void }
      def check_move_source(step)
        return if step["type"] != "move" || !context_value(:temp)

        source = resolve_step_path(step, "source")
        return if !temporary_backup_marker(source)&.exist? || source.exist? || source.symlink?

        raise "Expected cask backup is missing:\n#{source}"
      end
    end

    require_relative "install_steps/permissions"
    require_relative "install_steps/installation"
    require_relative "install_steps/files"
    require_relative "install_steps/processes"
    require_relative "install_steps/links"
    require_relative "install_steps/paths"
    require_relative "install_steps/templates"
    require_relative "install_steps/roots"
  end
end

require "install_steps/formula_actions"
