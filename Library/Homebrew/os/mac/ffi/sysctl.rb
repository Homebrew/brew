# typed: strict
# frozen_string_literal: true

require "os/mac/ffi/native_library"

module OS
  module Mac
    module FFI
      # sysctl wrapper, to read values without spawning `sysctl`.
      module Sysctl
        extend NativeLibrary

        use_library "/usr/lib/libSystem.B.dylib"

        # Reads an integer key. Returns `0` for unknown keys, like `sysctl -n <key>` converted with `to_i`.
        sig { params(key: String).returns(Integer) }
        def self.integer(key)
          value = Fiddle::Pointer.malloc(Fiddle::SIZEOF_INT64_T, Fiddle::RUBY_FREE)
          size = Fiddle::Pointer.malloc(Fiddle::SIZEOF_SIZE_T, Fiddle::RUBY_FREE)
          size[0, Fiddle::SIZEOF_SIZE_T] = [Fiddle::SIZEOF_INT64_T].pack("J")
          result = function(
            "sysctlbyname",
            [Fiddle::TYPE_CONST_STRING, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP, Fiddle::TYPE_VOIDP,
             Fiddle::TYPE_SIZE_T],
            Fiddle::TYPE_INT,
          ).call(key, value, size, nil, 0)
          return 0 unless result.zero?

          case size[0, Fiddle::SIZEOF_SIZE_T].unpack1("J")
          when Fiddle::SIZEOF_INT32_T then value[0, Fiddle::SIZEOF_INT32_T].unpack1("l")
          when Fiddle::SIZEOF_INT64_T then value[0, Fiddle::SIZEOF_INT64_T].unpack1("q")
          else 0
          end
        end
      end
    end
  end
end
