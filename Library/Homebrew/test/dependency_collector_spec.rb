# typed: true
# frozen_string_literal: true

require "dependency_collector"

RSpec.describe DependencyCollector do
  subject(:collector) { described_class.new }

  alias_matcher :be_a_build_requirement, :be_build

  def find_dependency(name)
    collector.deps.find { |dep| dep.name == name }
  end

  def find_requirement(klass)
    collector.requirements.find { |req| req.is_a? klass }
  end

  describe "#add" do
    specify "dependency creation" do
      collector.add "foo" => :build
      collector.add "bar" => ["--universal", :optional]
      expect([find_dependency("foo"), find_dependency("bar").tags.count]).to match([be_an_instance_of(Dependency), 2])
    end

    it "returns the created dependency" do
      expect(collector.add("foo")).to eq(Dependency.new("foo"))
    end

    specify "requirement creation" do
      collector.add :xcode
      expect(find_requirement(XcodeRequirement)).to be_an_instance_of(XcodeRequirement)
    end

    it "deduplicates requirements" do
      2.times { collector.add :xcode }
      expect(collector.requirements.count).to eq(1)
    end

    it "does not reuse a versioned requirement for an unversioned one" do
      collector.fetch(xcode: ["26.0", :build])
      expect(collector.fetch(xcode: [:build]).version).to be_nil
    end

    specify "requirement tags" do
      collector.add xcode: :build
      expect(find_requirement(XcodeRequirement)).to be_a_build_requirement
    end

    it "doesn't mutate the dependency spec" do
      spec = { "foo" => :optional }
      copy = spec.dup
      collector.add(spec)
      expect(spec).to eq(copy)
    end

    it "creates a resource dependency from a CVS URL" do
      resource = Resource.new
      resource.url(":pserver:anonymous:@brew.sh:/cvsroot/foo/bar", using: :cvs)
      expect(collector.add(resource)).to eq(Dependency.new("cvs", [:build, :test, :implicit]))
    end

    it "creates a resource dependency from a '.7z' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.7z")
      expect(collector.add(resource)).to eq(Dependency.new("p7zip", [:build, :test, :implicit]))
    end

    it "uses the archive extension from the URL path for both the dependency and its cache key" do
      resource = Resource.new
      resource.url("https://brew.sh/build.7z?file=other.rar")
      other = Resource.new
      other.url("https://brew.sh/other.rar")

      expect([collector.fetch(resource)&.name, collector.fetch(other)&.name]).to eq(%w[p7zip libarchive])
    end

    it "distinguishes downloads named in the query of the same mirror URL", :every_os do
      ENV["PATH"] = mktmpdir.to_s
      dependencies = %w[httpd-2.4.72.tar.bz2 httpd-2.4.72.tar.gz README].map do |filename|
        resource = Resource.new
        resource.url("https://www.apache.org/dyn/closer.lua?path=httpd/#{filename}")
        collector.fetch(resource)&.name
      end

      expect(dependencies).to eq([OS.mac? ? nil : "bzip2", nil, nil])
    end

    it "keeps test-only resource dependencies separate from cached build dependencies" do
      resource = Resource.new
      resource.url("https://brew.sh/build.7z")
      collector.fetch(resource)
      test_resource = Resource.new(test: true)
      test_resource.url("https://brew.sh/test.7z")

      expect(collector.fetch(test_resource)).to eq(Dependency.new("p7zip", [:test, :implicit]))
    end

    it "creates a resource dependency from a '.gz' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.tar.gz")
      expect(collector.add(resource)).to be_nil
    end

    it "creates a resource dependency from a '.lz' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.lz")
      expect(collector.add(resource)).to eq(Dependency.new("lzip", [:build, :test, :implicit]))
    end

    it "creates a resource dependency from a '.lha' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.lha")
      expect(collector.add(resource)).to eq(Dependency.new("lha", [:build, :test, :implicit]))
    end

    it "creates a resource dependency from a '.lzh' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.lzh")
      expect(collector.add(resource)).to eq(Dependency.new("lha", [:build, :test, :implicit]))
    end

    it "creates a resource dependency from a '.rar' URL" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.rar")
      expect(collector.add(resource)).to eq(Dependency.new("libarchive", [:build, :test, :implicit]))
    end

    it "creates a resource dependency for the Bazaar download strategy" do
      resource = Resource.new
      resource.download_strategy = BazaarDownloadStrategy
      expect(collector.add(resource)).to eq(Dependency.new("breezy", [:build, :test, :implicit]))
    end

    it "creates a resource dependency from a '.zst' URL when zstd is not installed" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.tar.zst")
      ENV["PATH"] = mktmpdir.to_s
      expect(collector.add(resource)).to eq(Dependency.new("zstd", [:build, :test, :implicit]))
    end

    it "creates no resource dependency from a '.zst' URL when zstd is installed" do
      resource = Resource.new
      resource.url("https://brew.sh/foo.tar.zst")
      zstd = mktmpdir/"zstd"
      FileUtils.touch zstd
      zstd.chmod 0755
      ENV["PATH"] = zstd.dirname.to_s
      expect(collector.add(resource)).to be_nil
    end

    it "creates a tagged requirement from a Requirement subclass", :aggregate_failures do
      requirement_class = Class.new(Requirement)

      expect(collector.add(requirement_class => :build)).to eq(requirement_class.new([:build]))
      expect(find_requirement(requirement_class)).to be_a_build_requirement
    end

    it "raises a TypeError for unknown classes" do
      expect { collector.add(Class.new) }.to raise_error(TypeError)
    end

    it "raises an ArgumentError for a removed codesign requirement" do
      expect { collector.add(:codesign) }.to raise_error(ArgumentError, "Unsupported special dependency: :codesign")
    end

    it "raises a TypeError for a Resource with an unknown download strategy" do
      resource = Resource.new
      resource.download_strategy = Class.new
      expect { collector.add(resource) }.to raise_error(TypeError)
    end

    it "raises an ArgumentError for a cached value that is neither a dependency nor a requirement" do
      described_class.cache[:corrupted] = "foo"

      expect { collector.add(:corrupted) }
        .to raise_error(ArgumentError,
                        "DependencyCollector#add passed something that isn't a Dependency or Requirement!")
    end

    it "depends on Git for a Git resource when Git is unavailable, unless macOS provides it", :every_os do
      allow(Utils::Git).to receive(:available?).and_return(false)
      resource = Resource.new
      resource.url("git://brew.sh/foo/bar.git")
      git_dependency = (Dependency.new("git", [:build, :test, :implicit]) unless OS.mac?)

      expect(collector.add(resource)).to eq(git_dependency)
    end

    it "depends on Subversion for a Subversion resource when Subversion is unavailable" do
      require "utils/svn"
      allow(Utils::Svn).to receive(:available?).and_return(false)
      resource = Resource.new
      resource.url("svn://brew.sh/foo/bar")

      expect(collector.add(resource)).to eq(Dependency.new("subversion", [:build, :test, :implicit]))
    end
  end

  describe "#implicit_dependency_names" do
    it "is empty when nothing needs to be silently installed" do
      allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(false)
      allow(DevelopmentTools).to receive_messages(needs_build_formulae?: false, needs_libc_formula?: false)

      expect(collector.implicit_dependency_names).to eq(Set.new)
    end

    context "with downloads" do
      sig { returns(T::Array[String]) }
      let(:names) do
        strategies = [BazaarDownloadStrategy, CVSDownloadStrategy, FossilDownloadStrategy, GitDownloadStrategy,
                      HomebrewCurlDownloadStrategy, MercurialDownloadStrategy, SubversionDownloadStrategy]
        downloads = %w[7z bz2 lha lz lzh rar xz zip zst].product([CurlDownloadStrategy]) + ["tar"].product(strategies)
        downloads.flat_map do |extension, strategy|
          resource = Resource.new
          resource.url("https://brew.sh/foo.#{extension}")
          resource.download_strategy = strategy
          Array(collector.add(resource)).compact.map(&:name)
        end
      end

      it "includes every dependency that a download can add", :every_os do
        expect(collector.implicit_dependency_names(downloads: true)).to include("breezy", "lzip", *names)
      end
    end
  end
end
