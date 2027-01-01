# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # Prepare the service hash for inclusion in the formula API JSON.
    sig { returns(T::Hash[Symbol, T.untyped]) }
    def to_hash
      name_params = {
        macos: (plist_name if @plist_name_explicitly_set),
        linux: (service_name if @service_name_explicitly_set),
      }.compact

      return { name: name_params }.compact_blank if @run_params.blank?

      cron_string = if @cron.present?
        [:Minute, :Hour, :Day, :Month, :Weekday]
          .filter_map { |key| @cron[key].to_s.presence }
          .join(" ")
      end

      sockets_var = unless @sockets.empty?
        @sockets.transform_values { |info| "#{info[:type]}://#{info[:host]}:#{info[:port]}" }
                .then do |sockets_hash|
                  # TODO: Remove this code when all users are running on versions of Homebrew
                  #       that can process sockets hashes (this commit or later).
                  if sockets_hash.size == 1 && sockets_hash.key?(:listeners)
                    # When original #sockets argument was a string: `sockets "tcp://127.0.0.1:80"`
                    sockets_hash.fetch(:listeners)
                  else
                    # When original #sockets argument was a hash: `sockets http: "tcp://0.0.0.0:80"`
                    sockets_hash
                  end
                end
      end

      hash = {
        name:                  name_params.presence,
        run:                   @run_params,
        run_type:              @run_type,
        interval:              @interval,
        cron:                  cron_string.presence,
        keep_alive:            @keep_alive,
        launch_only_once:      @launch_only_once,
        require_root:          @require_root,
        environment_variables: @environment_variables.presence,
        working_dir:           @working_dir,
        root_dir:              @root_dir,
        input_path:            @input_path,
        log_path:              @log_path,
        error_log_path:        @error_log_path,
        restart_delay:         @restart_delay,
        throttle_interval:     @throttle_interval,
        stop_timeout:          @stop_timeout,
        nice:                  @nice,
        process_type:          @process_type,
        macos_legacy_timers:   @macos_legacy_timers,
        sockets:               sockets_var,
      }.compact_blank
      hash[:run_at_load] = false unless @run_at_load
      hash
    end

    # Turn the service API hash values back into what is expected by the formula DSL.
    sig { params(api_hash: T::Hash[String, T.untyped]).returns(T::Hash[Symbol, T.untyped]) }
    def self.from_hash(api_hash)
      hash = {}
      hash[:name] = api_hash["name"].transform_keys(&:to_sym) if api_hash.key?("name")

      # The service hash might not have a "run" command if it only documents
      # an existing service file with the "name" command.
      return hash unless api_hash.key?("run")

      run = api_hash["run"]
      hash[:run] = case run
      when Hash
        run.to_h { |key, value| [key.to_sym, expand_run_command(value)] }
      when String, Pathname, Array
        expand_run_command(run)
      else
        raise ArgumentError, "Unexpected run command: #{run}"
      end

      if api_hash.key?("environment_variables")
        hash[:environment_variables] = api_hash["environment_variables"].to_h do |key, value|
          [key.to_sym, replace_placeholders(value)]
        end
      end

      %w[run_type process_type].each do |key|
        next unless (value = api_hash[key])

        hash[key.to_sym] = value.to_sym
      end

      %w[working_dir root_dir input_path log_path error_log_path].each do |key|
        next unless (value = api_hash[key])

        hash[key.to_sym] = replace_placeholders(value)
      end

      load_service_options(api_hash, hash)
    end

    sig {
      params(api_hash: T::Hash[String, T.untyped], hash: T::Hash[Symbol, T.untyped])
        .returns(T::Hash[Symbol, T.untyped])
    }
    private_class_method def self.load_service_options(api_hash, hash)
      %w[interval cron run_at_load launch_only_once require_root restart_delay throttle_interval stop_timeout nice
         macos_legacy_timers].each do |key|
        next if (value = api_hash[key]).nil?

        hash[key.to_sym] = value
      end

      %w[sockets keep_alive].each do |key|
        next unless (value = api_hash[key])

        hash[key.to_sym] = if value.is_a?(Hash)
          value.transform_keys(&:to_sym)
        else
          value
        end
      end

      hash
    end

    sig {
      params(command: T.any(String, Pathname, T::Array[T.any(String, Pathname)]))
        .returns(T.any(String, T::Array[String]))
    }
    private_class_method def self.expand_run_command(command)
      return command.map { replace_placeholders(it) } if command.is_a?(Array)

      replace_placeholders(command)
    end

    # Replace API path placeholders with local paths.
    sig { params(string: T.any(String, Pathname)).returns(String) }
    def self.replace_placeholders(string)
      string.to_s
            .gsub(HOMEBREW_PREFIX_PLACEHOLDER, HOMEBREW_PREFIX.to_s)
            .gsub(HOMEBREW_CELLAR_PLACEHOLDER, HOMEBREW_CELLAR.to_s)
            .gsub(HOMEBREW_HOME_PLACEHOLDER, Dir.home)
    end
  end
end
