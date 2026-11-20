# typed: strict
# frozen_string_literal: true

require "digest"
require "extend/object/deep_dup"
require "env_config"
require "json"
autoload :Sandbox, "sandbox"
require "tmpdir"
require "utils/output"

module Cask
  # Module containing all cask artifact classes.
  module Artifact
    # Abstract superclass for all artifacts.
    class AbstractArtifact
      extend T::Helpers
      extend ::Utils::Output::Mixin

      @english_name = T.let(nil, T.nilable(String))
      @english_article = T.let(nil, T.nilable(String))
      @dsl_key = T.let(nil, T.nilable(Symbol))

      abstract!

      include Comparable
      include ::Utils::Output::Mixin

      # T.anything or the union of all possible argument types would be better choice, but it's convenient to be
      # able to invoke `.inspect`, `.to_s`, etc. without the overhead of type guards.
      DirectivesType = T.type_alias { Object }
      sig { overridable.returns(String) }
      def self.english_name
        @english_name ||= to_s.sub(/^.*:/, "").gsub(/(.)([A-Z])/, '\1 \2')
      end

      sig { returns(String) }
      def self.english_article
        @english_article ||= /^[aeiou]/i.match?(english_name) ? "an" : "a"
      end

      sig { overridable.returns(Symbol) }
      def self.dsl_key
        @dsl_key ||= to_s.sub(/^.*:/, "").gsub(/(.)([A-Z])/, '\1_\2').downcase.to_sym
      end

      sig { overridable.returns(Symbol) }
      def self.dirmethod
        @dirmethod ||= T.let(:"#{dsl_key}dir", T.nilable(Symbol))
      end

      sig { abstract.returns(String) }
      def summarize; end

      # Whether installation always requires elevated privileges.
      sig { overridable.returns(T::Boolean) }
      def requires_sudo? = false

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

      sig { returns(T::Hash[T.class_of(AbstractArtifact), Integer]) }
      def sort_order
        return @sort_order if @sort_order

        sort_order = [
          PreflightSteps,
          UninstallPreflightSteps,
          PreflightBlock,
          # The `uninstall` stanza should be run first, as it may
          # depend on other artifacts still being installed.
          Uninstall,
          GeneratedScript,
          Installer,
          # `pkg` should be run before `binary`, so
          # targets are created prior to linking.
          # `pkg` should be run before `app`, since an `app` could
          # contain a nested installer (e.g. `wireshark`).
          Pkg,
          [
            App,
            AppImage,
            DesktopEntry,
            Suite,
            Artifact,
            Colorpicker,
            Prefpane,
            Qlplugin,
            Mdimporter,
            Dictionary,
            Font,
            Service,
            InputMethod,
            InternetPlugin,
            KeyboardLayout,
            AudioUnitPlugin,
            VstPlugin,
            Vst3Plugin,
            ScreenSaver,
          ],
          [
            Binary,
            CommandWrapper,
          ],
          Manpage,
          [
            BashCompletion,
            ZshCompletion,
            FishCompletion,
            PwshCompletion,
          ],
          GeneratedCompletion,
          PostflightSteps,
          UninstallPostflightSteps,
          PostflightBlock,
          Zap,
        ].each_with_index.flat_map { |classes, i| Array(classes).map { |c| [c, i] } }.to_h
        @sort_order = T.let(sort_order, T.nilable(T::Hash[T.class_of(AbstractArtifact), Integer]))
        sort_order
      end

      sig { override.params(other: BasicObject).returns(T.nilable(Integer)) }
      def <=>(other)
        case other
        when AbstractArtifact
          return 0 if instance_of?(other.class)

          (sort_order[self.class] <=> sort_order[other.class]).to_i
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

      sig { returns(Cask) }
      attr_reader :cask

      sig { params(cask: Cask, dsl_args: T.anything).void }
      def initialize(cask, *dsl_args)
        @cask = cask
        @dirmethod = T.let(nil, T.nilable(Symbol))
        @dsl_args = T.let(dsl_args.deep_dup, T::Array[T.anything])
        @dsl_key = T.let(nil, T.nilable(Symbol))
        @english_article = T.let(nil, T.nilable(String))
        @english_name = T.let(nil, T.nilable(String))
        @sort_order = T.let(nil, T.nilable(T::Hash[T.class_of(AbstractArtifact), Integer]))
      end

      sig { returns(Config) }
      def config
        cask.config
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

      sig { returns(String) }
      def to_s
        "#{summarize} (#{self.class.english_name})"
      end

      sig { returns(T::Array[T.anything]) }
      def to_args
        @dsl_args.compact_blank
      end
    end
  end
end
