# typed: strict
# frozen_string_literal: true

require "bundler"
require "tapioca/dsl"

require "livecheck"
require "sorbet/tapioca/compilers/forwardables"

RSpec.describe Tapioca::Compilers::Forwardables do
  sig { returns(String) }
  subject(:rbi) do
    file = RBI::File.new(strictness: "strong")
    pipeline = Tapioca::Dsl::Pipeline.new(requested_constants: [], requested_compilers: [described_class])
    described_class.new(pipeline, file.root, Livecheck).decorate
    Tapioca::DEFAULT_RBI_FORMATTER.print_file(file)
  end

  it "keeps public delegated methods public" do
    expect(rbi[/\A.*?^  private$/m]).to include("def url_options(*args, &block); end")
  end

  it "keeps private delegated methods private" do
    expect(rbi).to include(
      "  private\n\n  " \
      "sig { params(args: T.untyped, block: T.untyped).returns(T.untyped) }\n  " \
      "def arch(*args, &block); end\n",
    )
  end
end
