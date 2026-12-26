# typed: strict
# frozen_string_literal: true

module Cask
  module Artifact
    class AbstractArtifact
      sig { params(path: T.any(String, Pathname)).returns(Pathname) }
      def staged_path_join_executable(path)
        path = Pathname(path)
        path = path.expand_path if path.to_s.start_with?("~")

        absolute_path = if path.absolute?
          path
        else
          cask.staged_path.join(path)
        end

        FileUtils.chmod "+x", absolute_path if absolute_path.exist? && !absolute_path.executable?

        if absolute_path.exist?
          absolute_path
        else
          path
        end
      end

      # TODO: this sort of logic would make more sense in dsl.rb, or a
      #       constructor called from dsl.rb, so long as that isn't slow.
      sig {
        params(
          arguments:          DirectivesType,
          stanza:             T.any(String, Symbol),
          default_arguments:  T::Hash[Symbol, T.anything],
          override_arguments: T::Hash[Symbol, T.anything],
          key:                T.nilable(Symbol),
        ).returns([T.nilable(String), T::Hash[Symbol, T.untyped]])
      }
      def self.read_script_arguments(arguments, stanza, default_arguments = {}, override_arguments = {}, key = nil)
        # TODO: when stanza names are harmonized with class names,
        #       stanza may not be needed as an explicit argument
        description = key ? "#{stanza} #{key.inspect}" : stanza.to_s

        arguments = case arguments
        when String then { executable: arguments } # backward-compatible string value
        when Hash then arguments.dup # Avoid mutating the original argument
        else odie "Unsupported arguments type #{arguments.class}"
        end

        # key sanity
        permitted_keys = [:args, :input, :executable, :must_succeed, :sudo, :print_stdout, :print_stderr]
        unknown_keys = arguments.keys - permitted_keys
        unless unknown_keys.empty?
          opoo "Unknown arguments to #{description} -- " \
               "#{unknown_keys.inspect} (ignored). Running " \
               "`brew update; brew cleanup` will likely fix it."
        end
        arguments.select! { |k| permitted_keys.include?(k) }

        # key warnings
        override_keys = override_arguments.keys
        ignored_keys = arguments.keys & override_keys
        unless ignored_keys.empty?
          onoe "Some arguments to #{description} will be ignored -- :#{unknown_keys.inspect} (overridden)."
        end

        # extract executable
        executable = arguments.delete(:executable) if arguments.key?(:executable)

        arguments = default_arguments.merge arguments
        arguments.merge! override_arguments

        [executable, arguments]
      end

      sig { params(network_access_allowed: T::Boolean).returns(T.nilable(Sandbox)) }
      def cask_sandbox(network_access_allowed: false)
        return unless Sandbox.use_for?("running cask artifact operations")

        Sandbox.new.tap do |sandbox|
          sandbox.allow_read(path: cask.staged_path, type: :subpath)
          sandbox.add_install_hook_rules(network_access_allowed:)
        end
      end

      sig {
        params(
          sandbox:               Sandbox,
          payload:               T::Hash[String, T.untyped],
          passthrough_stdin:     T::Boolean,
          child_message_handler: T.nilable(T.proc.params(message: String).returns(T.nilable(String))),
        ).void
      }
      def run_cask_sandbox(sandbox, payload, passthrough_stdin: true, child_message_handler: nil)
        # Formulae sandbox the complete `postinstall.rb` process. Do the same
        # for cask operations so Ruby file changes and every command share one
        # profile, instead of forwarding command input and output through files.
        sandbox_root = HOMEBREW_PREFIX/"var/homebrew/sandbox"
        sandbox_root.mkpath
        Dir.mktmpdir("cask-", sandbox_root.to_s) do |temporary_directory|
          temporary_path = Pathname(temporary_directory)
          home = temporary_path/"home"
          home.mkpath
          sandbox.allow_write_path(home)
          payload_json = JSON.generate(payload)
          payload_path = temporary_path/"payload.json"
          payload_path.write(payload_json, mode: "wx")
          sandbox.allow_read(path: payload_path)
          sandbox.protect_homebrew_state

          # The payload carries only structured data, not a cask `.rb` file.
          # Set HOME before starting this child so its boot process and any
          # commands it runs cannot discover the user's real home directory.
          Sandbox.with_preserved_brew_file do
            sandbox.run(
              "/usr/bin/env",
              "HOME=#{home}",
              "nice",
              *Sandbox.ruby_command("cask_artifact.rb", payload_path, Digest::SHA256.hexdigest(payload_json)),
              passthrough_stdin:,
              child_message_handler:,
            )
          end
        end
      end
    end
  end
end
