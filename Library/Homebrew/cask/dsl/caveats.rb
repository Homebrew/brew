# typed: strict
# frozen_string_literal: true

require "cask/utils"

module Cask
  class DSL
    # Class corresponding to the `caveats` stanza.
    #
    # Each method should handle output, following the
    # convention of at least one trailing blank line so that the user
    # can distinguish separate caveats.
    #
    # The return value of the last method in the block is also sent
    # to the output by the caller, but that feature is only for the
    # convenience of cask authors.
    class Caveats < Base
      # Built-in caveats that have runtime conditions (arch, prefix, etc.)
      # and should not be pre-serialized into the API JSON string.
      CONDITIONAL_CAVEATS = [:requires_rosetta, :files_in_usr_local].freeze

      sig { params(args: T.anything).void }
      def initialize(*args)
        super
        @built_in_caveats = T.let({}, T::Hash[T::Array[T.any(String, Symbol)], String])
        @custom_caveats = T.let([], T::Array[String])
        @discontinued = T.let(false, T::Boolean)
        @invoked_caveats = T.let(Set.new, T::Set[Symbol])
      end

      sig { returns(T::Array[Symbol]) }
      def self.caveat_names
        @caveat_names ||= T.let([], T.nilable(T::Array[Symbol]))
      end

      sig {
        params(name: Symbol, block: T.proc.bind(Caveats).void).void
      }
      def self.caveat(name, &block)
        caveat_names << name
        define_method(name) do |*args|
          T.bind(self, Caveats)
          key = [name, *args]
          invoked_caveats.add(name)
          text = instance_exec(*args, &block)
          built_in_caveats[key] = text if text
          :built_in_caveat
        end
      end

      private_class_method :caveat

      sig { returns(T::Boolean) }
      def discontinued? = @discontinued

      sig { returns(String) }
      def to_s
        (@custom_caveats + @built_in_caveats.values).join("\n")
      end

      # Returns caveats text excluding conditional built-in caveats.
      # Used when serializing caveats for the JSON API so that conditional
      # caveats (like requires_rosetta) are not pre-baked into the string.
      sig { returns(String) }
      def to_s_without_conditional
        unconditional = @built_in_caveats.reject do |key, _|
          name = key.first
          name && CONDITIONAL_CAVEATS.include?(name)
        end
        (@custom_caveats + unconditional.values).join("\n")
      end

      sig { params(name: Symbol).returns(T::Boolean) }
      def invoked?(name)
        @invoked_caveats.include?(name)
      end

      # Override `puts` to collect caveats.
      sig { params(args: String).returns(Symbol) }
      def puts(*args)
        @custom_caveats += args
        :built_in_caveat
      end

      sig { params(block: T.proc.bind(Caveats).returns(T.nilable(T.any(Symbol, String)))).void }
      def eval_caveats(&block)
        result = instance_eval(&block)
        return unless result
        return if result == :built_in_caveat

        @custom_caveats << result.to_s.sub(/\s*\Z/, "\n")
      end

      caveat :kext do
        next unless OnSystem.os_condition_met?(:sonoma, :or_newer)

        <<~EOS
          #{cask} requires a kernel extension to work.
          If the installation fails, retry after you enable it in:
            System Settings → Privacy & Security

          For more information, refer to vendor documentation or this Apple Technical Note:
            #{Formatter.url("https://developer.apple.com/library/content/technotes/tn2459/_index.html")}
        EOS
      end

      caveat :unsigned_accessibility do |access = "Accessibility"|
        next unless OnSystem.os_condition_met?(:macos)

        # access: the category in the privacy settings the app requires.
        access = "Accessibility" if access.nil?

        <<~EOS
          #{cask} is not signed and requires Accessibility access,
          so you will need to re-grant Accessibility access every time the app is updated.

          Enable or re-enable it in:
            #{::Cask::Utils.privacy_security_preference_pane(access)}
          To re-enable, untick and retick #{cask}.app.
        EOS
      end

      caveat :path_environment_variable do |path|
        <<~EOS
          If your shell cannot find #{cask}, add #{path} to your PATH.
          In Bash, run:
            export PATH=#{path}:"$PATH"
        EOS
      end

      caveat :zsh_path_helper do |path|
        <<~EOS
          To add #{path} to your PATH in zsh, add this line to ~/.zprofile:
            eval `/usr/libexec/path_helper -s`
        EOS
      end

      caveat :files_in_usr_local do
        next unless HOMEBREW_PREFIX.to_s.downcase.start_with?("/usr/local")

        <<~EOS
          #{cask} installs files in /usr/local. `brew doctor` may flag these files.
        EOS
      end

      caveat :depends_on_java do |java_version = :any|
        if java_version == :any
          <<~EOS
            #{cask} requires Java. You can install the latest version with:
              brew install --cask temurin
          EOS
        elsif java_version.to_s.include?("+")
          <<~EOS
            #{cask} requires Java #{java_version}. You can install the latest version with:
              brew install --cask temurin
          EOS
        else
          <<~EOS
            #{cask} requires Java #{java_version}. You can install it with:
              brew install --cask temurin@#{java_version}
          EOS
        end
      end

      caveat :requires_rosetta do
        next unless OnSystem.os_condition_met?(:macos)
        next if Homebrew::SimulateSystem.current_arch != :arm
        next if Hardware::CPU.rosetta_installed?

        <<~EOS
          #{cask} was built for Intel Macs and requires Rosetta 2.
          Rosetta 2 is difficult to remove. To accept the licence and install it, run:
            softwareupdate --install-rosetta --agree-to-license
        EOS
      end

      caveat :logout do
        <<~EOS
          Log out and back in to finish installing #{cask}.
        EOS
      end

      caveat :reboot do
        <<~EOS
          Restart your computer to finish installing #{cask}.
        EOS
      end

      caveat :license do |web_page|
        <<~EOS
          By installing #{cask}, you agree to the licence at:
            #{Formatter.url(web_page.to_s)}
        EOS
      end

      caveat :free_license do |web_page|
        <<~EOS
          The vendor offers a free licence for #{cask} at:
            #{Formatter.url(web_page.to_s)}
        EOS
      end

      private

      # These attrs are required as a workaround for https://github.com/sorbet/sorbet/issues/8106

      sig { returns(T::Set[Symbol]) }
      attr_reader :invoked_caveats

      sig { returns(T::Hash[T::Array[T.any(String, Symbol)], String]) }
      attr_reader :built_in_caveats
    end
  end
end
