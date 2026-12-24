# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    # Sets the cask's architecture strings.
    #
    # ### Example
    #
    # ```ruby
    # arch arm: "darwin-arm64", intel: "darwin"
    # ```
    #
    # @api public
    sig { params(arm: T.nilable(String), intel: T.nilable(String)).returns(T.nilable(String)) }
    def arch(arm: nil, intel: nil)
      should_return = arm.nil? && intel.nil?

      set_unique_stanza(:arch, should_return) do
        on_arch_conditional(arm:, intel:)
      end
    end

    # Sets the cask's os strings.
    #
    # ### Example
    #
    # ```ruby
    # os macos: "darwin", linux: "tux"
    # ```
    #
    # @api public
    sig {
      params(
        macos: T.nilable(String),
        linux: T.nilable(String),
      ).returns(T.nilable(String))
    }
    def os(macos: nil, linux: nil)
      should_return = macos.nil? && linux.nil?

      set_unique_stanza(:os, should_return) do
        mark_on_system_block(os: true)

        on_system_conditional(macos:, linux:)
      end
    end

    # Declare dependencies and requirements for a cask.
    #
    # NOTE: Multiple dependencies can be specified.
    #
    # @api public
    sig {
      params(
        arg:    T.nilable(Symbol),
        # Sorbet checks the `T::Hash` that `CaskLoader` splats here against the value type as a whole.
        kwargs: T.untyped, # rubocop:disable Homebrew/NoUntypedKeywordRest
      ).returns(DSL::DependsOn)
    }
    def depends_on(arg = nil, **kwargs)
      @depends_on_set_in_block = true if in_on_system_block?
      if arg == :macos
        if kwargs.key?(:macos) || kwargs.key?(:maximum_macos)
          raise CaskInvalidError.new(cask, "`depends_on :macos` cannot be combined with another macOS `depends_on`")
        end

        kwargs[:macos] = :any
      elsif arg == :linux
        kwargs[:linux] = :any
      elsif arg
        raise CaskInvalidError.new(cask, "invalid 'depends_on' value: #{arg.inspect}")
      end
      return @depends_on if kwargs.empty?

      begin
        # Only OS blocks scope a dependency to one OS: `on_arm`/`on_intel`
        # blocks are evaluated on every OS, so a macOS dependency inside one
        # applies everywhere and marks the cask macOS-only.
        @depends_on.load(kwargs, set_in_block: in_on_system_block?, os_scoped: in_on_os_block?)
      rescue RuntimeError, ArgumentError => e
        raise CaskInvalidError.new(cask, e)
      end
      @depends_on
    end

    # Declare conflicts that keep a cask from installing or working correctly.
    #
    # NOTE: Multiple `conflicts_with` stanzas can be specified; they are merged.
    #
    # @api public
    sig { params(kwargs: T.anything).returns(T.nilable(DSL::ConflictsWith)) }
    def conflicts_with(**kwargs)
      return @conflicts_with if kwargs.empty?

      new_conflicts = DSL::ConflictsWith.new(**kwargs)
      @conflicts_with = @conflicts_with&.merge!(new_conflicts) || new_conflicts
    rescue CaskInvalidError
      raise
    rescue => e
      raise CaskInvalidError.new(cask, "'conflicts_with' stanza failed with: #{e}")
    end

    sig { returns(T.nilable(MacOSVersion)) }
    def os_version
      nil
    end
  end
end
