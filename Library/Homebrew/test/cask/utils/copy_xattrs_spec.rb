# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/xattr"

RSpec.describe "cask/utils/copy_xattrs.rb", :integration_test, :needs_macos, type: :system do
  sig { params(name: String).returns(String) }
  def file_with_xattr(name)
    file = mktmpdir/name
    file.write(name)
    MacOS::FFI.set_xattr(file.to_s, "com.homebrew.test.#{name}", name)
    file.to_s
  end

  it "replaces the destination's extended attributes with the source's" do
    destination = file_with_xattr("destination")

    _, _, status = ruby_script(HOMEBREW_LIBRARY_PATH/"cask/utils/copy_xattrs.rb",
                               file_with_xattr("source"), destination,
                               env: { "HOMEBREW_BUNDLER_VERSION" => HOMEBREW_BUNDLER_VERSION })

    expect([status.success?, MacOS::FFI.list_xattrs(destination).grep(/\Acom\.homebrew\.test\./)])
      .to eq([true, ["com.homebrew.test.source"]])
  end
end
