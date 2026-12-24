# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # The command to execute: an array with arguments or a path.
    #
    # @api public
    sig {
      params(
        command: T.nilable(RunParam),
        macos:   T.nilable(RunParam),
        linux:   T.nilable(RunParam),
      ).returns(T.nilable(T::Array[String]))
    }
    def run(command = nil, macos: nil, linux: nil)
      # Save parameters for serialization
      if command
        @run_params = command
      elsif macos || linux
        @run_params = { macos:, linux: }.compact
      end

      command ||= on_system_conditional(macos:, linux:)
      case command
      when nil
        @run
      when String, Pathname
        @run = [command.to_s]
      when Array
        @run = command.map(&:to_s)
      end
    end

    # Directory to operate from.
    #
    # @api public
    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T.nilable(String)) }
    def working_dir(path = nil)
      if path
        @working_dir = path.to_s
      else
        @working_dir
      end
    end

    # Directory to use as a chroot for the process.
    #
    # @api public
    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T.nilable(String)) }
    def root_dir(path = nil)
      if path
        @root_dir = path.to_s
      else
        @root_dir
      end
    end

    # Path to use as input for the process.
    #
    # @api public
    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T.nilable(String)) }
    def input_path(path = nil)
      if path
        @input_path = path.to_s
      else
        @input_path
      end
    end

    # Path to write `stdout` to.
    #
    # @api public
    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T.nilable(String)) }
    def log_path(path = nil)
      if path
        @log_path = path.to_s
      else
        @log_path
      end
    end

    # Path to write `stderr` to.
    #
    # @api public
    sig { params(path: T.nilable(T.any(String, Pathname))).returns(T.nilable(String)) }
    def error_log_path(path = nil)
      if path
        @error_log_path = path.to_s
      else
        @error_log_path
      end
    end

    delegate [:bin, :etc, :libexec, :opt_bin, :opt_libexec, :opt_pkgshare, :opt_prefix, :opt_sbin, :var] => :@formula

    sig { returns(T::Array[String]) }
    def command
      @run.map(&:to_s).map { |arg| arg.start_with?("~") ? File.expand_path(arg) : arg }
    end

    sig { returns(T::Boolean) }
    def command?
      !@run.empty?
    end

    sig { returns(T::Array[Pathname]) }
    def path_dirs
      [
        path_dir(@working_dir),
        path_dir(@root_dir),
      ].push(
        path_parent_dir(@input_path),
        path_parent_dir(@log_path),
        path_parent_dir(@error_log_path),
      )
       .compact
       .uniq
    end

    # Returns the `String` command to run manually instead of the service.
    sig { returns(String) }
    def manual_command
      env_vars = effective_environment_variables.except(:PATH)
                                                .map { |k, v| "#{k}=\"#{v}\"" }

      env_vars.concat(command.map { |arg| Utils::Shell.sh_quote(arg) })
      env_vars.join(" ")
    end
  end
end
