# typed: strict
# frozen_string_literal: true

module Homebrew
  module InstallSteps
    class DSL
      sig {
        params(
          command:        ::T.any(::String, ::Pathname),
          args:           ::T::Array[::T.any(::String, ::Pathname)],
          base:           ::T.nilable(::T.any(::String, ::Symbol)),
          env:            ::T::Hash[::String, ::String],
          sudo:           ::T::Boolean,
          must_succeed:   ::T::Boolean,
          print_stdout:   ::T::Boolean,
          print_stderr:   ::T::Boolean,
          stdin_path:     ::T.nilable(::T.any(::String, ::Pathname)),
          stdout_path:    ::T.nilable(::T.any(::String, ::Pathname)),
          chdir:          ::T.nilable(::T.any(::String, ::Pathname)),
          writable_paths: Paths,
          writable_base:  ::T.nilable(::T.any(::String, ::Symbol)),
          network_access: ::T::Boolean,
        ).void
      }
      def run(command, args: [], base: nil, env: {}, sudo: false, must_succeed: true, print_stdout: false,
              print_stderr: true, stdin_path: nil, stdout_path: nil, chdir: nil, writable_paths: [],
              writable_base: nil, network_access: false)
        add_step("run",
                 "command"         => path_spec(command, base:, default_base: nil),
                 "args"            => args.map(&:to_s),
                 "env"             => env,
                 "sudo"            => sudo,
                 "allow_failure"   => !must_succeed,
                 "print_stdout"    => print_stdout,
                 "suppress_stderr" => !print_stderr,
                 "stdin_path"      => optional_path_spec(stdin_path, default_base: @default_base),
                 "stdout_path"     => optional_path_spec(stdout_path, default_base: @default_base),
                 "chdir"           => optional_path_spec(chdir, default_base: @default_base),
                 "writable_paths"  => path_specs(
                   writable_paths,
                   base:         writable_base,
                   default_base: @default_base,
                 ),
                 "network_access"  => network_access)
      end

      sig {
        params(
          name:            ::String,
          match:           ::T.any(::String, ::Symbol),
          sudo:            ::T::Boolean,
          attempts:        ::Integer,
          must_succeed:    ::T::Boolean,
          notices:         ::T::Array[::String],
          failure_message: ::T.nilable(::String),
        ).void
      }
      def terminate_process(name, match: :name, sudo: false, attempts: 1, must_succeed: false,
                            notices: [], failure_message: nil)
        ::Kernel.raise ::ArgumentError, "terminate_process attempts must be positive" if attempts < 1

        match = match.to_s
        unless %w[name full].include?(match)
          ::Kernel.raise ::ArgumentError, "terminate_process match must be :name or :full"
        end

        add_step("terminate_process",
                 "name"            => name,
                 "match"           => (match if match != "name"),
                 "sudo"            => sudo,
                 "attempts"        => (attempts if attempts != 1),
                 "must_succeed"    => must_succeed,
                 "notices"         => notices,
                 "failure_message" => failure_message)
      end

      sig { params(message: ::String).void }
      def warn(message)
        add_step("warn", "message" => message)
      end

      sig { void }
      def configure_gcc_runtime
        add_step("configure_gcc_runtime")
      end

      sig {
        params(
          source:      ::T.any(::String, ::Pathname),
          target:      ::T.any(::String, ::Pathname),
          source_base: ::T.nilable(::T.any(::String, ::Symbol)),
          target_base: ::T.nilable(::T.any(::String, ::Symbol)),
        ).void
      }
      def install_gzipped_executable(source, target, source_base: nil, target_base: nil)
        add_step("install_gzipped_executable",
                 "source" => path_spec(source, base: source_base, default_base: @default_source_base),
                 "target" => path_spec(target, base: target_base, default_base: @default_target_base))
      end

      sig { void }
      def configure_glibc_runtime
        add_step("configure_glibc_runtime")
      end

      sig { void }
      def configure_clang_system
        add_step("configure_clang_system")
      end

      sig { void }
      def configure_php
        add_step("configure_php")
      end

      sig { void }
      def bootstrap_cpython
        add_step("bootstrap_cpython")
      end

      sig { params(abi_version: ::String).void }
      def bootstrap_pypy(abi_version:)
        add_step("bootstrap_pypy", "abi_version" => abi_version)
      end

      private

      sig { params(type: ::String, path: ::String).void }
      def add_rebuild_action(type, path)
        add_step(type, "path" => path_spec(path, base: :homebrew_prefix))
      end
    end
  end
end
