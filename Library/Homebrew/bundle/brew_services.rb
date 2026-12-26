# typed: strict
# frozen_string_literal: true

require "services/system"
require "utils/output"
require "bundle/brew"
require "bundle/dsl"

module Homebrew
  module Bundle
    class Brew
      class Services < Homebrew::Bundle::Brew
        extend Utils::Output::Mixin

        sig { override.void }
        def self.reset!
          @started_services = T.let(nil, T.nilable(T::Array[String]))
        end

        # Action methods that return a success/failure boolean, not predicate methods.
        # rubocop:disable Naming/PredicateMethod
        sig { params(name: String, keep: T::Boolean, verbose: T::Boolean).returns(T::Boolean) }
        def self.stop(name, keep: false, verbose: false)
          return true unless started?(name)

          args = ["services", "stop", name]
          args << "--keep" if keep
          return false unless Bundle.brew(*args, verbose:)

          started_services.delete(name)
          true
        end

        sig { params(name: String, file: T.nilable(String), verbose: T::Boolean).returns(T::Boolean) }
        def self.start(name, file: nil, verbose: false)
          args = ["services", "start", name]
          args << "--file=#{file}" if file
          return false unless Bundle.brew(*args, verbose:)

          started_services << name
          true
        end

        sig { params(name: String, file: T.nilable(T.any(Pathname, String)), verbose: T::Boolean).returns(T::Boolean) }
        def self.run(name, file: nil, verbose: false)
          args = ["services", "run", name]
          args << "--file=#{file}" if file
          return false unless Bundle.brew(*args, verbose:)

          started_services << name
          true
        end

        sig { params(name: String, file: T.nilable(String), verbose: T::Boolean).returns(T::Boolean) }
        def self.restart(name, file: nil, verbose: false)
          args = ["services", "restart", name]
          args << "--file=#{file}" if file
          return false unless Bundle.brew(*args, verbose:)

          started_services << name
          true
        end
        # rubocop:enable Naming/PredicateMethod

        sig { params(name: String).returns(T::Boolean) }
        def self.started?(name)
          started_services.include? name
        end

        sig { returns(T::Array[String]) }
        def self.started_services_without_daemon_manager
          odie Homebrew::Services::System::MISSING_DAEMON_MANAGER_EXCEPTION_MESSAGE
        end

        sig { returns(T::Array[String]) }
        def self.started_services
          @started_services ||= if !Homebrew::Services::System.launchctl? && !Homebrew::Services::System.systemctl?
            started_services_without_daemon_manager
          else
            states_to_skip = %w[stopped none]

            services_list = JSON.parse(Utils.safe_popen_read(HOMEBREW_BREW_FILE, "services", "list", "--json"))
            services_list.filter_map do |hash|
              hash.fetch("name") if states_to_skip.exclude?(hash.fetch("status"))
            end
          end
        end

        sig { params(formula: Formula, prefix: Pathname).returns(T.nilable(Pathname)) }
        def self.service_file_for(formula, prefix)
          service_files = if Homebrew::Services::System.launchctl?
            formula.plist_names.map { |name| prefix/"#{name}.plist" }
          else
            formula.service_names.map { |name| prefix/"#{name}.service" }
          end

          service_files.find(&:file?)
        end

        sig { params(name: String).returns(T.nilable(Pathname)) }
        def self.versioned_service_file(name)
          env_version = Bundle.formula_versions_from_env(name)
          return if env_version.nil?

          formula = Formula[name]
          prefix = formula.rack/env_version
          return unless prefix.directory?

          service_file_for(formula, prefix)
        end
      end

      require_relative "brew_services/status"
    end
  end
end

require "extend/os/bundle/brew_services"
