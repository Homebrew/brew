# typed: strict
# frozen_string_literal: true

class Livecheck
  # Sets the `@regex` instance variable to the provided `Regexp` or returns the
  # `@regex` instance variable when no argument is provided.
  sig {
    params(
      # Regex to use for matching versions in content.
      pattern: T.nilable(Regexp),
    ).returns(T.nilable(Regexp))
  }
  def regex(pattern = nil)
    case pattern
    when nil
      @regex
    when Regexp
      @regex = pattern
    end
  end

  # Sets the `@strategy` instance variable to the provided `Symbol` or returns
  # the `@strategy` instance variable when no argument is provided. The strategy
  # symbols use snake case (e.g. `:page_match`) and correspond to the strategy
  # file name.
  sig {
    params(
      # Symbol for the desired strategy.
      symbol: T.nilable(Symbol),
      block:  T.nilable(Proc),
    ).returns(T.nilable(Symbol))
  }
  def strategy(symbol = nil, &block)
    @strategy_block = block if block

    case symbol
    when nil
      @strategy
    when Symbol
      @strategy = symbol
    end
  end

  # Sets the `@url` instance variable to the provided argument or returns the
  # `@url` instance variable when no argument is provided. The argument can be
  # a `String` (a URL) or a supported `Symbol` corresponding to a URL in the
  # formula/cask/resource (e.g. `:stable`, `:homepage`, `:head`, `:url`).
  # Any options provided to the method are passed through to `Strategy` methods
  # (`page_headers`, `page_content`).
  sig {
    params(
      # URL to check for version information.
      url:           T.nilable(T.any(String, Symbol)),
      compressed:    T.nilable(T::Boolean),
      cookies:       T.nilable(T::Hash[String, String]),
      header:        T.nilable(T.any(String, T::Array[String])),
      homebrew_curl: T.nilable(T::Boolean),
      post_form:     T.nilable(T::Hash[Symbol, String]),
      post_json:     T.nilable(T::Hash[Symbol, T.anything]),
      referer:       T.nilable(String),
      user_agent:    T.nilable(T.any(String, Symbol)),
    ).returns(T.nilable(T.any(String, Symbol)))
  }
  def url(
    url = nil,
    compressed: nil,
    cookies: nil,
    header: nil,
    homebrew_curl: nil,
    post_form: nil,
    post_json: nil,
    referer: nil,
    user_agent: nil
  )
    # This manually enforces stricter values for `compressed` and
    # `homebrew_curl`, as we can't rely on the Sorbet runtime being enabled in
    # all circumstances.
    raise ArgumentError, "`compressed` option should only be `false` or omitted" if compressed == true
    raise ArgumentError, "`homebrew_curl` option should only be `true` or omitted" if homebrew_curl == false
    if (post_form && post_json) ||
       (@options.post_form && post_json) ||
       (@options.post_json && post_form)
      raise ArgumentError, "Only use `post_form` or `post_json`, not both"
    end

    @options.compressed = compressed unless compressed.nil?
    @options.cookies = cookies unless cookies.nil?
    @options.header = header unless header.nil?
    @options.homebrew_curl = homebrew_curl unless homebrew_curl.nil?
    @options.post_form = post_form unless post_form.nil?
    @options.post_json = post_json unless post_json.nil?
    @options.referer = referer unless referer.nil?
    @options.user_agent = user_agent unless user_agent.nil?

    case url
    when nil
      @url
    when String, :head, :homepage, :stable, :url
      @url = url
    when Symbol
      raise ArgumentError, "#{url.inspect} is not a valid URL shorthand"
    end
  end

  # Runs another strategy from within a `strategy` block and returns its
  # matches, e.g. to check the app version in a download whose URL is found
  # on a page.
  sig {
    params(
      strategy: Symbol,
      url:      String,
      regex:    T.nilable(Regexp),
      block:    T.nilable(Proc),
    ).returns(T::Hash[String, Version])
  }
  def strategy_matches(strategy, url:, regex: nil, &block)
    require "livecheck/livecheck"

    strategy_class = Homebrew::Livecheck::Strategy.from_symbol(strategy)
    raise ArgumentError, "#{strategy.inspect} is not a valid strategy" unless strategy_class

    cask = @package_or_resource if @package_or_resource.is_a?(Cask::Cask)
    parameters = Homebrew::Livecheck.livecheck_find_versions_parameters(strategy_class)
    if parameters.include?(:cask) && cask.nil?
      raise ArgumentError, "#{strategy.inspect} can only be used in a cask"
    end

    strategy_data = strategy_class.find_versions(
      **{ cask:, url:, regex:, options: @options }.slice(*parameters).compact,
      &block
    )
    T.cast(strategy_data[:matches], T::Hash[String, Version])
  end
end
