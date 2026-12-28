# typed: strict
# frozen_string_literal: true

require "bundler"
require "tapioca/dsl"

require "sorbet/tapioca/compilers/forwardables"

class ForwardablesTestTarget
  sig { params(name: String, force: T::Boolean, block: T.nilable(T.proc.void)).returns(T.nilable(Integer)) }
  def call(name, force: false, &block); end

  sig { params(names: String, force: T::Boolean).void }
  def rest_and_keyword(*names, force: false); end

  sig { returns(T.self_type) }
  def itself = self

  sig { returns(T.nilable(String)) }
  attr_reader :first_reader, :second_reader

  sig { void }
  def initialize
    @first_reader = T.let(nil, T.nilable(String))
    @second_reader = T.let(nil, T.nilable(String))
  end

  sig { returns(ForwardablesTestTarget) }
  def nested = self

  # This signature is not available at runtime.
  T::Sig::WithoutRuntime.sig { returns(String) }
  def without_signature = ""
end

class ForwardablesTest
  extend Forwardable

  sig { returns(Symbol) }
  def self.kind = :test

  sig { params(target: ForwardablesTestTarget).void }
  def initialize(target)
    @target = target
  end

  sig { returns(T.nilable(ForwardablesTestTarget)) }
  attr_reader :target

  delegate [:call, :second_reader, :without_signature, :rest_and_keyword, :itself] => :@target
  delegate nested: :target
  delegate kind: :"self.class"
  def_delegator :nested, :call, :chained_call
  def_delegator :nested, :nested, :renamed_nested

  delegate secret: :@target
  # A `private` section does not apply to methods defined by `delegate`.
  private :secret # rubocop:disable Style/AccessModifierDeclarations
end

RSpec.describe Tapioca::Compilers::Forwardables do
  sig { returns(String) }
  subject(:rbi) do
    file = RBI::File.new(strictness: "strong")
    pipeline = Tapioca::Dsl::Pipeline.new(requested_constants: [], requested_compilers: [described_class])
    described_class.new(pipeline, file.root, ForwardablesTest).decorate
    Tapioca::DEFAULT_RBI_FORMATTER.print_file(file)
  end

  # The signatures that are expected for the methods that are delegated to.
  sig { returns(T::Array[String]) }
  let(:signatures) do
    call_sig = "sig { params(name: String, force: T::Boolean, block: T.nilable(T.proc.void))" \
               ".returns(T.nilable(Integer)) }"
    untyped_sig = "sig { params(args: T.anything, block: T.untyped).returns(T.untyped) }"
    [
      "#{call_sig}\n  def call(name, force: T.unsafe(nil), &block); end",
      "#{call_sig}\n  def chained_call(name, force: T.unsafe(nil), &block); end",
      "sig { returns(T.nilable(String)) }\n  def second_reader; end",
      "sig { returns(ForwardablesTestTarget) }\n  def renamed_nested; end",
      "sig { returns(Symbol) }\n  def kind; end",
      # Copies of these signatures would have the wrong types.
      "#{untyped_sig}\n  def itself(*args, &block); end",
      "#{untyped_sig}\n  def rest_and_keyword(*args, &block); end",
    ].map do |signature|
      next signature if ENV["HOMEBREW_SORBET_RUNTIME"]

      # Signatures are discarded without the Sorbet runtime.
      "#{untyped_sig}\n  def #{signature[/def (\w+)/, 1]}(*args, &block); end"
    end
  end

  it "keeps public delegated methods public" do
    expect(rbi[/\A.*?^  private$/m]).to include("def without_signature(*args, &block); end")
  end

  it "keeps private methods private and does not assume types for methods without a signature" do
    untyped_sig = "sig { params(args: T.anything, block: T.untyped).returns(T.untyped) }"

    expect(rbi).to include(
      "#{untyped_sig}\n  def without_signature(*args, &block); end\n\n  private\n",
      "  private\n\n  #{untyped_sig}\n  def secret(*args, &block); end\n",
    )
  end

  it "copies the signatures that are available at runtime" do
    expect(rbi).to include(*signatures)
  end
end
