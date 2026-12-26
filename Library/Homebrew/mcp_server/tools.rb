# typed: strict
# frozen_string_literal: true

module Homebrew
  class McpServer
    sig {
      params(id:     T.any(Numeric, String),
             params: T::Hash[String, T.untyped]).returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def respond_to_tools_call(id, params)
      tool_name = params["name"].to_s.to_sym
      return respond_error(id, INVALID_PARAMS_CODE, "Unknown tool") unless TOOLS.key?(tool_name)

      arguments = params["arguments"]
      arguments = {} if arguments.nil?
      return respond_error(id, INVALID_PARAMS_CODE, "Invalid tool arguments") unless arguments.is_a?(Hash)

      # Invalid arguments are tool errors rather than protocol errors so that
      # the client's model can correct them.
      # An empty name is a mistake rather than a request for every package:
      # `upgrade` without a name upgrades everything.
      if arguments.values_at("formula_or_cask", "text_or_regex").any? { |name| !name.nil? && name.to_s.strip.empty? }
        return respond_result(id, tool_result("Empty formula, cask or search argument", error: true))
      end

      package_type = arguments["package_type"]
      if package_type && PACKAGE_TYPES.none?(package_type)
        return respond_result(id, tool_result("Invalid package_type argument: expected formula or cask", error: true))
      end

      if tool_name == :help
        command = arguments["command"].to_s
        command = Commands::HOMEBREW_INTERNAL_COMMAND_ALIASES.fetch(command, command)
        if !command.empty? &&
           (command.match?(%r{[/\0]}) ||
            [Commands::HOMEBREW_CMD_PATH, Commands::HOMEBREW_DEV_CMD_PATH].none? do |path|
              (path/"#{command}.rb").file?
            end)
          return respond_result(id, tool_result("Invalid command argument: expected a built-in command", error: true))
        end
      end

      command_args = tool_command_arguments(tool_name, arguments)
      if command_args.any? { |argument| INLINE_CASK_DSL_REGEX.match?(argument) }
        return respond_result(id, tool_result("Invalid formula or cask argument", error: true))
      end

      require "open3"

      meta = params["_meta"]
      progress_token = meta["progressToken"] if meta.is_a?(Hash)
      buffer_size = 4096 # 4KB
      progress = T.let(0, Integer)
      done = T.let(false, T::Boolean)
      new_output = T.let(false, T::Boolean)
      output = +""

      Open3.popen2e(HOMEBREW_BREW_FILE, tool_name.to_s, *command_args) do |stdin, io, wait|
        stdin.close

        reader = Thread.new do
          loop do
            output << io.readpartial(buffer_size)
            progress += 1
            new_output = true
          end
        rescue EOFError
          nil
        ensure
          done = true
        end

        until done
          break unless progress_token

          sleep 1
          next unless new_output

          response = {
            jsonrpc: JSON_RPC_VERSION,
            method:  "notifications/progress",
            params:  { progressToken: progress_token, progress: },
          }
          progress_output = JSON.dump(response).strip
          @stdout.puts(progress_output)
          @stdout.flush

          new_output = false
        end

        reader.join

        respond_result(id, tool_result(output, error: !wait.value.success?))
      end
    end

    sig { params(tool_name: Symbol, arguments: T::Hash[String, T.untyped]).returns(T::Array[String]) }
    def tool_command_arguments(tool_name, arguments)
      flags = []
      names = []
      case tool_name
      when :style
        flags << "--fix" if arguments["fix"]
        flags << "--changed" if arguments["changed"]
        names = arguments["files"].to_s.split
      when :tests
        only_arguments = arguments["only"].to_s.strip
        flags << "--only=#{only_arguments}" unless only_arguments.empty?
        flags << "--fail-fast" if arguments["fail_fast"]
        flags << "--changed" if arguments["changed"]
        flags << "--online" if arguments["online"]
      when :search, :info, :install, :upgrade, :uninstall, :list
        package_type = arguments["package_type"]
        flags << "--#{package_type}" if package_type
        name_argument = if tool_name == :search
          "text_or_regex"
        else
          "formula_or_cask"
        end
        names = [arguments[name_argument]]
      when :help
        # `brew help` takes command names such as `--prefix` and does not
        # understand `--`, so its argument is passed through unchanged.
        return [arguments["command"].to_s].reject(&:empty?)
      end

      names = names.map(&:to_s).reject(&:empty?)
      return flags if names.empty?

      # `--` stops names such as `--HEAD` or `--zap` being parsed as options.
      [*flags, "--", *names]
    end
  end
end
