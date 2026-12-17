# typed: strict
# frozen_string_literal: true

require "livecheck/output/strategy"

module Homebrew
  module Livecheck
    # Human-readable and structured livecheck results.
    module Output
      extend T::Helpers

      requires_ancestor { T.class_of(Livecheck) }

      # Only the key matching the package's type (`formula`, `cask` or `resource`) is non-nil.
      StatusHash = T.type_alias do
        {
          formula:  T.nilable(String),
          cask:     T.nilable(String),
          resource: T.nilable(String),
          status:   String,
          messages: T.nilable(T::Array[String]),
          meta:     { livecheck_defined: T::Boolean, head_only: T::Boolean },
        }
      end

      sig {
        params(
          package_or_resource: T.any(Formula, Cask::Cask, Resource),
          status_str:          String,
          messages:            T.nilable(T::Array[String]),
          full_name:           T::Boolean,
        ).returns(StatusHash)
      }
      def status_hash(package_or_resource, status_str, messages = nil, full_name: false)
        {
          formula:  (formula_name(package_or_resource, full_name:) if package_or_resource.is_a?(Formula)),
          cask:     (cask_name(package_or_resource, full_name:) if package_or_resource.is_a?(Cask::Cask)),
          resource: (package_or_resource.name if package_or_resource.is_a?(Resource)),
          status:   status_str,
          messages:,
          meta:     {
            livecheck_defined: package_or_resource.livecheck_defined?,
            head_only:         package_or_resource.is_a?(Formula) && package_or_resource.head_only?,
          },
        }
      end

      sig {
        params(original_url: String, url: String, url_symbol: T.nilable(Symbol), strategy_url: T.nilable(String),
               final_url: T.nilable(String), url_options: T::Hash[Symbol, T.anything])
          .returns(T::Hash[Symbol, T.any(String, Symbol, T::Hash[Symbol, T.anything])])
      }
      def url_metadata(original_url:, url:, url_symbol:, strategy_url:, final_url:, url_options:)
        {
          symbol:    url_symbol,
          original:  original_url,
          processed: (url if url != original_url),
          strategy:  (strategy_url if strategy_url.present? && strategy_url != url),
          final:     final_url,
          options:   url_options.presence,
        }.compact
      end

      sig {
        params(package_or_resource: T.any(Formula, Cask::Cask, Resource), error: StandardError,
               json: T::Boolean, quiet: T::Boolean, debug: T::Boolean, full_name: T::Boolean,
               ambiguous_cask: T::Boolean)
          .returns(T.nilable(StatusHash))
      }
      def report_error(package_or_resource, error, json: false, quiet: false, debug: false, full_name: false,
                       ambiguous_cask: false)
        return if quiet
        return status_hash(package_or_resource, "error", [error.to_s], full_name:) if json

        name = package_or_resource_name(package_or_resource, full_name:)
        name += " (cask)" if ambiguous_cask
        onoe "#{Tty.blue}#{name}#{Tty.reset}: #{error}"
        if debug && !error.is_a?(Livecheck::Error)
          require "utils/backtrace"
          $stderr.puts Utils::Backtrace.clean(error)
        end
        nil
      end

      private

      # Formats and prints the livecheck result for a formula/cask/resource.
      sig { params(info: T::Hash[Symbol, T.untyped], verbose: T::Boolean, ambiguous_cask: T::Boolean).void }
      def print_latest_version(info, verbose: false, ambiguous_cask: false)
        package_or_resource_s = info[:resource].present? ? "  " : ""
        package_or_resource = Tty.strip_ansi((info[:formula] || info[:cask] || info[:resource]).to_s)
        package_or_resource_s += "#{Tty.blue}#{package_or_resource}#{Tty.reset}"
        package_or_resource_s += " (cask)" if ambiguous_cask
        package_or_resource_s += " (guessed)" if verbose && !info[:meta][:livecheck_defined]

        current = Tty.strip_ansi(info[:version][:current].to_s)
        current_s = if info[:version][:newer_than_upstream]
          "#{Tty.red}#{current}#{Tty.reset}"
        else
          current
        end

        latest = Tty.strip_ansi(info[:version][:latest].to_s)
        latest_s = if info[:version][:outdated]
          "#{Tty.green}#{latest}#{Tty.reset}"
        else
          latest
        end

        puts "#{package_or_resource_s}: #{current_s} ==> #{latest_s}"
      end

      # Prints the livecheck result for the resources of a given Formula.
      sig { params(info: T::Array[T::Hash[Symbol, T.untyped]], verbose: T::Boolean).void }
      def print_resources_info(info, verbose: false)
        info.each do |r_info|
          if r_info[:status]
            SkipConditions.print_skip_information(r_info)
          else
            print_latest_version(r_info, verbose:)
          end
        end
      end
    end
  end
end
