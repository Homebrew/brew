# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # Sets contexts in which the service will keep the process running.
    #
    # @api public
    sig {
      params(value: T.nilable(T.any(T::Boolean, T::Hash[Symbol, T.untyped])))
        .returns(T.nilable(T::Hash[Symbol, T.untyped]))
    }
    def keep_alive(value = nil)
      case value
      when nil
        @keep_alive
      when true, false
        @keep_alive = { always: value }
      when Hash
        unless (value.keys - KEEP_ALIVE_KEYS).empty?
          raise TypeError, "Service#keep_alive only allows: #{KEEP_ALIVE_KEYS}"
        end

        @keep_alive = value
      end
    end

    # Whether the service requires root access. If true, Homebrew hints at using
    # `sudo` on various occasions, but does not enforce it.
    #
    # @api public
    sig { params(value: T.nilable(T::Boolean)).returns(T::Boolean) }
    def require_root(value = nil)
      if value.nil?
        @require_root
      else
        @require_root = value
      end
    end

    # Returns a `Boolean` describing if a service requires root access.
    sig { returns(T::Boolean) }
    def requires_root?
      @require_root.present? && @require_root == true
    end

    # Whether the command should run when the service is loaded.
    #
    # @api public
    sig { params(value: T.nilable(T::Boolean)).returns(T.nilable(T::Boolean)) }
    def run_at_load(value = nil)
      if value.nil?
        @run_at_load
      else
        @run_at_load = value
      end
    end

    # Socket that is created as an access point to the service.
    #
    # @api public
    sig {
      params(value: T.nilable(T.any(String, T::Hash[Symbol, String])))
        .returns(T::Hash[Symbol, T::Hash[Symbol, String]])
    }
    def sockets(value = nil)
      return @sockets if value.nil?

      value_hash = value.is_a?(String) ? { listeners: value } : value

      @sockets = value_hash.transform_values do |socket_string|
        match = socket_string.match(SOCKET_STRING_REGEX)
        host, port, type = match.values_at(:host, :port, :type) if match
        if host.nil? || port.nil? || type.nil?
          raise TypeError, "Service#sockets a formatted socket definition as <type>://<host>:<port>"
        end

        require "ipaddr"
        begin
          IPAddr.new(host)
        rescue IPAddr::InvalidAddressError
          raise TypeError, "Service#sockets expects a valid ipv4 or ipv6 host address"
        end

        { host:, port:, type: }
      end
    end

    # Returns a `Boolean` describing if a service is set to be kept alive.
    sig { returns(T::Boolean) }
    def keep_alive?
      !@keep_alive.empty? && @keep_alive[:always] != false
    end

    # Whether the command should only run once.
    #
    # @api public
    sig { params(value: T.nilable(T::Boolean)).returns(T::Boolean) }
    def launch_only_once(value = nil)
      if value.nil?
        @launch_only_once
      else
        @launch_only_once = value
      end
    end

    # Number of seconds to delay before restarting a process.
    #
    # @api public
    sig { params(value: T.nilable(Integer)).returns(T.nilable(Integer)) }
    def restart_delay(value = nil)
      if value
        @restart_delay = value
      else
        @restart_delay
      end
    end

    # Minimum seconds to wait before invocations (macOS default is `10`).
    #
    # @api public
    sig { params(value: T.nilable(Integer)).returns(T.nilable(Integer)) }
    def throttle_interval(value = nil)
      return @throttle_interval if value.nil?

      @throttle_interval = value
    end

    # Number of seconds to wait before forcibly stopping a process.
    #
    # @api public
    sig { params(value: T.nilable(Integer)).returns(T.nilable(Integer)) }
    def stop_timeout(value = nil)
      return @stop_timeout if value.nil?

      raise TypeError, "Service#stop_timeout must be a non-negative integer" if value.negative?

      @stop_timeout = value
    end
  end
end
