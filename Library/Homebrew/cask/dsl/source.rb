# typed: strict
# frozen_string_literal: true

module Cask
  class DSL
    # Sets the cask's download URL.
    #
    # ### Example
    #
    # ```ruby
    # url "https://update.code.visualstudio.com/#{version}/#{arch}/stable"
    # ```
    #
    # @api public
    T::Sig::WithoutRuntime.sig {
      params(
        uri:        T.nilable(T.any(URI::Generic, String)),
        verified:   T.nilable(String),
        using:      T.nilable(T.any(T::Class[AbstractDownloadStrategy], Symbol)),
        tag:        T.nilable(String),
        branch:     T.nilable(String),
        revisions:  T.nilable(T::Hash[T.any(Symbol, String), String]),
        revision:   T.nilable(String),
        trust_cert: T.nilable(T::Boolean),
        cookies:    T.nilable(T::Hash[T.any(String, Symbol), String]),
        referer:    T.nilable(T.any(URI::Generic, String)),
        header:     T.nilable(T.any(String, T::Array[String])),
        user_agent: T.nilable(T.any(Symbol, String)),
        data:       T.nilable(T::Hash[String, String]),
        only_path:  T.nilable(String),
      ).returns(T.nilable(URL))
    }
    def url(uri = nil, verified: nil, using: nil, tag: nil, branch: nil, revisions: nil, revision: nil,
            trust_cert: nil, cookies: nil, referer: nil, header: nil, user_agent: nil, data: nil, only_path: nil)
      caller_location = caller_locations.fetch(0)
      return @url unless uri

      if verified && !@cask.loaded_from_api?
        odeprecated "the `verified` parameter in the `url` stanza", "the default URL verification behaviour"
      end

      set_unique_stanza(:url, false) do
        URL.new(uri, using:, tag:, branch:, revisions:, revision:, trust_cert:, cookies:, referer:, header:,
                user_agent:, data:, only_path:, caller_location:)
      end
    end

    # Sets the cask's container type or nested container path.
    #
    # ### Examples
    #
    # The container is a nested disk image:
    #
    # ```ruby
    # container nested: "orca-#{version}.dmg"
    # ```
    #
    # The container should not be unarchived:
    #
    # ```ruby
    # container type: :naked
    # ```
    #
    # @api public
    sig { params(nested: T.nilable(String), type: T.nilable(Symbol)).returns(T.nilable(DSL::Container)) }
    def container(nested: nil, type: nil)
      set_unique_stanza(:container, nested.nil? && type.nil?) do
        DSL::Container.new(nested:, type:)
      end
    end

    # Renames files after extraction.
    #
    # This is useful when the downloaded file has unpredictable names
    # that need to be normalized for proper artifact installation.
    #
    # ### Example
    #
    # ```ruby
    # rename "RØDECaster App*.pkg", "RØDECaster App.pkg"
    # ```
    #
    # @api public
    sig { params(from: T.nilable(String), to: T.nilable(String)).returns(T::Array[DSL::Rename]) }
    def rename(from = nil, to = nil)
      return @rename if from.nil?
      raise CaskInvalidError.new(cask, "`rename` requires both a `from` and a `to` filename") if to.nil?

      @rename << DSL::Rename.new(from, to)
    end

    # Sets the cask's version.
    #
    # ### Example
    #
    # ```ruby
    # version "1.88.1"
    # ```
    #
    # @see DSL::Version
    # @api public
    sig { params(arg: T.nilable(T.any(String, Symbol))).returns(T.nilable(DSL::Version)) }
    def version(arg = nil)
      set_unique_stanza(:version, arg.nil?) do
        if !arg.is_a?(String) && arg != :latest
          raise CaskInvalidError.new(cask, "invalid 'version' value: #{arg.inspect}")
        end

        version = DSL::Version.new(arg)
        set_no_autobump(because: :latest_version) if version.latest? && autobump?
        version
      end
    end

    # Sets the cask's download checksum.
    #
    # ### Example
    #
    # For universal or single-architecture downloads:
    #
    # ```ruby
    # sha256 "7bdb497080ffafdfd8cc94d8c62b004af1be9599e865e5555e456e2681e150ca"
    # ```
    #
    # For architecture- or OS-dependent downloads:
    #
    # ```ruby
    # sha256 arm:          "7bdb497080ffafdfd8cc94d8c62b004af1be9599e865e5555e456e2681e150ca",
    #        intel:        "b3c1c2442480a0219b9e05cf91d03385858c20f04b764ec08a3fa83d1b27e7b2",
    #        arm64_linux:  "bd766af7e692afceb727a6f88e24e6e68d9882aeb3e8348412f6c03d96537c75",
    #        x86_64_linux: "1a2aee7f1ddc999993d4d7d42a150c5e602bc17281678050b8ed79a0500cc90f"
    # ```
    #
    # @api public
    sig {
      params(
        arg:          T.nilable(T.any(String, Symbol)),
        arm:          T.nilable(String),
        intel:        T.nilable(String),
        x86_64:       T.nilable(String),
        x86_64_linux: T.nilable(String),
        arm64_linux:  T.nilable(String),
      ).returns(T.nilable(T.any(Symbol, Checksum)))
    }
    def sha256(arg = nil, arm: nil, intel: nil, x86_64: nil, x86_64_linux: nil, arm64_linux: nil)
      should_return = arg.nil? && arm.nil? && intel.nil? && x86_64.nil? && x86_64_linux.nil? && arm64_linux.nil?

      x86_64 ||= intel if intel.present? && x86_64.nil?
      set_unique_stanza(:sha256, should_return) do
        if arm.present? || x86_64.present? || x86_64_linux.present? || arm64_linux.present?
          mark_on_system_block
        end

        val = arg || on_system_conditional(
          macos: on_arch_conditional(arm:, intel: x86_64),
          linux: on_arch_conditional(arm: arm64_linux, intel: x86_64_linux),
        )
        case val
        when :no_check
          :no_check
        when String
          Checksum.new(val)
        when nil
          nil
        else
          raise CaskInvalidError.new(cask, "invalid 'sha256' value: #{val.inspect}")
        end
      end
    end
  end
end
