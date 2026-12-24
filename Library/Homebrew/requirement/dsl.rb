# typed: strict
# frozen_string_literal: true

class Requirement
  class << self
    sig { returns(T.nilable(T.proc.void)) }
    attr_reader :env_proc

    sig { returns(T.nilable(T::Boolean)) }
    attr_reader :build
  end

  sig { override.params(child: T::Class[T.anything]).void }
  def self.inherited(child)
    super
    child.instance_eval do
      @cask = T.let(nil, T.nilable(String))
      @download = T.let(nil, T.nilable(String))
      @fatal = T.let(nil, T.nilable(T::Boolean))
      @satisfied = T.let(nil, T.nilable(Satisfier))
      @build = T.let(nil, T.nilable(T::Boolean))
      @env_proc = T.let(nil, T.nilable(T.proc.void))
    end
  end

  sig { params(val: T.nilable(String)).returns(T.nilable(String)) }
  def self.cask(val = nil)
    return @cask if val.nil?

    @cask = val
  end

  sig { params(val: T.nilable(String)).returns(T.nilable(String)) }
  def self.download(val = nil)
    return @download if val.nil?

    @download = val
  end

  sig { params(val: T.nilable(T::Boolean)).returns(T.nilable(T::Boolean)) }
  def self.fatal(val = nil)
    return @fatal if val.nil?

    @fatal = val
  end

  sig {
    params(options: T.nilable(T.any(T::Boolean, T::Hash[Symbol, T.anything], Satisfier)),
           block:   T.nilable(T.proc.returns(T.anything))).returns(T.nilable(Satisfier))
  }
  def self.satisfy(options = nil, &block)
    return @satisfied if options.nil? && !block

    options = {} if options.nil?
    @satisfied = Satisfier.new(options, &block)
  end

  sig {
    override.params(settings: Symbol, block: T.nilable(T.proc.void)).returns(T.nilable(BuildEnvironment))
  }
  def self.env(*settings, &block)
    if block
      @env_proc = T.let(block, T.nilable(T.proc.void))
      nil
    else
      super
    end
  end

  private

  sig { returns(String) }
  def infer_name
    klass = self.class.name
    klass = klass&.sub(/(?:Dependency|Requirement)$/, "")
                 &.sub(/^(?:\w+::)*/, "")
    return klass.downcase if klass.present?

    return @cask if @cask.present?

    ""
  end

  sig { override.params(cmd: String, path: PATH::Elements).returns(T.nilable(Pathname)) }
  def which(cmd, path = PATH.new(ORIGINAL_PATHS))
    super
  end
  public :which
end
