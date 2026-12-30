# typed: strict
# frozen_string_literal: true

require "cmd/shared_examples/args_parse"
require "dev-cmd/formula-python-resources"

RSpec.describe Homebrew::DevCmd::FormulaPythonResources do
  it_behaves_like "parseable arguments"

  it "requires a formula unless `--all` is passed" do
    expect { described_class.new([]).run }.to raise_error(FormulaUnspecifiedError)
  end

  it "rejects `--tap` without `--all`" do
    expect { described_class.new(["--tap=homebrew/core", "testball"]).run }
      .to raise_error(UsageError, /`--tap` requires `--all`\./)
  end

  it "outputs the Python resources of a named formula" do
    stub_formula_loader(formula("testball") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/testball-1.0.tgz"
      resource "example-dependency" do
        T.bind(self, Resource)
        url "https://files.pythonhosted.org/packages/example_dependency-1.2.3.tar.gz"
      end
    end)

    expect { described_class.new(["testball"]).run }.to output(<<~JSON).to_stdout
      [
        {
          "name": "testball",
          "tap": "homebrew/core",
          "deprecated": false,
          "disabled": false,
          "resources": [
            {
              "name": "example-dependency",
              "url": "https://files.pythonhosted.org/packages/example_dependency-1.2.3.tar.gz"
            }
          ]
        }
      ]
    JSON
  end

  context "with Python, invalid and missing resource URLs" do
    before do
      python_resource = instance_double(
        Resource,
        name: "example-dependency",
        url:  "https://files.pythonhosted.org/packages/example_dependency-1.2.3.tar.gz",
      )
      other_resource = instance_double(Resource, name: "other-dependency", url: "not a valid URI")
      urlless_resource = instance_double(Resource, name: "urlless-dependency", url: nil)
      formula = instance_double(
        Formula,
        name:        "example",
        tap:         instance_double(Tap, name: "homebrew/core"),
        deprecated?: false,
        disabled?:   false,
        resources:   [python_resource, other_resource, urlless_resource],
      )
      allow(Formula).to receive(:all).and_return([formula])
    end

    it "outputs Python resources for formulae in the requested tap" do
      command = described_class.new(["--all", "--tap=homebrew/core"])
      stdout = StringIO.new
      allow(command).to receive(:puts) { |value| stdout.puts(value) }

      command.run
      output = JSON.parse(stdout.string)

      expect(output).to eq([
        {
          "name"       => "example",
          "tap"        => "homebrew/core",
          "deprecated" => false,
          "disabled"   => false,
          "resources"  => [
            {
              "name" => "example-dependency",
              "url"  => "https://files.pythonhosted.org/packages/example_dependency-1.2.3.tar.gz",
            },
          ],
        },
      ])
    end
  end
end
