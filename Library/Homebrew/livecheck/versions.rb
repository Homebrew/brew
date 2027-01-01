# typed: strict
# frozen_string_literal: true

module Homebrew
  module Livecheck
    # Check an explicitly requested strategy against the URL and its available strategies.
    sig {
      params(strategy: T.nilable(T::Class[T.anything]), strategies: T::Array[T::Class[T.anything]],
             requested: T.nilable(Symbol), url_spec: T.nilable(T.any(Symbol, String))).returns(T::Boolean)
    }
    def self.strategy_applicable?(strategy, strategies, requested, url_spec:)
      return true unless requested
      return false unless strategy

      if url_spec.blank? && strategy.method(:find_versions).parameters.include?([:keyreq, :url])
        odebug "#{livecheck_strategy_names(strategy)} strategy requires a URL"
        return false
      end
      return true if requested == :page_match || strategies.include?(strategy)

      odebug "#{livecheck_strategy_names(strategy)} strategy does not apply to this URL"
      false
    end

    sig {
      params(source: T.any(Formula, Cask::Cask, Resource), package: T.any(Formula, Cask::Cask, Resource),
             reference: T.nilable(::Livecheck))
        .returns([Options, T.nilable(T.any(Symbol, String)), T::Array[String], T.nilable(Symbol),
                  T.nilable(Resource), T.nilable(Cask::Cask)])
    }
    def self.version_sources(source, package, reference)
      livecheck = package.livecheck
      parent = package if package.is_a?(Resource) && livecheck.formula == :parent
      options = reference ? reference.options.merge(livecheck.options) : livecheck.options.deep_dup
      url_spec = livecheck.url || reference&.url
      url = livecheck_url_to_string(url_spec, source) if url_spec
      urls = if parent
        ["None"]
      elsif url
        [url]
      else
        checkable_urls(source).dup
      end
      url_symbol = url_spec if url_spec.is_a?(Symbol)
      cask = package if package.is_a?(Cask::Cask)
      [options, url_spec, urls, url_symbol, parent, cask]
    end
    private_class_method :version_sources

    sig { params(resource: T.nilable(Resource), full_name: T::Boolean, debug: T::Boolean).returns(T.nilable(String)) }
    def self.parent_formula_name(resource, full_name:, debug:)
      return unless resource

      owner = resource.owner || raise("Resource owner is nil")
      name = owner.is_a?(Formula) ? formula_name(owner, full_name:) : owner.name
      puts "Formula Ref:      #{name} (parent)" if debug
      name
    end
    private_class_method :parent_formula_name

    # Packages use the first matching URL. Resources can try further URLs after an error.
    sig {
      params(package: T.any(Formula, Cask::Cask, Resource), source: T.any(Formula, Cask::Cask, Resource),
             reference: T.nilable(::Livecheck),
             formula_latest: T.nilable(String), json: T::Boolean, full_name: T::Boolean, quiet: T::Boolean,
             debug: T::Boolean, verbose: T::Boolean, include_meta: T::Boolean,
             _block: T.proc.params(matches: T::Hash[String, Version], meta: T::Hash[Symbol, T.anything],
                                   registry: T::Hash[Symbol, T.anything]).void)
        .returns(T.nilable(T::Hash[Symbol, T.anything]))
    }
    def self.find_versions(package, source: package, reference: nil, formula_latest: nil, json: false,
                           full_name: false, quiet: false, debug: false, verbose: false, include_meta: true, &_block)
      livecheck = package.livecheck
      options, url_spec, remaining_urls, url_symbol, parent, cask = version_sources(source, package, reference)
      url_options = options.url_options.compact
      regex, strategy_block, livecheck_strategy = matching_options(livecheck, reference)
      checked_urls = []
      while (original_url = remaining_urls.shift)
        begin
          candidate = url_strategies(original_url, checked_urls, formula_latest:, livecheck_strategy:, regex:,
                                     strategy_block:)
          next unless candidate

          url, strategies = candidate
          resolved = resolve_strategy(url, strategies, livecheck_strategy, parent, checked_urls)
          next unless resolved

          url, strategy, strategy_name = resolved

          if debug
            print_strategy_info(original_url:, url:, url_spec:, url_options:, strategies:, strategy:, regex:,
                                verbose:)
          end
          formula = parent_formula_name(parent, full_name:, debug:)

          next unless strategy_applicable?(strategy, strategies, livecheck_strategy, url_spec:)

          configure_curl(options, source, url, strategy_name, debug:)

          data = parent_version_data(parent, formula_latest) || begin
            # Third-party strategies may accept only a subset of the arguments.
            args = { cask:, url:, regex:, options: }.slice(*livecheck_find_versions_parameters(strategy)).compact
            strategy.find_versions(**args, &strategy_block)
          end
          checked_urls << url
          matches, messages = data.values_at(:matches, :messages)
          if (errors = strategy_error_messages(messages, matches, json:))
            next if remaining_urls.present?

            return status_hash(package, "error", errors, full_name:)
          end

          if debug
            print_strategy_result(url:, regex:, strategy_url: data[:url], final_url: data[:final_url],
                                  strategy_regex: data[:regex], cached: data[:cached])
          end
          next unless filter_matches!(matches, livecheck_defined: package.livecheck_defined?, debug:, verbose:)

          meta = {}
          registry = {}
          if include_meta
            meta = strategy_metadata(data, strategy_name:, strategies:, original_url:, url:,
                                     url_symbol:, url_options:, formula:)
            registry = registry_metadata(strategy_name, data, matches, custom_block: !strategy_block.nil?)
          end
          yield matches, meta, registry
        rescue => e
          error = resource_error(package, e, json:, quiet:, debug:, remaining_urls:)
          return error if error
        end
      end
      nil
    end
    private_class_method :find_versions

    sig {
      params(url: String, strategies: T::Array[T::Class[T.anything]], livecheck_strategy: T.nilable(Symbol),
             parent: T.nilable(Resource), checked_urls: T::Array[String])
        .returns(T.nilable([String, T.untyped, T.nilable(String)]))
    }
    private_class_method def self.resolve_strategy(url, strategies, livecheck_strategy, parent, checked_urls)
      strategy = Strategy.from_symbol(livecheck_strategy) || strategies.first
      strategy_name = if strategy
        livecheck_strategy_names(strategy)
      elsif !parent
        return
      end
      if strategy.respond_to?(:preprocess_url)
        url = strategy.preprocess_url(url)
        return if checked_urls.include?(url)
      end
      [url, strategy, strategy_name]
    end

    sig {
      params(matches: T::Hash[String, Version], livecheck_defined: T::Boolean, debug: T::Boolean,
             verbose: T::Boolean).returns(T::Boolean)
    }
    private_class_method def self.filter_matches!(matches, livecheck_defined:, debug:, verbose:)
      filter_unstable_versions!(matches, livecheck_defined:)
      return false if matches.empty?

      print_matches(matches, verbose:) if debug
      true
    end

    sig {
      params(parent:         T.nilable(Resource),
             formula_latest: T.nilable(String)).returns(T.nilable(T::Hash[Symbol, Object]))
    }
    private_class_method def self.parent_version_data(parent, formula_latest)
      return if !parent || !formula_latest

      { matches: { formula_latest => Version.new(formula_latest) }, cached: true }
    end

    sig {
      params(original_url: String, checked_urls: T::Array[String], formula_latest: T.nilable(String),
             livecheck_strategy: T.nilable(Symbol), regex: T.nilable(Regexp), strategy_block: T.nilable(Proc))
        .returns(T.nilable([String, T::Array[T::Class[T.anything]]]))
    }
    def self.url_strategies(original_url, checked_urls, formula_latest:, livecheck_strategy:, regex:, strategy_block:)
      url = formula_latest ? original_url.gsub(Constants::LATEST_VERSION, formula_latest) : original_url
      return if checked_urls.include?(url)

      strategies = Strategy.from_url(url, livecheck_strategy:, regex_provided: regex.present?,
                                     block_provided: strategy_block.present?)
      [url, strategies]
    end
    private_class_method :url_strategies

    sig {
      params(options: Options, source: T.any(Formula, Cask::Cask, Resource), url: String,
             strategy_name: T.nilable(String), debug: T::Boolean)
        .void
    }
    def self.configure_curl(options, source, url, strategy_name, debug:)
      if options.homebrew_curl.nil? && use_homebrew_curl?(source, url, strategy: strategy_name)
        options.homebrew_curl = true
      end
      puts "Homebrew curl?:   Yes" if debug && options.homebrew_curl
    end
    private_class_method :configure_curl

    sig {
      params(package: T.any(Formula, Cask::Cask, Resource), error: StandardError, json: T::Boolean,
             quiet: T::Boolean, debug: T::Boolean, remaining_urls: T::Array[String])
        .returns(T.nilable(Output::StatusHash))
    }
    def self.resource_error(package, error, json:, quiet:, debug:, remaining_urls:)
      raise error unless package.is_a?(Resource)

      Homebrew.failed = true
      status = report_error(package, error, json:, quiet: quiet && !json, debug:)
      status if remaining_urls.empty?
    end
    private_class_method :resource_error

    sig {
      params(messages: Object, matches: T.nilable(T::Hash[String, Version]), json: T::Boolean)
        .returns(T.nilable(T::Array[String]))
    }
    def self.strategy_error_messages(messages, matches, json:)
      return if !messages.is_a?(Array) || matches.present?

      puts messages unless json
      messages
    end
    private_class_method :strategy_error_messages
  end
end
