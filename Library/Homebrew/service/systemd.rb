# typed: strict
# frozen_string_literal: true

module Homebrew
  class Service
    # Returns a `String` systemd unit.
    sig { returns(String) }
    def to_systemd_unit
      # command needs to be first because it initializes all other values
      cmd = command.map { |arg| Utils::Service.systemd_quote(arg) }
                   .join(" ")

      options = []
      service_type = if @launch_only_once == true
        "oneshot"
      else
        "simple"
      end
      options << "Type=#{service_type}"
      options << "ExecStart=#{cmd}"

      add_restart_options(options)
      options << "RestartSec=#{restart_delay}" if @restart_delay.present?
      options << "TimeoutStopSec=#{@stop_timeout}" if @stop_timeout.present?
      options << "Nice=#{@nice}" if @nice.present?
      options << "WorkingDirectory=#{File.expand_path(@working_dir)}" if @working_dir.present?
      options << "RootDirectory=#{File.expand_path(@root_dir)}" if @root_dir.present?
      options << "StandardInput=file:#{File.expand_path(@input_path)}" if @input_path.present?
      options << "StandardOutput=append:#{File.expand_path(@log_path)}" if @log_path.present?
      options << "StandardError=append:#{File.expand_path(@error_log_path)}" if @error_log_path.present?
      effective_environment_variables.each do |key, value|
        options << "Environment=\"#{key}=#{value}\""
      end

      <<~SYSTEMD
        [Unit]
        Description=Homebrew generated unit for #{@formula.name}

        [Install]
        WantedBy=default.target

        [Service]
        #{options.join("\n")}
      SYSTEMD
    end

    sig { params(cron_weekday: T.nilable(T.any(Integer, String))).returns(String) }
    def cron_weekday_to_systemd_weekday(cron_weekday)
      if cron_weekday != "*" &&
         (weekday_number = cron_weekday&.to_i) &&
         (0..7).cover?(weekday_number)
        weekday = Date::ABBR_DAYNAMES[weekday_number % 7]
        "#{weekday} "
      else
        ""
      end
    end

    # Returns a `String` systemd unit timer.
    sig { returns(String) }
    def to_systemd_timer
      unit = "#{service_name}.service"
      install = ["WantedBy=timers.target"]
      options = []
      options << "Persistent=true" if @run_type == RUN_TYPE_CRON
      if @run_type == RUN_TYPE_INTERVAL
        # OnUnitActiveSec needs an initial service start after each boot.
        install << "Also=#{unit}"
        options << "OnUnitActiveSec=#{@interval}"
      end

      if @run_type == RUN_TYPE_CRON
        minutes = if @cron[:Minute] == "*"
          "*"
        else
          format("%02d", @cron[:Minute])
        end
        hours = if @cron[:Hour] == "*"
          "*"
        else
          format("%02d", @cron[:Hour])
        end
        options << "OnCalendar=#{cron_weekday_to_systemd_weekday(@cron[:Weekday])}" \
                   "*-#{@cron[:Month]}-#{@cron[:Day]} #{hours}:#{minutes}:00"
      end

      <<~SYSTEMD
        [Unit]
        Description=Homebrew generated timer for #{@formula.name}

        [Install]
        #{install.join("\n")}

        [Timer]
        Unit=#{unit}
        #{options.join("\n")}
      SYSTEMD
    end

    private

    sig { params(options: T::Array[String]).void }
    def add_restart_options(options)
      return if @keep_alive.blank?

      if @keep_alive[:always].present? || @keep_alive[:crashed].present?
        # Use on-failure instead of always to allow manual stops via systemctl
        options << "Restart=on-failure"
      elsif @keep_alive.key?(:successful_exit)
        restart_policy = @keep_alive[:successful_exit] ? "on-success" : "on-failure"
        options << "Restart=#{restart_policy}"
      end
    end
  end
end
