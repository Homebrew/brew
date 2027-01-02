# typed: strict
# frozen_string_literal: true

require "utils/socket"

RSpec.describe Utils::UNIXSocketExt do
  describe "::open" do
    sig { returns(Utils::UNIXServerExt) }
    let(:server) { Utils::UNIXServerExt.new((mktmpdir/"socket").to_s) }

    after { server.close }

    it "yields a socket connected to the server at the path and returns the block's result" do
      received = described_class.open(server.path) do |socket|
        connection = server.accept_nonblock
        socket.write("hello")
        socket.close
        connection.read.tap { connection.close }
      end

      expect(received).to eq("hello")
    end
  end
end
