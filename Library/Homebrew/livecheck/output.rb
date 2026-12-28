# typed: strict
# frozen_string_literal: true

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

      sig {
        params(data: T::Hash[Symbol, Object], strategy_name: T.nilable(String),
               strategies: T::Array[T::Class[Strategic]],
               original_url: String, url: String, url_symbol: T.nilable(Symbol),
               url_options: T::Hash[Symbol, T.anything], formula: T.nilable(String))
          .returns(T::Hash[Symbol, T.anything])
      }
      def strategy_metadata(data, strategy_name:, strategies:, original_url:, url:, url_symbol: nil, url_options: {},
                            formula: nil)
        meta = {}
        meta[:references] = [{ formula:, symbol: :parent }] if formula
        if url != "None"
          strategy_url = data[:url]
          final_url = data[:final_url]
          meta[:url] = url_metadata(original_url:, url:, url_symbol:, url_options:,
                                    strategy_url: (strategy_url if strategy_url.is_a?(String)),
                                    final_url: (final_url if final_url.is_a?(String)))
        end
        meta[:strategy] = strategy_name if strategy_name
        meta[:strategies] = strategies.map { |s| Livecheck.livecheck_strategy_names(s) } if strategies.present?
        meta[:regex] = data[:regex].inspect if data[:regex].present?
        meta[:cached] = true if data[:cached] == true
        meta
      end

      sig {
        params(url: String, regex: T.nilable(Regexp), strategy_url: T.nilable(String), final_url: T.nilable(String),
               strategy_regex: T.nilable(Regexp), cached: T.nilable(T::Boolean)).void
      }
      def print_strategy_result(url:, regex:, strategy_url:, final_url:, strategy_regex:, cached:)
        puts "URL (strategy):   #{strategy_url}" if strategy_url.present? && strategy_url != url
        puts "URL (final):      #{final_url}" if final_url.present?
        puts "Regex (strategy): #{strategy_regex.inspect}" if strategy_regex.present? && strategy_regex != regex
        puts "Cached?:          Yes" if cached == true
      end
      private :print_strategy_result

      sig {
        params(original_url: String, url: String, url_spec: T.nilable(T.any(String, Symbol)),
               url_options: T::Hash[Symbol, T.anything], strategies: T::Array[T::Class[Strategic]],
               strategy: T.nilable(T::Class[Strategic]), regex: T.nilable(Regexp), verbose: T::Boolean).void
      }
      def print_strategy_info(original_url:, url:, url_spec:, url_options:, strategies:, strategy:, regex:,
                              verbose:)
        puts
        if url_spec.is_a?(Symbol)
          # This assumes the URL symbol will fit within the available space.
          puts "URL (#{url_spec}):".ljust(18, " ") + original_url
        elsif original_url.present? && original_url != "None"
          puts "URL:              #{original_url}"
        end
        puts "URL (processed):  #{url}" if url != original_url
        puts "URL Options:      #{url_options}" if url_options.present?
        if strategies.present? && verbose
          strategy_names = strategies.map { |s| livecheck_strategy_names(s) }.join(", ")
          puts "Strategies:       #{strategy_names}"
        end
        puts "Strategy:         #{livecheck_strategy_names(strategy)}" if strategy
        puts "Regex:            #{regex.inspect}" if regex.present?
      end
      private :print_strategy_info

      sig { params(matches: T::Hash[String, Version], verbose: T::Boolean, heading: String).void }
      def print_matches(matches, verbose:, heading: "Matched Versions")
        puts
        puts "#{heading}:"
        if verbose
          matches.each do |match, version|
            puts Tty.strip_ansi("#{match} => #{version.inspect}")
          end
        elsif matches.present?
          puts Tty.strip_ansi(matches.values.join(", "))
        end
      end
      private :print_matches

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
