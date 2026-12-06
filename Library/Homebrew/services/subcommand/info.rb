# typed: strict
# frozen_string_literal: true

require "abstract_subcommand"

require "services/cli"
module Homebrew
  module Cmd
    class Services < Homebrew::AbstractCommand
      class InfoSubcommand < Homebrew::AbstractSubcommand
        Context = type_member { { fixed: NilClass } }
        Targets = type_member { { fixed: T::Array[Homebrew::Services::FormulaWrapper] } }

        subcommand_args aliases: ["i"] do
          usage_banner <<~EOS
            [`sudo`] `brew services info` (<formula>|`--all`) [`--json`]:
            List all managed services for the current user (or root).
          EOS
          named_args :service
          switch "--all",
                 description: "List all managed services."
          switch "--json",
                 description: "Output as JSON."
        end

        sig { override.void }
        def run
          Homebrew::Services::Cli.check!(targets)

          output = targets.map(&:to_hash)

          if args.json?
            puts JSON.pretty_generate(output)
            return
          end

          output.each do |hash|
            puts self.class.output(hash, verbose: args.verbose?)
          end
        end

        sig { params(bool: T.nilable(T.any(String, T::Boolean))).returns(String) }
        def self.pretty_bool(bool)
          return bool.to_s if !$stdout.tty? || Homebrew::EnvConfig.no_emoji?

          if bool
            "#{Tty.bold}#{Formatter.success("✔")}#{Tty.reset}"
          else
            "#{Tty.bold}#{Formatter.error("✘")}#{Tty.reset}"
          end
        end

        sig { params(hash: T::Hash[Symbol, T.untyped], verbose: T::Boolean).returns(String) }
        def self.output(hash, verbose:)
          out = "#{Tty.bold}#{hash[:name]}#{Tty.reset} (#{hash[:service_name]})\n"
          out += "Running: #{pretty_bool(hash[:running])}\n"
          out += "Loaded: #{pretty_bool(hash[:loaded])}\n"
          out += "Schedulable: #{pretty_bool(hash[:schedulable])}\n"
          out += "User: #{hash[:user]}\n" unless hash[:pid].nil?
          out += "PID: #{hash[:pid]}\n" unless hash[:pid].nil?
          return out unless verbose

          file_status = pretty_bool(hash[:file].present?)
          out += "File: #{hash[:file]} #{file_status}\n"
          out += "Registered at login: #{pretty_bool(hash[:registered])}\n"
          out += "Command: #{hash[:command]}\n" unless hash[:command].nil?
          out += "Working directory: #{hash[:working_dir]}\n" unless hash[:working_dir].nil?
          out += "Root directory: #{hash[:root_dir]}\n" unless hash[:root_dir].nil?
          out += "Log: #{hash[:log_path]}\n" unless hash[:log_path].nil?
          out += "Error log: #{hash[:error_log_path]}\n" unless hash[:error_log_path].nil?
          out += "Interval: #{hash[:interval]}s\n" unless hash[:interval].nil?
          out += "Cron: #{hash[:cron]}\n" unless hash[:cron].nil?

          out
        end
      end
    end
  end
end
