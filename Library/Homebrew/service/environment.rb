# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # Hash of variables to set.
    #
    # @api public
    sig { params(variables: T::Hash[Symbol, T.any(Pathname, String)]).returns(T.nilable(T::Hash[Symbol, String])) }
    def environment_variables(variables = {})
      @environment_variables = variables.transform_values(&:to_s)
    end

    # Returns the effective environment variables with user overrides merged
    # in from `$HOMEBREW_USER_CONFIG_HOME/services/<formula>.env`.  User
    # overrides take precedence over formula-defined variables.
    sig { returns(T::Hash[Symbol, String]) }
    def effective_environment_variables
      env_vars = @environment_variables.dup

      env_file = Pathname.new("#{ENV.fetch("HOMEBREW_USER_CONFIG_HOME")}/services/#{@formula.name}.env")
      return env_vars unless env_file.file?

      # User env overrides are not supported for root services.
      # `sudo -E` can preserve a caller-controlled HOME, and TOCTOU
      # between symlink resolution, permission checks, and reading makes
      # it impossible to safely validate a user-owned override file when
      # generating a root service definition.
      if Process.euid.zero?
        opoo "Skipping #{env_file}: user env overrides are not supported for root services."
        return env_vars
      end

      if env_file.world_writable?
        opoo "Skipping #{env_file}: file is world-writable."
        return env_vars
      end

      if env_file.stat.mode.anybits?(020)
        opoo "Skipping #{env_file}: file is group-writable."
        return env_vars
      end

      # Read each line, strip whitespace, and remove blank lines and
      # comments (lines starting with `#`). Then parse remaining lines
      # as KEY=value pairs, warning on lines missing a `=` separator.
      overrides = env_file.each_line
                          .map(&:strip)
                          .reject { |line| line.empty? || line.start_with?("#") }
                          .each_with_object({}) do |line, hash|
                            key, value = line.split("=", 2)
                            if key.blank? || value.nil?
                              opoo "Skipping invalid line in #{env_file}: #{line}"
                              next
                            end

                            hash[key.strip] = value.strip
                          end

      overrides.each { |key, value| env_vars[key.to_sym] = value }

      env_vars
    end

    # Default scheduling priority (nice level), from `-20` highest to `19`
    # lowest. **Note:** Negative nice values (higher priority) require
    # `require_root: true` to be set.
    #
    # @api public
    sig { params(value: T.nilable(Integer)).returns(T.nilable(Integer)) }
    def nice(value = nil)
      return @nice if value.nil?

      raise TypeError, "Service#nice value should be in #{NICE_RANGE}" unless NICE_RANGE.cover?(value)

      @nice = value
    end

    # @api internal
    sig { returns(String) }
    def std_service_path_env
      "#{HOMEBREW_PREFIX}/bin:#{HOMEBREW_PREFIX}/sbin:/usr/bin:/bin:/usr/sbin:/sbin"
    end

    sig { params(path: T.nilable(String)).returns(T.nilable(Pathname)) }
    def path_dir(path)
      return if path.blank?
      return unless path.start_with?("/", "~")

      Pathname.new(File.expand_path(path))
    end

    sig { params(path: T.nilable(String)).returns(T.nilable(Pathname)) }
    def path_parent_dir(path)
      path_dir(path)&.dirname
    end
  end
end
