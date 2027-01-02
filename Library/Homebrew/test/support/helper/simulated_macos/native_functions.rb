# typed: strict
# frozen_string_literal: true

require "fiddle"
require "fileutils"
require "securerandom"
require "os/mac/ffi/native_library"
require "utils/popen"

module Test
  module Helper
    module SimulatedMacOS
      # Stand-ins for the functions that Homebrew calls in the libraries that only a Mac has.
      # Every object that they return is a pointer to a string, such as a path or a class name.
      module NativeFunctions
        CODE_REQUIREMENT_FAILED = -67050
        CODE_NOT_FOUND = -67068

        # Pointers do not stop the garbage collector from freeing these.
        @objects = T.let([], T::Array[String])
        @xattrs = T.let({}, T::Hash[String, T::Hash[String, String]])

        sig { params(string: String).returns(Fiddle::Pointer) }
        def self.object(string)
          @objects << string.dup
          Fiddle::Pointer[@objects.fetch(-1)]
        end

        sig { params(result: Fiddle::Pointer, object: Fiddle::Pointer).returns(Integer) }
        def self.store(result, object)
          result[0, Fiddle::SIZEOF_VOIDP] = [object.to_i].pack("J")
          0
        end

        # Callers first ask for the size of a value by leaving out the buffer.
        sig { params(buffer: T.nilable(Fiddle::Pointer), value: String).returns(Integer) }
        def self.fill(buffer, value)
          buffer[0, value.bytesize] = value if buffer
          value.bytesize
        end

        sig { params(path: String).returns(T::Hash[String, String]) }
        def self.xattrs(path) = (@xattrs[File.realpath(path)] ||= {})

        sig { params(code: Fiddle::Pointer).returns(String) }
        def self.code_requirement(code) = "identifier \"com.apple.#{File.basename(code.to_s)}\""

        functions = {
          "CFRelease"                        => ->(_object) {},
          "CFStringCreateWithCString"        => ->(_allocator, string, _encoding) { object(string) },
          "CFDictionaryCreate"               => ->(*) { object("dictionary") },
          "CFURLCreateWithFileSystemPath"    => ->(_allocator, path, _style, _is_directory) { path },
          "CFURLSetResourcePropertyForKey"   => lambda do |url, _key, _value, _error|
            next false unless File.exist?(url.to_s)

            quarantined_at = Time.now.to_i.to_s(16)
            xattrs(url.to_s)["com.apple.quarantine"] = "0083;#{quarantined_at};;#{SecureRandom.uuid}"
            true
          end,
          "SecStaticCodeCreateWithPath"      => lambda do |path, _flags, result|
            File.exist?(path.to_s) ? store(result, path) : CODE_NOT_FOUND
          end,
          "SecCodeCopyDesignatedRequirement" => lambda do |code, _flags, result|
            store(result, object(code_requirement(code)))
          end,
          "SecRequirementCopyString"         => ->(requirement, _flags, result) { store(result, requirement) },
          "SecRequirementCreateWithString"   => ->(string, _flags, result) { store(result, string) },
          "SecStaticCodeCheckValidity"       => lambda do |code, _flags, requirement|
            next CODE_REQUIREMENT_FAILED if requirement.to_s != code_requirement(code)

            0
          end,
          "_dyld_shared_cache_contains_path" => ->(_path) { false },
          "objc_getClass"                    => ->(name) { object(name) },
          "sel_registerName"                 => ->(name) { object(name) },
          "objc_msgSend"                     => lambda do |receiver, selector, *arguments|
            case selector.to_s
            when "fileURLWithPath:" then arguments.fetch(0)
            when "runningApplicationWithProcessIdentifier:" then Fiddle::Pointer.new(0)
            when "trashItemAtURL:resultingItemURL:error:"
              path, result = arguments
              FileUtils.mv path.to_s, "#{path}.trashed"
              store(result, object("#{path}.trashed")).zero?
            else receiver
            end
          end,
          "proc_pidinfo"                     => lambda do |pid, _flavor, _argument, buffer, size|
            parent_pid, real_uid = if pid == 1
              # Containers can run this as another user.
              [0, 0]
            else
              Utils.popen_read("ps", "-o", "ppid=", "-o", "ruid=", "-p", pid.to_s, err: :close).split.map(&:to_i)
            end
            next 0 if real_uid.nil?

            buffer[4, 4] = [parent_pid].pack("L")
            buffer[44, 4] = [real_uid].pack("L")
            size
          end,
          "listxattr"                        => lambda do |path, names, *|
            fill(names, xattrs(path).keys.map { |name| "#{name}\0" }.join)
          end,
          "getxattr"                         => lambda do |path, name, value, *|
            fill(value, xattrs(path).fetch(name) { raise Errno::ENODATA })
          end,
          "setxattr"                         => lambda do |path, name, value, size, *|
            xattrs(path)[name] = value ? value[0, size] : ""
            0
          end,
          "removexattr"                      => lambda do |path, name, *|
            xattrs(path).delete(name) || raise(Errno::ENODATA)
            0
          end,
        }
        FUNCTIONS = T.let(functions.freeze, T::Hash[String, Proc])

        class StandIn < Fiddle::Function
          sig { params(implementation: Proc).void }
          def initialize(implementation)
            super(0, [], Fiddle::TYPE_VOID)
            @implementation = implementation
          end

          sig { params(arguments: T.untyped).returns(T.untyped) }
          def call(*arguments)
            @implementation.call(*arguments)
          rescue SystemCallError => e
            Fiddle.last_error = e.errno
            -1
          end
        end

        # Each constant holds a pointer to its own name.
        module Constants
          sig { params(name: String).returns(Integer) }
          def [](name)
            NativeFunctions.object([NativeFunctions.object(name).to_i].pack("J")).to_i
          end
        end

        private

        sig { params(name: String, argument_types: T::Array[Integer], return_type: Integer).returns(Fiddle::Function) }
        def function(name, argument_types, return_type)
          implementation = FUNCTIONS[name]
          implementation ? StandIn.new(implementation) : super
        end
      end
    end
  end
end

OS::Mac::FFI::NativeLibrary.prepend(Test::Helper::SimulatedMacOS::NativeFunctions)
