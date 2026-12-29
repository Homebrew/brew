# typed: true
# frozen_string_literal: true

require "utils/backtrace"

RSpec.describe Utils::Backtrace do
  let(:backtrace_no_sorbet_paths) do
    [
      "/Library/Homebrew/downloadable.rb:75:in",
      "/Library/Homebrew/downloadable.rb:50:in",
      "/Library/Homebrew/cmd/fetch.rb:236:in",
      "/Library/Homebrew/cmd/fetch.rb:201:in",
      "/Library/Homebrew/cmd/fetch.rb:178:in",
      "/Library/Homebrew/simulate_system.rb:29:in",
      "/Library/Homebrew/cmd/fetch.rb:166:in",
      "/Library/Homebrew/cmd/fetch.rb:163:in",
      "/Library/Homebrew/cmd/fetch.rb:163:in",
      "/Library/Homebrew/cmd/fetch.rb:94:in",
      "/Library/Homebrew/cmd/fetch.rb:94:in",
      "/Library/Homebrew/brew.rb:94:in",
    ]
  end

  let(:backtrace_with_sorbet_paths) do
    [
      "/Library/Homebrew/downloadable.rb:75:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/_methods.rb:270:in",
      "/Library/Homebrew/downloadable.rb:50:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/_methods.rb:270:in",
      "/Library/Homebrew/cmd/fetch.rb:236:in",
      "/Library/Homebrew/cmd/fetch.rb:201:in",
      "/Library/Homebrew/cmd/fetch.rb:178:in",
      "/Library/Homebrew/simulate_system.rb:29:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/call_validation.rb:157:in",
      "/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime-0.5.10461/lib/_methods.rb:270:in",
      "/Library/Homebrew/cmd/fetch.rb:166:in",
      "/Library/Homebrew/cmd/fetch.rb:163:in",
      "/Library/Homebrew/cmd/fetch.rb:163:in",
      "/Library/Homebrew/cmd/fetch.rb:94:in",
      "/Library/Homebrew/cmd/fetch.rb:94:in",
      "/Library/Homebrew/brew.rb:94:in",
    ]
  end

  let(:backtrace_with_sorbet_error) do
    backtrace_with_sorbet_paths.drop(1)
  end

  def exception_with(backtrace:)
    exception = StandardError.new
    exception.set_backtrace(backtrace) if backtrace
    exception
  end

  before do
    allow(described_class).to receive(:sorbet_runtime_path)
      .and_return("/Library/Homebrew/vendor/bundle/ruby/2.6.0/gems/sorbet-runtime")
    allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: false))
  end

  it "handles nil backtrace" do
    exception = exception_with backtrace: nil
    expect(described_class.clean(exception)).to be_nil
  end

  it "identifies the tap responsible for a frame in an external command" do
    tap = Tap.fetch("example", "tools")
    error = exception_with backtrace: ["/brew.rb:1", "#{tap.path}/cmd/tool.rb:42"]
    expect(described_class.tap_for_error(error)).to eq(tap)
  end

  it "is ready to report an error raised before anything has loaded taps" do
    _, stderr, status = Open3.capture3(
      *HOMEBREW_RUBY_EXEC_ARGS, "-I", $LOAD_PATH.join(File::PATH_SEPARATOR), "-rglobal", "-rutils/backtrace",
      "-e", "Utils::Output.issue_reporting_message(Utils::Backtrace.tap_for_error(RuntimeError.new), tier: 1)"
    )

    expect([stderr, status.exitstatus]).to eq(["", 0])
  end

  it "identifies no tap for an error raised outside every tap" do
    error = exception_with backtrace: ["/brew.rb:1", "/Library/Homebrew/cmd/fetch.rb:94:in"]
    expect(described_class.tap_for_error(error)).to be_nil
  end

  it "handles empty array backtrace" do
    exception = exception_with backtrace: []
    expect(described_class.clean(exception)).to eq []
  end

  it "removes sorbet paths when top error is not from sorbet" do
    exception = exception_with backtrace: backtrace_with_sorbet_paths
    expect(described_class.clean(exception)).to eq backtrace_no_sorbet_paths
  end

  it "includes sorbet paths when top error is not from sorbet and verbose is set" do
    allow(Context).to receive(:current).and_return(Context::ContextStruct.new(verbose: true))
    exception = exception_with backtrace: backtrace_with_sorbet_paths
    expect(described_class.clean(exception)).to eq backtrace_with_sorbet_paths
  end

  it "doesn't change backtrace when error is from sorbet" do
    exception = exception_with backtrace: backtrace_with_sorbet_error
    expect(described_class.clean(exception)).to eq backtrace_with_sorbet_error
  end
end
