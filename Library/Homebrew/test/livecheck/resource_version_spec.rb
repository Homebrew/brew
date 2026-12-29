# typed: strict
# frozen_string_literal: true

require "livecheck/livecheck"

RSpec.describe Homebrew::Livecheck do
  sig { params(name: String).returns(Resource) }
  def resource(name)
    test_formula = formula("test") do
      T.bind(self, T.class_of(Formula))
      url "https://brew.sh/test-0.0.1.tgz"

      resource "foo" do
        url "https://brew.sh/foo-1.0.tar.gz"
        sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

        livecheck do
          url "https://brew.sh/foo/"
          regex(/foo[._-]v?(\d+(?:\.\d+)+)\.t/i)
        end
      end

      resource "follows-parent" do
        url "https://brew.sh/follows-parent-0.0.1.tar.gz"
        sha256 "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

        livecheck { formula :parent }
      end
    end
    test_formula.resources.to_h { [it.name, it] }.fetch(name)
  end

  before do
    allow(Homebrew::Livecheck::Strategy).to receive(:page_content).and_return({ content: "foo-1.1.tar.gz" })
  end

  describe "::resource_version" do
    it "returns the current and latest versions of a resource" do
      expect(described_class.resource_version(resource("foo"), "0.0.2")).to match({
        resource: "foo",
        version:  { current: "1.0", latest: "1.1", outdated: true, newer_than_upstream: false },
        meta:     include(livecheck_defined: true, strategy: "PageMatch", url: { original: "https://brew.sh/foo/" }),
      })
    end

    it "prints the resource details when debugging" do
      expect { described_class.resource_version(resource("foo"), "0.0.2", debug: true) }
        .to output(a_string_starting_with("\n\nResource:         foo\nlivecheck block?: Yes\n")).to_stdout
    end

    it "returns an error for a resource without a current version" do
      unversioned = Resource.new("unversioned") do
        url "https://brew.sh/unversioned.tar.gz"

        livecheck do
          url "https://brew.sh/foo/"
          regex(/foo[._-]v?(\d+(?:\.\d+)+)\.t/i)
        end
      end

      expect(described_class.resource_version(unversioned, "0.0.2"))
        .to include(resource: "unversioned", status: "error", messages: ["Unable to identify current version"])
    end

    context "with a resource that follows its parent formula" do
      it "uses the latest version of the formula" do
        expect(described_class.resource_version(resource("follows-parent"), "0.0.2")).to eq({
          resource: "follows-parent",
          version:  { current: "0.0.1", latest: "0.0.2", outdated: true, newer_than_upstream: false },
          meta:     { livecheck_defined: true, references: [{ formula: "test", symbol: :parent }], cached: true },
        })
      end

      it "prints the parent formula when debugging" do
        expect { described_class.resource_version(resource("follows-parent"), "0.0.2", debug: true) }
          .to output(/^Formula Ref:      test \(parent\)$/).to_stdout
      end
    end
  end
end
