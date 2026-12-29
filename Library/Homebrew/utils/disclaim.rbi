# typed: strict

module Utils
  module Disclaim
    sig { params(args: T::Array[String]).void }
    def self.exec(args); end

    sig { params(args: T::Array[String]).void }
    def self.exec_without_disclaim(args); end
  end
end
