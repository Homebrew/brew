# typed: strict
# frozen_string_literal: true

require "cacheable"
require "utils/output/deprecations"
require "utils/output/errors"
require "utils/output/formatting"
require "utils/output/status"

module Utils
  # Helper methods for outputting messages in Homebrew's formats.
  module Output
    extend T::Generic
    extend Cacheable

    Cache = type_template { { fixed: T::Hash[String, T::Boolean] } }

    @warnings_mutex = T.let(Thread::Mutex.new, Thread::Mutex)

    # Reserve a warning for one caller in this process, including across threads.
    sig { params(message: String).returns(T::Boolean) }
    def self.claim_warning(message)
      @warnings_mutex.synchronize do
        return false if cache[message]

        cache[message] = true
      end
    end

    sig { override.void }
    def self.clear_cache
      @warnings_mutex.synchronize { super }
    end

    # Keep progress messages off parsed stdout (e.g. `brew info --json | jq`).
    sig { params(tty: T::Boolean).returns(T.any(IO, StringIO)) }
    def self.progress_stream(tty: $stdout.tty?)
      tty ? $stdout : $stderr
    end

    sig {
      type_parameters(:U)
        .params(file: T.any(IO, Pathname, String), _block: T.proc.returns(T.type_parameter(:U)))
        .returns(T.type_parameter(:U))
    }
    def self.redirect_stdout(file, &_block)
      out = $stdout.dup
      $stdout.reopen(file)
      yield
    ensure
      $stdout.reopen(out)
      out.close
    end

    # Mixin used to add these helpers to stdout and stderr.
    module Mixin
      extend T::Helpers

      requires_ancestor { Kernel }

      # Keep in sync with `ohai` in Library/Homebrew/utils.sh.
      sig { params(title: String).returns(String) }
      def ohai_title(title)
        title = Tty.truncate(title.to_s) if $stdout.tty? && !output_context?(:verbose?)
        Formatter.headline(title, color: :blue)
      end

      sig { params(title: T.any(String, Exception), sput: T.anything).void }
      def ohai(title, *sput)
        puts ohai_title(title.to_s)
        puts sput
      end

      sig { params(title: T.any(String, Exception), sput: T.anything, always_display: T::Boolean).void }
      def odebug(title, *sput, always_display: false)
        return if !always_display && !output_context?(:debug?)

        $stderr.puts Formatter.headline(title.to_s, color: :magenta)
        $stderr.puts sput unless sput.empty?
      end

      sig { params(title: String, truncate: T.any(Symbol, T::Boolean)).returns(String) }
      def oh1_title(title, truncate: :auto)
        title = Tty.truncate(title.to_s) if $stdout.tty? && truncate == :auto && !output_context?(:verbose?)
        Formatter.headline(title, color: :green)
      end

      sig { params(title: String, truncate: T.any(Symbol, T::Boolean)).void }
      def oh1(title, truncate: :auto)
        puts oh1_title(title, truncate:)
      end

      # Print a warning message.
      #
      # @api public
      # Keep in sync with `opoo` in Library/Homebrew/utils.sh.
      sig { params(message: T.any(String, Exception)).void }
      def opoo(message)
        require "utils/github/actions"
        return if GitHub::Actions.puts_annotation_if_env_set!(:warning, message.to_s)

        require "utils/formatter"

        Tty.with($stderr) do |stderr|
          stderr.puts Formatter.warning(message, label: "Warning")
        end
      end

      # Print a warning message once per process.
      #
      # @api public
      sig { params(message: T.any(String, Exception)).void }
      def opoo_once(message)
        opoo message if Utils::Output.claim_warning(message.to_s)
      end

      sig { params(message: T.any(String, Exception)).void }
      def opoo_without_github_actions_annotation(message)
        require "utils/github/actions"
        return opoo(message) unless GitHub::Actions.env_set?

        require "utils/formatter"

        Tty.with($stderr) do |stderr|
          stderr.puts Formatter.warning(message, label: "Warning")
        end
      end

      # Print a warning message only if not running in GitHub Actions.
      #
      # @api public
      sig { params(message: T.any(String, Exception)).void }
      def opoo_outside_github_actions(message)
        require "utils/github/actions"
        return if GitHub::Actions.env_set?

        opoo(message)
      end

      private

      # `verbose?` and `debug?` are duck-typed on includers such as `FormulaInstaller`.
      sig { params(flag: Symbol).returns(T::Boolean) }
      def output_context?(flag)
        respond_to?(flag) ? public_send(flag) : Context.current.public_send(flag)
      end
    end

    extend Mixin
    $stdout.extend Mixin
    $stderr.extend Mixin
  end
end
