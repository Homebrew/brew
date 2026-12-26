# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    # Specifies the cask's name.
    #
    # NOTE: Multiple names can be specified.
    #
    # ### Example
    #
    # ```ruby
    # name "Visual Studio Code"
    # ```
    #
    # @api public
    sig { params(args: T.any(String, T::Array[String])).returns(T::Array[String]) }
    def name(*args)
      return @name if args.empty?

      @name.concat(args.flatten)
    end

    # Describes the cask.
    #
    # ### Example
    #
    # ```ruby
    # desc "Open-source code editor"
    # ```
    #
    # @see https://docs.brew.sh/Description-Guidelines Description Guidelines
    # @api public
    sig { params(description: T.nilable(String)).returns(T.nilable(String)) }
    def desc(description = nil)
      set_unique_stanza(:desc, description.nil?) { description }
    end

    # Sets the cask's homepage.
    #
    # ### Example
    #
    # ```ruby
    # homepage "https://code.visualstudio.com/", browsed: "2026-07-26"
    # ```
    #
    # `browsed` is the date when a human last checked the homepage in a browser.
    # Automated homepage availability audits are skipped for one year.
    #
    # @api public
    sig { override.params(url: T.nilable(String), browsed: T.nilable(String)).returns(T.nilable(String)) }
    def homepage(url = nil, browsed: nil)
      return super unless url

      set_unique_stanza(:homepage, false) { super }
    rescue ArgumentError => e
      raise CaskInvalidError.new(cask, e)
    end

    # Provide the user with cask-specific information at install time.
    #
    # @api public
    sig {
      params(
        strings: String,
        block:   T.nilable(T.proc.bind(DSL::Caveats).returns(T.nilable(T.any(Symbol, String)))),
      ).returns(T.any(String, DSL::Caveats))
    }
    def caveats(*strings, &block)
      if block
        @caveats.eval_caveats(&block)
      elsif strings.any?
        strings.each do |string|
          @caveats.eval_caveats { string }
        end
      else
        return @caveats.to_s
      end
      @caveats
    end

    sig { returns(DSL::Caveats) }
    def caveats_object = @caveats

    # Asserts that the cask artifacts auto-update.
    #
    # @api public
    sig { params(auto_updates: T.nilable(T::Boolean)).returns(T.nilable(T::Boolean)) }
    def auto_updates(auto_updates = nil)
      set_unique_stanza(:auto_updates, auto_updates.nil?) { auto_updates }
    end

    # Automatically fetch the latest version of a cask from changelogs.
    #
    # @api public
    sig { params(block: T.nilable(T.proc.bind(Livecheck).void)).returns(Livecheck) }
    def livecheck(&block)
      return @livecheck unless block

      if !@cask.allow_reassignment && livecheck_defined?
        raise CaskInvalidError.new(cask, "'livecheck' stanza may only appear once.")
      end

      configure_livecheck(@livecheck, &block)
      set_no_autobump(because: :extract_plist) if @livecheck.strategy == :extract_plist && autobump?
      @livecheck
    end

    # Excludes the cask from autobump list.
    #
    # @api public
    sig { params(because: T.any(String, Symbol)).void }
    def no_autobump!(because:)
      tap = @cask.tap
      if tap && !tap.official?
        raise CaskInvalidError.new(cask, "'no_autobump!' can only be used in official Homebrew taps.")
      end

      if !@cask.allow_reassignment && @no_autobump_defined
        raise CaskInvalidError.new(cask, "'no_autobump!' stanza may only appear once.")
      end

      set_no_autobump(because:, from_metadata: @cask.loaded_from_metadata?)
      @no_autobump_defined = true
    end

    # Declare that a cask is no longer functional or supported.
    #
    # NOTE: A warning will be shown when trying to install this cask.
    #
    # @api public
    sig {
      params(
        date:                String,
        because:             T.any(String, Symbol),
        replacement:         T.nilable(String),
        replacement_formula: T.nilable(String),
        replacement_cask:    T.nilable(String),
      ).void
    }
    def deprecate!(date:, because:, replacement: nil, replacement_formula: nil, replacement_cask: nil)
      set_deprecation(date:, because:, replacement:, replacement_formula:, replacement_cask:)
    end

    # Declare that a cask is no longer functional or supported.
    #
    # NOTE: An error will be thrown when trying to install this cask.
    #
    # @api public
    sig {
      params(
        date:                String,
        because:             T.any(String, Symbol),
        replacement:         T.nilable(String),
        replacement_formula: T.nilable(String),
        replacement_cask:    T.nilable(String),
      ).void
    }
    def disable!(date:, because:, replacement: nil, replacement_formula: nil, replacement_cask: nil)
      # odeprecate: remove this remapping when the :unsigned reason is removed
      because = :fails_gatekeeper_check if because == :unsigned

      set_disable(date:, because:, replacement:, replacement_formula:, replacement_cask:)
    end
  end
end
