# typed: strict
# frozen_string_literal: true

require "resource_auditor"

RSpec.describe Homebrew::ResourceAuditor do
  # A resource of a formula named foo in a third-party tap.
  sig { params(block: T.proc.bind(Resource).void).returns(Resource) }
  def foo_resource(&block)
    resource = Resource.new("foo", &block)
    resource.owner = formula("foo", tap: Tap.fetch("user/repo"), url: "https://brew.sh/foo-1.0.tgz").stable
    resource
  end

  describe "#audit_version" do
    sig { params(tap: T.nilable(Tap), bottle_root_url: T.nilable(String)).returns(T::Array[String]) }
    def invalid_oci_tag_version_problems(tap: nil, bottle_root_url: nil)
      f = formula("foo", tap:) do
        T.bind(self, T.class_of(Formula))
        url "https://brew.sh/foo-1.0.tgz"
        version "1.0+build"
        if bottle_root_url
          bottle do
            root_url bottle_root_url
            sha256 cellar: :any, arm64_tahoe: "a" * 64
          end
        end
      end
      described_class.new(f.active_spec, :stable).tap(&:audit_version).problems
    end

    sig { returns(String) }
    def invalid_oci_tag_problem = "`version 1.0+build` does not match #{GitHubPackages::VALID_OCI_TAG_REGEX.source}"

    it "reports a resource without a version" do
      resource = foo_resource { url "https://brew.sh/foo.tgz" }

      expect(described_class.new(resource, :stable).tap(&:audit_version).problems).to eq(["Missing version"])
    end

    it "reports an explicit version that the URL already provides" do
      resource = foo_resource do
        url "https://brew.sh/foo-1.0.tgz"
        version "1.0"
      end

      expect(described_class.new(resource, :stable).tap(&:audit_version).problems)
        .to eq(["`version 1.0` is redundant with version scanned from URL"])
    end

    it "requires the version of a homebrew/core formula to be a valid OCI tag" do
      expect(invalid_oci_tag_version_problems).to eq([invalid_oci_tag_problem])
    end

    it "requires the version of a formula bottled on GitHub Packages to be a valid OCI tag" do
      problems = invalid_oci_tag_version_problems(
        tap: Tap.fetch("user/repo"), bottle_root_url: "https://ghcr.io/v2/user/repo",
      )

      expect(problems).to eq([invalid_oci_tag_problem])
    end

    it "accepts any version of a formula that is not bottled on GitHub Packages" do
      expect(invalid_oci_tag_version_problems(tap: Tap.fetch("user/repo"))).to be_empty
    end
  end

  describe "#audit_download_strategy" do
    sig { returns(String) }
    def cvs_root = ":pserver:anonymous@cvs.brew.sh:/cvsroot/foo"

    sig { params(resource: Resource).returns(T::Array[String]) }
    def download_strategy_problems(resource)
      described_class.new(resource, :stable).tap(&:audit_download_strategy).problems
    end

    it "requires a revision for a Git tag" do
      resource = foo_resource { url "https://brew.sh/foo.git", tag: "v1.0" }

      expect(download_strategy_problems(resource))
        .to eq(["Git should specify `revision:` when a `tag:` is specified."])
    end

    it "reports a `using:` value that the URL already implies" do
      resource = foo_resource { url "https://brew.sh/foo.git", using: :git, revision: "a" * 40 }

      expect(download_strategy_problems(resource)).to eq(["Redundant `using:` value in URL"])
    end

    it "reports a CVS `module:` value that matches the resource's name" do
      cvs_url = cvs_root
      resource = foo_resource { url cvs_url, using: :cvs, module: "foo" }

      expect(download_strategy_problems(resource)).to eq(["Redundant `module:` value in URL"])
    end

    it "reports a CVS module appended to the URL that matches the resource's name" do
      cvs_url = "#{cvs_root}:foo"
      resource = foo_resource { url cvs_url, using: :cvs }

      expect(download_strategy_problems(resource)).to eq(["Redundant CVS module appended to URL"])
    end

    it "asks for another CVS module appended to the URL to be given as `module:`" do
      cvs_url = "#{cvs_root}:bar"
      resource = foo_resource { url cvs_url, using: :cvs }

      expect(download_strategy_problems(resource))
        .to eq(['Specify CVS module as `module: "bar"` instead of appending it to the URL'])
    end
  end

  describe "#audit_urls" do
    context "with a `curl` dependency" do
      sig { params(resource: Resource).returns(T::Array[String]) }
      def macos_url_problems(resource)
        auditor = described_class.new(resource, :stable)
        Homebrew::SimulateSystem.with(os: :macos) { auditor.audit_urls }
        auditor.problems
      end

      before { allow(described_class).to receive(:curl_deps).and_return(["foo"]) }

      it "requires an HTTP mirror on macOS" do
        resource = foo_resource { url "https://brew.sh/foo-1.0.tgz" }

        expect(macos_url_problems(resource)).to eq(["Should always include at least one HTTP mirror"])
      end

      it "accepts an HTTP mirror" do
        resource = foo_resource do
          url "https://brew.sh/foo-1.0.tgz"
          mirror "http://brew.sh/foo-1.0.tgz"
        end

        expect(macos_url_problems(resource)).to be_empty
      end
    end

    context "with a Subversion URL when online" do
      sig { returns(String) }
      def svn_url = "svn://brew.sh/foo/trunk"

      sig { returns(T::Array[String]) }
      def svn_url_problems
        repository_url = svn_url
        resource = foo_resource { url repository_url }
        described_class.new(resource, :stable, online: true).tap(&:audit_urls).problems
      end

      before { allow(described_class).to receive(:curl_deps).and_return([]) }

      it "reports a repository that does not exist" do
        allow(Utils::Svn).to receive(:available?).and_return(true)
        allow(Utils::Svn).to receive(:remote_exists?).with(svn_url).and_return(false)

        expect(svn_url_problems).to eq(["The URL #{svn_url} is not a valid SVN URL"])
      end

      it "accepts a repository that exists" do
        allow(Utils::Svn).to receive_messages(available?: true, remote_exists?: true)

        expect(svn_url_problems).to be_empty
      end

      it "does not look for the repository without Subversion" do
        allow(Utils::Svn).to receive(:available?).and_return(false)
        expect(Utils::Svn).not_to receive(:remote_exists?)

        svn_url_problems
      end
    end
  end

  describe "::curl_deps" do
    it "is empty when the `curl` formula is unavailable" do
      allow(Formula).to receive(:[]).with("curl").and_raise(FormulaUnavailableError.new("curl"))
      # A subclass does not share the memoised value of its parent.
      auditor_class = Class.new(described_class)

      expect(auditor_class.curl_deps).to eq([])
    end
  end
end
