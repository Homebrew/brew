# typed: strict
# frozen_string_literal: true

RSpec.describe "brew custom-external-command", :integration_test, type: :system do
  it "is supported" do
    mktmpdir do |path|
      cmd = "custom-external-command-#{rand}"
      file = path/"brew-#{cmd}"

      file.write <<~SH
        #!/bin/sh
        echo 'I am #{cmd}.'
      SH
      FileUtils.chmod "+x", file

      expect { brew cmd, "PATH" => "#{path}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}" }
        .to output("I am #{cmd}.\n").to_stdout
        .and not_to_output.to_stderr
        .and be_a_success
    end
  end

  it "fails without a backtrace when a Ruby command raises a `BuildError`" do
    mktmpdir do |path|
      cmd = "custom-external-command-#{rand}"
      file = path/"brew-#{cmd}.rb"

      file.write <<~RUBY
        raise BuildError.new(nil, "false", [], {})
      RUBY
      FileUtils.chmod "+x", file

      expect { brew cmd, "PATH" => "#{path}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}" }
        .to output("\n").to_stdout
        .and not_to_output.to_stderr
        .and be_a_failure
    end
  end
end
