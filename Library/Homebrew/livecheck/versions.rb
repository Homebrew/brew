# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Packages use the first matching URL. Resources can try further URLs after an error.
    sig {
      params(package: T.any(Formula, Cask::Cask, Resource), reference_package: T.nilable(T.any(Formula, Cask::Cask)),
             formula_latest: T.nilable(String), json: T::Boolean, full_name: T::Boolean, quiet: T::Boolean,
             debug: T::Boolean, verbose: T::Boolean,
             _block: T.proc.params(matches: T::Hash[String, Version], meta: T::Hash[Symbol, T.anything],
                                   registry: T::Hash[Symbol, T.anything]).void)
        .returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def self.find_versions(package, reference_package: nil, formula_latest: nil, json: false,
                           full_name: false, quiet: false, debug: false, verbose: false, &_block)
      livecheck = package.livecheck
      reference = reference_package&.livecheck
      source = reference_package || package
      options = reference&.options&.merge(livecheck.options) || livecheck.options.deep_dup
      url_options = options.url_options.compact
      url_spec = livecheck.url || reference&.url
      regex = livecheck.regex || reference&.regex
      livecheck_strategy = livecheck.strategy || reference&.strategy
      strategy_block = livecheck.strategy_block || reference&.strategy_block
      parent = package.is_a?(Resource) && livecheck.formula == :parent
      url_string = livecheck_url_to_string(url_spec, source) if url_spec
      urls = [url_string] if url_string
      urls = ["None"] if parent
      urls ||= checkable_urls(source)
      checked_urls = []
      cask = package if package.is_a?(Cask::Cask)
      url_symbol = url_spec if url_spec.is_a?(Symbol) && url_string
      strategy_options = {
        livecheck_strategy:, regex_provided: regex.present?, block_provided: strategy_block.present?
      }

      remaining_urls = urls.dup
      while (original_url = remaining_urls.shift)
        begin
          url = formula_latest ? original_url.gsub(Constants::LATEST_VERSION, formula_latest) : original_url
          next if checked_urls.include?(url)

          strategies = Strategy.from_url(url, **strategy_options)
          strategy = Strategy.from_symbol(livecheck_strategy) || strategies.first
          next if !strategy && !parent

          strategy_name = livecheck_strategy_names(strategy) if strategy
          if strategy.respond_to?(:preprocess_url)
            url = strategy.preprocess_url(url)
            next if checked_urls.include?(url)
          end

          if debug
            print_strategy_info(original_url:, url:, url_spec:, url_options:, strategies:, strategy:, regex:,
                                verbose:)
          end
          if parent && package.is_a?(Resource)
            owner = package.owner || raise("Resource owner is nil")

            formula = owner.is_a?(Formula) ? formula_name(owner, full_name:) : owner.name
            puts "Formula Ref:      #{formula} (parent)" if debug
          end

          if livecheck_strategy.present? && url_spec.blank? &&
             strategy.method(:find_versions).parameters.include?([:keyreq, :url])
            odebug "#{strategy_name} strategy requires a URL"
            next
          elsif livecheck_strategy && livecheck_strategy != :page_match && strategies.exclude?(strategy)
            odebug "#{strategy_name} strategy does not apply to this URL"
            next
          end

          if !source.is_a?(Resource) && options.homebrew_curl.nil? &&
             %w[PageMatch HeaderMatch].include?(strategy_name) && use_homebrew_curl?(source, url)
            options.homebrew_curl = true
          end
          puts "Homebrew curl?:   Yes" if debug && options.homebrew_curl

          data = if parent && formula_latest
            { matches: { formula_latest => Version.new(formula_latest) }, cached: true }
          else
            # Third-party strategies may accept only a subset of the arguments.
            args = { cask:, url:, regex:, options: }.slice(*livecheck_find_versions_parameters(strategy)).compact
            strategy.find_versions(**args, &strategy_block)
          end
          checked_urls << url
          matches, messages = data.values_at(:matches, :messages)
          if messages.is_a?(Array) && matches.blank?
            puts messages unless json
            next if remaining_urls.present?

            return status_hash(package, "error", messages, full_name: full_name && !package.is_a?(Resource))
          end

          if debug
            print_strategy_result(url:, regex:, strategy_url: data[:url], final_url: data[:final_url],
                                  strategy_regex: data[:regex], cached: data[:cached])
          end
          filter_unstable_versions!(matches, livecheck_defined: package.livecheck_defined?)
          next if matches.blank?

          print_matches(matches, verbose:) if debug

          meta = {}
          registry = {}
          if package.is_a?(Resource) || (json && verbose)
            meta = strategy_metadata(data, strategy_name:, strategies:, original_url:, url:,
                                     url_symbol:, url_options:, formula:)
            if %w[Crate Pypi].include?(strategy_name)
              registry = data.slice(:content)
              registry[:releases] = data[:releases].select { |_, _, match| matches.key?(match) } if data[:releases]
            elsif strategy_block && data[:content] && %w[Npm RubyGems].include?(strategy_name)
              registry[:registry_latest] = Strategy::Json.parse_json(data[:content])["version"]
            end
          end
          yield matches, meta, registry
        rescue => e
          raise unless package.is_a?(Resource)

          Homebrew.failed = true
          error = report_error(package, e, json:, quiet: quiet && !json, debug:)
          return error if error && remaining_urls.empty?
        end
      end
      nil
    end
    private_class_method :find_versions
  end
end
