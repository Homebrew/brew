# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    sig { returns(String) }
    def default_plist_name
      canonical_plist_name
    end

    sig { returns(String) }
    def legacy_plist_name
      "homebrew.mxcl.#{@formula.name}"
    end

    sig { returns(String) }
    def canonical_plist_name
      "sh.brew.#{@formula.name}"
    end

    sig { returns(T::Array[String]) }
    def plist_names
      return [plist_name] if @plist_name_explicitly_set

      [plist_name, canonical_plist_name, legacy_plist_name].uniq
    end

    sig { returns(String) }
    def default_service_name
      canonical_service_name
    end

    sig { returns(String) }
    def legacy_service_name
      "homebrew.#{@formula.name}"
    end

    sig { returns(String) }
    def canonical_service_name
      "sh.brew.#{@formula.name}"
    end

    sig { returns(T::Array[String]) }
    def service_names
      return [service_name] if @service_name_explicitly_set

      [service_name, canonical_service_name, legacy_service_name].uniq
    end

    # A hash with the `launchd` service name on macOS and/or the `systemd`
    # service name on Linux. Homebrew generates a default name for the service
    # file if this is not present.
    #
    # @api public
    sig { params(macos: T.nilable(String), linux: T.nilable(String)).void }
    def name(macos: nil, linux: nil)
      raise TypeError, "Service#name expects at least one String" if [macos, linux].none?(String)

      if macos
        @plist_name = macos
        @plist_name_explicitly_set = true
      end
      return unless linux

      @service_name = linux
      @service_name_explicitly_set = true
    end
  end
end
