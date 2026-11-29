# typed: strict
# frozen_string_literal: true

require "cacheable"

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

    # Tracks how a stream's output ends so that {Output.section_break} knows
    # whether a blank line already separates it from what follows.
    module SectionTracking
      extend T::Helpers

      requires_ancestor { Kernel }

      BLANK_LINE_NEWLINES = 2

      # A stream without output needs no blank line before its first section.
      sig { returns(Integer) }
      def trailing_newlines
        @trailing_newlines ||= T.let(BLANK_LINE_NEWLINES, T.nilable(Integer))
      end

      sig { params(objects: BasicObject).returns(Integer) }
      def write(*objects)
        @trailing_newlines = Output.last_writer(self).trailing_newlines
        objects.each do |object|
          case object
          when String
            output = object.b
            newlines = if (text_end = output.rindex(/[^\n]/))
              output.bytesize - text_end.succ
            else
              trailing_newlines + output.bytesize
            end
            @trailing_newlines = [newlines, BLANK_LINE_NEWLINES].min
          end
        end
        Output.last_written = self
        super
      end

      # A reopened stream writes somewhere that may already have output and
      # reopening it onto another stream removes this module from it.
      sig { params(args: T.anything).returns(T.self_type) }
      def reopen(*args)
        @trailing_newlines = 0
        super.extend(SectionTracking)
      end
    end

    @last_written = T.let(nil, T.nilable(SectionTracking))

    class << self
      sig { params(last_written: SectionTracking).returns(SectionTracking) }
      attr_writer :last_written
    end

    # The stream that last wrote where `stream` writes: `$stdout` and `$stderr`
    # usually write to the same terminal.
    sig { params(stream: SectionTracking).returns(SectionTracking) }
    def self.last_writer(stream)
      last_written = @last_written
      if !last_written.equal?(stream) && last_written.is_a?(IO) && !last_written.closed? && stream.is_a?(IO) &&
         File.identical?(last_written, stream)
        last_written
      else
        stream
      end
    end

    # Separate the output so far from what follows with one blank line.
    # Call this rather than printing a blank line: it prints nothing when there
    # is no output to separate from or when that already ends with a blank line.
    sig { params(io: T.any(IO, StringIO)).void }
    def self.section_break(io = $stdout)
      separated = case io
      when SectionTracking then last_writer(io).trailing_newlines >= SectionTracking::BLANK_LINE_NEWLINES
      # e.g. when capturing output in tests
      when StringIO then io.string.match?(/\A\n?\z|\n\n\z/)
      end
      io.puts unless separated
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

      # Print an error message.
      #
      # @api public
      # Keep in sync with `onoe` in Library/Homebrew/utils.sh.
      sig { params(message: T.any(String, Exception)).void }
      def onoe(message)
        require "utils/github/actions"
        return if GitHub::Actions.puts_annotation_if_env_set!(:error, message.to_s)

        require "utils/formatter"

        Tty.with($stderr) do |stderr|
          stderr.puts Formatter.error(message, label: "Error")
        end
      end

      # Print an error message and fail at the end of the program.
      #
      # @api public
      sig { params(error: T.any(String, Exception)).void }
      def ofail(error)
        onoe error
        Homebrew.failed = true
      end

      # Without a destination, return guidance only if this configuration redirects issue reports.
      sig {
        params(destination: T.nilable(T.any(String, Symbol, Tap)), tier: T.nilable(T.any(Integer, Symbol)),
               formula: T.nilable(Formula), build_options: T::Array[String], tap_action: String)
          .returns(T.nilable(String))
      }
      def issue_reporting_message(
        destination = nil, tier: nil, formula: nil, build_options: [], tap_action: "Report this issue"
      )
        unless tier
          require "diagnostic"
          tier = Homebrew::Diagnostic.support_tier(formula:, build_options:)
        end
        provider = OS.third_party_homebrew
        issues_url = OS::ISSUES_URL
        if tier == :unsupported || provider&.tier == :unsupported || (tier == 1 && issues_url.nil?)
          return Formatter.bold("Do not file issues for this configuration.")
        end

        if provider
          message = "Report problems specific to this configuration to the third-party provider."
          url = provider.issues_url
          return url ? "#{message}\n  #{Formatter.url(url)}" : message
        end

        if destination.is_a?(Tap) && (tier == 1 || !destination.official?)
          message = "#{tap_action} to the #{destination.full_name} tap"
          url = destination.issues_url
          return url ? "#{message}:\n  #{Formatter.url(url)}" : "#{message}."
        end

        if [2, 3].include?(tier)
          return <<~EOS.chomp
            Please do not file Homebrew issues for problems specific to Tier #{tier}.
            Ask the community on Homebrew Discussions:
              #{Formatter.url("https://github.com/orgs/Homebrew/discussions")}
          EOS
        end

        case destination
        when :homebrew then "Before reporting this issue, read:\n  #{Formatter.url(issues_url)}" if issues_url
        when String then "If reporting this issue, use:\n  #{Formatter.url(destination)}"
        end
      end

      # Print an error message and fail immediately.
      #
      # @api public
      # Keep in sync with `odie` in Library/Homebrew/utils.sh.
      sig { params(error: T.any(String, Exception)).returns(T.noreturn) }
      def odie(error)
        onoe error
        exit 1
      end

      # Output a deprecation warning/error message.
      sig {
        params(method: String, replacement: T.nilable(T.any(String, Symbol)), disable: T::Boolean,
               disable_on: T.nilable(Time), disable_for_developers: T::Boolean, caller: T::Array[String]).void
      }
      def odeprecated(method, replacement = nil,
                      disable:                false,
                      disable_on:             nil,
                      disable_for_developers: true,
                      caller:                 send(:caller))
        replacement_message = if replacement
          "Use #{replacement} instead."
        else
          "There is no replacement."
        end

        unless disable_on.nil?
          if disable_on > Time.now
            will_be_disabled_message = " and will be disabled on #{disable_on.strftime("%Y-%m-%d")}"
          else
            disable = true
          end
        end

        verb = if disable
          "disabled"
        else
          "deprecated#{will_be_disabled_message}"
        end

        # Try to show the most relevant location in message, i.e. (if applicable):
        # - Location in a formula.
        # - Location of caller of deprecated method (if all else fails).
        backtrace = caller

        # Don't throw deprecations at all for cached, .brew or .metadata files.
        return if backtrace.any? do |line|
          next true if line.include?(HOMEBREW_CACHE.to_s)
          next true if line.include?("/.brew/")
          next true if line.include?("/.metadata/")

          next false unless line.match?(HOMEBREW_TAP_PATH_REGEX)

          path = Pathname(line.split(":", 2).first)
          next false unless path.file?
          next false unless path.readable?

          formula_contents = path.read
          formula_contents.include?(" deprecate! ") || formula_contents.include?(" disable! ")
        end

        tap_message = T.let(nil, T.nilable(String))

        backtrace.each do |line|
          next unless (match = line.match(HOMEBREW_TAP_PATH_REGEX))

          require "tap"

          tap = Tap.fetch(match[:user], match[:repository])
          tap_message = "\n#{issue_reporting_message(tap)}\n  #{line.sub(/^(.*:\d+):.*$/, '\1')}\n\n"
          break
        end
        file, line, = backtrace.first.split(":")
        line = line.to_i if line.present?

        message = "Calling #{method} is #{verb}! #{replacement_message}"
        message << tap_message if tap_message
        message.freeze

        disable = true if disable_for_developers && Homebrew::EnvConfig.developer?
        if disable || Homebrew.raise_deprecation_exceptions?
          exception = MethodDeprecatedError.new(message)
          exception.set_backtrace(backtrace)
          begin
            raise exception
          rescue MethodDeprecatedError
            require "utils/github/actions"
            GitHub::Actions.puts_annotation_if_env_set!(:error, message, file:, line:)
            # Do not offer an already-rejected exception to Ignorable again.
            Kernel.raise
          end
        elsif !Homebrew.auditing?
          opoo_once message
        end
      end

      sig {
        params(method: String, replacement: T.nilable(T.any(String, Symbol)),
               disable_on: T.nilable(Time), disable_for_developers: T::Boolean, caller: T::Array[String]).void
      }
      def odisabled(method, replacement = nil,
                    disable_on:             nil,
                    disable_for_developers: true,
                    caller:                 send(:caller))
        # This odeprecated should stick around indefinitely.
        odeprecated(method, replacement, disable: true, disable_on:, disable_for_developers:, caller:)
      end

      # Keep status labels, colours and emoji in sync with
      # `pretty_installed` in Library/Homebrew/utils.sh.
      sig { params(string: String).returns(String) }
      def pretty_installed(string)
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.success("#{Tty.bold}#{string} (installed)#{Tty.reset}")
        else
          "#{Tty.bold}#{string} #{Formatter.success("✔")}#{Tty.reset}"
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_upgradable(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          "#{weight}#{string} (upgradable)#{Tty.reset}"
        else
          "#{weight}#{string} #{Formatter.success("↑")}#{Tty.reset}"
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_deprecated(string)
        if $stdout.tty?
          "#{string} #{Formatter.warning("(deprecated)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_disabled(string)
        if $stdout.tty?
          "#{string} #{Formatter.error("(disabled)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_incompatible(string)
        if $stdout.tty?
          "#{string} #{Formatter.error("(incompatible)")}"
        else
          string
        end
      end

      sig { params(string: String).returns(String) }
      def pretty_removed(string)
        if $stdout.tty?
          "#{string} #{Formatter.warning("(removed from tap)")}"
        else
          string
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_cannot_install(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.error("#{weight}#{string} (can't be installed)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.error("⊘")}#{Tty.reset}"
        end
      end

      # Keep status labels, colours and emoji in sync with
      # `pretty_uninstalled` in Library/Homebrew/utils.sh.
      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_uninstalled(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.error("#{weight}#{string} (uninstalled)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.error("✘")}#{Tty.reset}"
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_unmarked(string, bold: true)
        if bold && $stdout.tty?
          "#{Tty.bold}#{string}#{Tty.reset}"
        else
          string
        end
      end

      sig { params(string: String, bold: T::Boolean).returns(String) }
      def pretty_warning(string, bold: true)
        weight = bold ? Tty.bold.to_s : ""
        if !$stdout.tty?
          string
        elsif Homebrew::EnvConfig.no_emoji?
          Formatter.warning("#{weight}#{string} (warning)#{Tty.reset}")
        else
          "#{weight}#{string} #{Formatter.warning("⚠")}#{Tty.reset}"
        end
      end

      sig {
        params(string: String, installed: T::Boolean, warning: T::Boolean, outdated: T::Boolean,
               deprecated: T::Boolean, disabled: T::Boolean, incompatible: T::Boolean, removed: T::Boolean,
               can_install: T::Boolean, mark_uninstalled: T::Boolean, bold: T.nilable(T::Boolean)).returns(String)
      }
      def pretty_install_status(string, installed:, warning: false, outdated: false, deprecated: false,
                                disabled: false, incompatible: false, removed: false, can_install: true,
                                mark_uninstalled: false, bold: nil)
        bold = installed if bold.nil?
        status = if warning
          pretty_warning(string, bold:)
        elsif installed && outdated
          pretty_upgradable(string, bold:)
        elsif installed
          pretty_installed(string)
        elsif !can_install
          pretty_cannot_install(string, bold:)
        elsif mark_uninstalled
          pretty_uninstalled(string, bold:)
        else
          pretty_unmarked(string, bold:)
        end
        if removed
          pretty_removed(status)
        elsif disabled
          pretty_disabled(status)
        elsif incompatible
          pretty_incompatible(status)
        elsif deprecated
          pretty_deprecated(status)
        else
          status
        end
      end

      sig { params(seconds: T.nilable(T.any(Integer, Float))).returns(String) }
      def pretty_duration(seconds)
        seconds = seconds.to_i
        hide_seconds = seconds > 300

        minutes, seconds = seconds.divmod(60)
        hours, minutes = minutes.divmod(60)

        res = +""

        if hours.positive?
          res << Utils.pluralize("hour", hours, include_count: true)
          return res.freeze if minutes.zero?

          res << " " << Utils.pluralize("minute", minutes, include_count: true)
          return res.freeze
        end

        if minutes.positive?
          res << Utils.pluralize("minute", minutes, include_count: true)
          return res.freeze if hide_seconds || seconds.zero?

          res << " "
        end

        res << Utils.pluralize("second", seconds, include_count: true)
        res.freeze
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
    $stdout.extend SectionTracking
    $stderr.extend SectionTracking
  end
end
