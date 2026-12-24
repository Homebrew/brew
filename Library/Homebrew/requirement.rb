# typed: strict
# frozen_string_literal: true

require "dependable"
require "dependency"
require "dependencies"
require "build_environment"
require "utils/output"

# A base class for non-formula requirements needed by formulae.
# A fatal requirement is one that will fail the build if it is not present.
# By default, requirements are non-fatal.
class Requirement
  include Dependable
  include Utils::Output::Mixin
  extend T::Generic
  extend Cacheable
  extend T::Helpers
  extend BuildEnvironment::DSL

  Cache = type_template { { fixed: T::Hash[String, T.untyped] } }

  # This base class enforces no constraints on its own.
  # Individual subclasses use the `satisfy` DSL to define those constraints.
  abstract!

  sig { abstract.returns(T.nilable(Tap)) }
  def tap; end

  sig { returns(String) }
  attr_reader :name

  sig { returns(T.nilable(String)) }
  attr_reader :cask

  sig { returns(T.nilable(String)) }
  attr_reader :download

  sig { override.returns(T::Array[T.untyped]) }
  attr_reader :tags

  sig { params(tags: T::Array[T.untyped]).void }
  def initialize(tags = [])
    @cask = T.let(self.class.cask, T.nilable(String))
    @download = T.let(self.class.download, T.nilable(String))
    tags.each do |tag|
      next unless tag.is_a? Hash

      @cask ||= tag[:cask]
      @download ||= tag[:download]
    end
    @tags = tags
    @tags << :build if self.class.build
    inferred_name = infer_name
    @name = T.let(inferred_name, String)
  end

  sig { override.returns(T::Array[String]) }
  def option_names
    [name]
  end

  # The message to show when the requirement is not met.
  sig { returns(String) }
  def message
    _, _, class_name = self.class.to_s.rpartition "::"
    s = "#{class_name} unsatisfied!\n"
    if cask
      s += <<~EOS
        You can install the necessary cask with:
          brew install --cask #{cask}
      EOS
    end

    if download
      s += <<~EOS
        You can download from:
          #{Formatter.url(download)}
      EOS
    end
    s
  end

  # Overriding {#fatal?} is unsupported.
  # Pass a boolean to the fatal DSL method instead.
  sig { returns(T::Boolean) }
  def fatal?
    self.class.fatal || false
  end

  # Whether the platform of a bottle tag can meet this requirement, like {Cask::Cask#platform_supported?}.
  # {#satisfied?} only answers for the machine running `brew`, but the API is generated for every platform.
  # True for requirements that depend on more than the platform, e.g. the installed Xcode.
  sig { overridable.params(_bottle_tag: Utils::Bottles::Tag).returns(T::Boolean) }
  def platform_supported?(_bottle_tag) = true

  sig { returns(T.nilable(BuildEnvironment)) }
  def env
    self.class.env
  end

  sig { returns(T.nilable(T.proc.void)) }
  def env_proc
    self.class.env_proc
  end

  sig { override.params(other: BasicObject).returns(T::Boolean) }
  def ==(other)
    case other
    when Requirement
      other.class == self.class && name == other.name && tags == other.tags
    else false
    end
  end
  alias eql? ==

  sig { override.returns(Integer) }
  def hash
    [self.class, name, tags].hash
  end

  sig { returns(String) }
  def inspect
    "#<#{self.class.name}: #{tags.inspect}>"
  end

  sig { returns(String) }
  def display_s
    name.capitalize
  end

  sig { params(block: T.proc.params(arg0: Mktemp).void).void }
  def mktemp(&block)
    Mktemp.new(name).run(&block)
  end
end

require_relative "requirement/dsl"
require_relative "requirement/evaluation"
