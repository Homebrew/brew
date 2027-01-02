# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox do
  sig { returns(Sandbox) }
  subject(:sandbox) { described_class.new }

  # Whether each write rule allows or denies writing, with its path and filter type.
  sig { returns(T::Array[[T::Boolean, T.nilable(String), T.nilable(Symbol)]]) }
  def write_rules
    sandbox.profile
           .rules
           .select { |rule| rule.operation == "file-write*" }
           .map { |rule| [rule.allow, rule.filter&.path, rule.filter&.type] }
  end

  specify "#allow_write rejects an unknown path filter type" do
    expect { sandbox.allow_write(path: "/foo", type: :glob) }
      .to raise_error(ArgumentError, "Invalid path filter type: glob")
  end

  specify "#allow_write_temp_and_cache allows writing to the temporary directory and the cache", :every_os do
    sandbox.allow_write_temp_and_cache

    expect(write_rules).to include([true, HOMEBREW_TEMP.realpath.to_s, :subpath],
                                   [true, HOMEBREW_CACHE.realpath.to_s, :subpath])
  end

  specify "#deny_write_homebrew_repository denies writing to a whole repository outside the prefix" do
    repository = mktmpdir.realpath
    stub_const("HOMEBREW_REPOSITORY", repository)

    sandbox.deny_write_homebrew_repository

    expect(write_rules).to include([false, repository.to_s, :subpath])
  end

  context "with version control files in the home directory", :every_os do
    sig { returns(Pathname) }
    let(:home) { mktmpdir.realpath }

    before { allow(Dir).to receive(:home).with(ENV.fetch("USER")).and_return(home.to_s) }

    specify "#allow_cvs allows writing to the CVS password file" do
      FileUtils.touch home/".cvspass"

      sandbox.allow_cvs

      expect(write_rules.map { |rule| rule.first(2) }).to eq [[true, "#{home}/.cvspass"]]
    end

    specify "#allow_fossil allows writing to the Fossil settings and their journal" do
      FileUtils.touch [home/".fossil", home/".fossil-journal"]

      sandbox.allow_fossil

      expect(write_rules.map { |rule| rule.first(2) })
        .to eq [[true, "#{home}/.fossil"], [true, "#{home}/.fossil-journal"]]
    end
  end

  context "with a formula" do
    sig { returns(Formula) }
    let(:f) { formula("foo", url: "https://brew.sh/foo-1.0.tar.gz") }

    specify "#allow_write_cellar allows writing to the formula's rack, `etc` and `var`" do
      prefix = HOMEBREW_PREFIX.realpath

      sandbox.allow_write_cellar(f)

      expect(write_rules)
        .to eq [prefix/"Cellar/foo", prefix/"etc", prefix/"var"].map { |path| [true, path.to_s, :subpath] }
    end

    specify "#allow_write_log allows writing to the formula's logs" do
      sandbox.allow_write_log(f)

      expect(write_rules).to eq [[true, "#{HOMEBREW_LOGS.parent.realpath}/logs/foo", :subpath]]
    end
  end
end
