# typed: strict
# frozen_string_literal: true

require "cmd/--env"
require "cmd/shared_examples/args_parse"

RSpec.describe Homebrew::Cmd::Env do
  it_behaves_like "parseable arguments"

  describe "--shell=bash", :integration_test do
    sig { returns(String) }
    let(:path) { [Superenv.bin&.parent, HOMEBREW_PREFIX].compact.join(File::PATH_SEPARATOR) }

    before { setup_test_formula "testball" }

    it "prints the Homebrew build environment variables in Bash syntax", :aggregate_failures do
      [[], ["testball"]].each do |names|
        expect { brew "--env", "--shell=bash", *names }
          .to output(/export CMAKE_PREFIX_PATH=#{Regexp.quote(path)}$/).to_stdout
          .and not_to_output.to_stderr.and be_a_success
      end
    end
  end
end
