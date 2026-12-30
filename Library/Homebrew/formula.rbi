# typed: strict

class Formula
  sig { params(name: String).returns(Formula) }
  def self.[](name); end
end
