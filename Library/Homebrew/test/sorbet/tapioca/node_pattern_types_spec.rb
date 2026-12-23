# typed: strict
# frozen_string_literal: true

require "sorbet/tapioca/node_pattern_types"

RSpec.describe Homebrew::Tapioca::NodePatternTypes do
  sig { params(pattern: String).returns(Homebrew::Tapioca::NodePatternTypes) }
  def types(pattern)
    described_class.new(RuboCop::AST::NodePattern.new(pattern))
  end

  describe "#captures" do
    it "infers the type of each capture" do
      expected = {
        "(send $_ :foo)"                              => ["T.nilable(RuboCop::AST::Node)"],
        "(send $!nil? :foo)"                          => ["RuboCop::AST::Node"],
        "(send _ ${:foo :bar} ...)"                   => ["Symbol"],
        "(send _ :foo $...)"                          => ["T::Array[RuboCop::AST::Node]"],
        "(send _ :foo (sym $_)?)"                     => ["T::Array[Symbol]"],
        "(send _ :foo ... (str $_))"                  => ["String"],
        "(if _ ... $_)"                               => ["T.nilable(RuboCop::AST::Node)"],
        "$(call _ :foo)"                              => ["RuboCop::AST::SendNode"],
        "(array ${str sym})"                          => ["T.any(RuboCop::AST::StrNode, RuboCop::AST::SymbolNode)"],
        "(array ${str dstr (hash ...) _})"            => ["RuboCop::AST::Node"],
        "(array $[!nil? str])"                        => ["RuboCop::AST::StrNode"],
        "(hash <(pair (sym :a) $_) $(pair _ _) ...>)" => ["RuboCop::AST::Node", "RuboCop::AST::PairNode"],
        "{(send $_ :!) (int $_)}"                     => ["T.nilable(T.any(Integer, RuboCop::AST::Node))"],
        "^(send _ $_)"                                => ["Symbol"],
        "($_ ...)"                                    => ["Symbol"],
        "(_ $_)"                                      => ["T.anything"],
        "(${send csend} ...)"                         => ["Symbol"],
        "(^$_ ...)"                                   => ["RuboCop::AST::Node"],
        "($^_ ...)"                                   => ["Symbol"],
        "(`$_ ...)"                                   => ["T.anything"],
        "(int $1)"                                    => ["Integer"],
        "({int float} $1)"                            => ["T.any(Float, Integer)"],
        "(send _ _ `$1)"                              => ["Numeric"],
        "(array !$str)"                               => ["T.anything"],
        "(array !(send _ $_ int))"                    => ["T.anything"],
        "(send _ :foo)"                               => [],
      }

      expect(expected.to_h { |pattern, _| [pattern, types(pattern).captures.map(&:name)] }).to eq(expected)
    end
  end

  describe "#parameters" do
    it "infers the type of the values that a parameter is compared to" do
      parameters = types("(send nil? %1 ({str sym} %name) #allowed?(%2))").parameters
      accepted = parameters.transform_values { |type| [:foo, "foo", 1].select { |value| type.valid?(value) } }

      expect(accepted).to eq(1 => [:foo], "name" => [:foo, "foo"], 2 => [:foo, "foo", 1])
    end

    it "accepts objects that match values with `===`" do
      parameter = types("(send nil? %1)").parameters.fetch(1)
      matchers = [Symbol, /foo/, Set[:foo], (:a..:z), ->(value) { value == :foo }]

      expect(matchers.reject { |matcher| parameter.valid?(matcher) }).to be_empty
    end

    it "accepts numbers of any class as they can be equal" do
      parameter = types("({int str} %1)").parameters.fetch(1)

      expect([1, 1.0, "foo", :foo].select { |value| parameter.valid?(value) }).to eq([1, 1.0, "foo"])
    end

    it "ignores `%0` as it refers to the node itself" do
      expect(types("(send equal?(%0) %1)").parameters.keys).to eq([1])
    end
  end

  describe "#match" do
    it "infers the type of a node that matches the pattern" do
      expect(types("{(send ...) (block ...)}").match.name)
        .to eq("T.any(RuboCop::AST::BlockNode, RuboCop::AST::SendNode)")
    end
  end
end
