# typed: strict
# frozen_string_literal: true

require "readline_nonblock"

RSpec.describe ReadlineNonblock do
  describe "#read", timeout: 10 do
    sig { returns(ReadlineNonblock) }
    subject(:reader) { described_class.new(pipes.first) }

    sig { returns([IO, IO]) }
    let(:pipes) { IO.pipe }

    sig { returns(IO) }
    def write_io = pipes.last

    after { pipes.each { |io| io.close unless io.closed? } }

    it "waits for a complete line", :aggregate_failures do
      expect { reader.read }.to raise_error(IO::WaitReadable)
      write_io.write "Test"
      expect { reader.read }.to raise_error(IO::WaitReadable)
      write_io.write "1\n2"
      expect(reader.read).to eq("Test1\n")
    end

    it "returns a buffered partial line on the final read", :aggregate_failures do
      write_io.write "partial"
      expect { reader.read }.to raise_error(IO::WaitReadable)
      expect(reader.read(partial: true)).to eq("partial")
      expect { reader.read(partial: true) }.to raise_error(IO::WaitReadable)
    end

    it "returns the unterminated last line before EOF", :aggregate_failures do
      write_io.write "Test1\n2"
      expect(reader.read).to eq("Test1\n")
      write_io.close
      expect(reader.read).to eq("2")
      expect { reader.read }.to raise_error(EOFError)
    end

    context "with a file containing empty and unterminated lines" do
      sig { returns(T::Array[String]) }
      subject(:lines) do
        lines = []
        path.open do |file|
          reader = described_class.new(file)
          loop do
            lines << reader.read
          rescue IO::WaitReadable
            file.wait_readable
          rescue EOFError
            break
          end
        end
        lines
      end

      sig { returns(Pathname) }
      let(:path) do
        write_test_file(mktmpdir/"test.txt", <<~EOS.chomp)
          First line
          Second line

          Fourth line
          Fifth line
        EOS
      end

      it "returns the same lines as File.readlines" do
        expect(lines)
          .to eq(File.readlines(path))
          .and eq(["First line\n", "Second line\n", "\n", "Fourth line\n", "Fifth line"])
      end
    end

    it "handles long lines", :aggregate_failures do
      line_length = 10000
      write_io.write("a" * line_length)
      write_io.close
      expect(reader.read.length).to eq line_length
      expect { reader.read }.to raise_error(EOFError)
    end
  end
end
