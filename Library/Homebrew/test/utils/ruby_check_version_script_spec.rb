# typed: true
# frozen_string_literal: true

RSpec.describe Utils do
  describe "ruby_check_version_script", :integration_test do
    subject do
      # We intentionally don't use the shebang in this script as portable Ruby
      # is usually not in PATH. This aligns with how we run the script in brew.
      ruby_script(
        HOMEBREW_LIBRARY_PATH/"utils/ruby_check_version_script.rb", required_ruby_version,
        env: %w[HOMEBREW_DEVELOPER HOMEBREW_USE_RUBY_FROM_PATH].to_h { |key| [key, ENV.fetch(key, nil)] }
      ).last.success?
    end

    # Not `ruby_script`: its coverage reporting needs Ruby's own JSON rather than the one in `ruby_lib`.
    let(:usable_ruby) do
      homebrew_env = ENV.select { |key, _| key.start_with?("HOMEBREW_") }
      Bundler.with_unbundled_env do
        ENV.delete_if { |key,| key.start_with?("HOMEBREW_") }
        ENV.update(homebrew_env)
        SystemCommand.quiet_system RUBY_PATH, "--enable-frozen-string-literal", "--disable=gems,did_you_mean,rubyopt",
                                   "-I", ruby_lib, "#{HOMEBREW_LIBRARY_PATH}/utils/ruby_check_version_script.rb",
                                   required_ruby_version
      end
    end

    let(:required_ruby_version) { "1.2.3" }
    let(:ruby_lib) { mktmpdir }

    before do
      ENV.delete("HOMEBREW_DEVELOPER")
      ENV.delete("HOMEBREW_USE_RUBY_FROM_PATH")
    end

    describe "with the running Ruby version" do
      let(:required_ruby_version) { RUBY_VERSION }

      it { is_expected.to be true }

      test_each_hash({
        "2.18.2" => false,
        "2.18.3" => true,
        "2.19.1" => false,
        "2.19.2" => true,
      }) do |version, supported|
        it "returns #{supported} with JSON #{version}" do
          (ruby_lib/"json.rb").write(%Q(module JSON; VERSION = "#{version}"; end))

          expect(usable_ruby).to be(supported)
        end
      end
    end

    describe "succeeds on newer mismatched major/minor required Ruby version and configured environment" do
      let(:required_ruby_version) { "2.0.0" }

      before do
        ENV["HOMEBREW_DEVELOPER"] = "1"
        ENV["HOMEBREW_USE_RUBY_FROM_PATH"] = "1"
      end

      it { is_expected.to be true }
    end

    describe "fails on mismatched major/minor required Ruby version" do
      let(:required_ruby_version) { "1.2.3" }

      it { is_expected.to be false }
    end

    describe "fails on invalid required Ruby version" do
      let(:required_ruby_version) { "fish" }

      it { is_expected.to be false }
    end

    it "fails without a required Ruby version" do
      _, stderr, status = ruby_script(HOMEBREW_LIBRARY_PATH/"utils/ruby_check_version_script.rb")

      expect([status.success?, stderr]).to match([false, /No Ruby version passed! \(RuntimeError\)/])
    end
  end
end
