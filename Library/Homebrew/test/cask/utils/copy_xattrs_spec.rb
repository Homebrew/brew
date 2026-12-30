# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/xattr"

RSpec.describe "cask/utils/copy_xattrs.rb", :needs_macos, type: :system do
  sig { params(name: String).returns(String) }
  def file_with_xattr(name)
    file = mktmpdir/name
    file.write(name)
    MacOS::FFI.set_xattr(file.to_s, "com.homebrew.test.#{name}", name)
    file.to_s
  end

  it "replaces the destination's extended attributes with the source's" do
    destination = file_with_xattr("destination")

    stub_const("ARGV", [file_with_xattr("source"), destination])

    load (HOMEBREW_LIBRARY_PATH/"cask/utils/copy_xattrs.rb").to_s

    expect(MacOS::FFI.list_xattrs(destination).grep(/\Acom\.homebrew\.test\./)).to eq(["com.homebrew.test.source"])
  end
end
