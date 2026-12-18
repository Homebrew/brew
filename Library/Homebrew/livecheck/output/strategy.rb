# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    module Output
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
    end
  end
end
