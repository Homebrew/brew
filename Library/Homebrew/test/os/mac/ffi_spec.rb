# typed: strict
# frozen_string_literal: true

require "os/mac/ffi"

RSpec.describe MacOS::FFI, :needs_macos do
  it "loads the macOS FFI wrapper modules" do
    expect([
      MacOS::FFI::CoreFoundation,
      MacOS::FFI::Foundation,
      MacOS::FFI::LaunchServices,
      MacOS::FFI::NativeLibrary,
      MacOS::FFI::ObjectiveC,
    ]).to all(be_a(Module))
  end
end
