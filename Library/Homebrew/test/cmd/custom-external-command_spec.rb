# typed: strict
# frozen_string_literal: true

RSpec.describe "brew custom-external-command", :integration_test, type: :system do
  sig { returns(String) }
  subject(:cmd) { "custom-external-command-#{rand}" }

  sig { returns(Pathname) }
  let!(:path) { mktmpdir }

  before do
    file = path/"brew-#{cmd}"

    file.write <<~SH
      #!/bin/sh
      echo 'I am #{cmd}.'
    SH
    FileUtils.chmod "+x", file
  end

  it "is supported" do
    expect { brew cmd, "PATH" => "#{path}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}" }
      .to output("I am #{cmd}.\n").to_stdout
      .and not_to_output.to_stderr.and be_a_success
  end
end
