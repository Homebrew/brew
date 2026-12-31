# typed: strict
# frozen_string_literal: true

require "development_tools"
require "fiddle"
require "plist"
require "system_command"
require "test/support/helper/simulated_macos/native_functions"
require "utils/socket"

module Test
  module Helper
    # Stands in for what the tests for macOS use of a Mac and skips those that turn out to
    # need more of one, for when `brew tests` runs them on Linux by simulating macOS.
    module SimulatedMacOS
      # Unlike an exception, a `throw` cannot be mistaken for one that the example expects or rescues.
      sig { params(missing: T.any(String, Pathname)).returns(T.noreturn) }
      def self.skip_example!(missing)
        RSpec::Core::Pending.mark_skipped!(RSpec.current_example, "Needs #{missing} from a Mac.")
        throw :needs_a_mac
      end

      module Linker
        extend T::Helpers

        requires_ancestor { T.class_of(Utils) }

        sig {
          type_parameters(:U)
            .params(
              args:    T.nilable(T.any(String, Pathname, T::Hash[String, String])),
              options: Object,
              block:   T.nilable(T.proc.params(arg0: IO).returns(T.type_parameter(:U))),
            ).returns(T.any(T.type_parameter(:U), String))
        }
        def popen_read(*args, **options, &block)
          args = ["echo", '{"version": "1267"}'] if args == ["/usr/bin/ld", "-version_details"]

          super
        end
      end

      module Libraries
        extend T::Helpers

        requires_ancestor { T.class_of(Fiddle) }

        sig { params(library: T.nilable(String), flags: Integer).returns(Fiddle::Handle) }
        def dlopen(library = nil, *flags)
          # Loading nothing returns the process itself, which includes the C library.
          return super(nil).extend(NativeFunctions::Constants) if library&.start_with?("/System/Library/Frameworks/")

          library = nil if library == "/usr/lib/libSystem.B.dylib"
          super
        end
      end

      module Commands
        extend T::Helpers

        requires_ancestor { SystemCommand }

        BINARY_PLIST_MARKER = "bplist00"

        # Encoding the XML is enough to stand in for a property list that only a Mac's tools can read.
        sig { params(path: T.any(String, Pathname)).returns(String) }
        def self.plist_xml(path)
          xml = File.binread(path)
          xml = xml.delete_prefix(BINARY_PLIST_MARKER).unpack1("m").to_s if xml.start_with?(BINARY_PLIST_MARKER)
          SimulatedMacOS.skip_example!("plutil") unless xml.start_with?("<")

          xml
        end

        # Return the output of a command or `nil` if it fails.
        stand_ins = {
          "PlistBuddy" => lambda do |_, command, file|
            Plist.parse_xml(Commands.plist_xml(file))[command.delete_prefix("Print ")]
          end,
          "ditto"      => ->(*, archive, directory) { Commands.extract_zip(archive, directory) },
          "hdiutil"    => lambda do |subcommand, *, path|
            SimulatedMacOS.skip_example!("hdiutil") if subcommand != "imageinfo"

            trailer_size = 512
            size = File.size(path)
            "UDZO" if size >= trailer_size && File.binread(path, 4, size - trailer_size) == "koly"
          end,
          "plutil"     => lambda do |_, format, *, path|
            xml = Commands.plist_xml(path)
            next xml if format == "xml1"

            File.binwrite(path, "#{BINARY_PLIST_MARKER}#{[xml].pack("m0")}")
            ""
          end,
          "xattr"      => lambda do |option, name = "", *values|
            case option
            when "-p" then NativeFunctions.xattrs(values.fetch(0))[name]
            when "-d" then NativeFunctions.xattrs(values.fetch(0)).delete(name)
            when "-w"
              value, *files = values
              files.each { |file| NativeFunctions.xattrs(file)[name] = value }
              ""
            else ""
            end
          rescue Errno::ENOENT
            nil
          end,
        }
        STAND_INS = T.let(stand_ins.freeze, T::Hash[String, Proc])

        # Like `ditto`, this reads each file after its own header rather than from the
        # directory at the end. It does not decompress, as no archive in the tests needs it.
        sig { params(archive: String, directory: String).returns(String) }
        def self.extract_zip(archive, directory)
          File.open(archive, "rb") do |zip|
            while zip.read(4) == "PK\x03\x04"
              sizes = zip.read(26).to_s.unpack("x14Vx4v2").map(&:to_i)
              name = zip.read(sizes.fetch(1)).to_s
              zip.seek(sizes.fetch(2), IO::SEEK_CUR)
              path = Pathname(directory)/(name.split("/") - [".."]).join("/")
              (name.end_with?("/") ? path : path.dirname).mkpath
              path.binwrite(zip.read(sizes.fetch(0)).to_s) unless name.end_with?("/")
            end
          end
          ""
        end

        sig { returns(SystemCommand::Result) }
        def run!
          name = File.basename(executable.to_s)
          arguments = args.map(&:to_s)
          if name == "xargs" && arguments.fetch(2, "").end_with?("/xattr")
            name = "xattr"
            arguments = arguments.drop(3) + input.join.split("\0")
          end

          if (stand_in = STAND_INS[name])
            output = stand_in.call(*arguments)
            result = output ? "printf" : "false"
            @executable = T.let(result, T.nilable(T.any(String, Pathname)))
            @args = T.let(["%s", output.to_s], T.nilable(T::Array[T.any(String, Integer, Float, Pathname)]))
            @input = T.let([], T.nilable(T::Array[String]))
          elsif which(executable.to_s).nil?
            SimulatedMacOS.skip_example!(executable)
          elsif name == "xargs"
            # GNU's `chmod` only has an option for not following links in newer versions.
            @args = args - ["-h"]
          elsif name == "cp"
            # GNU's version cannot be told to clone files.
            @args = args - ["-c"]
          elsif name == "ln"
            # GNU's version has another name for not following a link to a directory.
            @args = args.map { |argument| argument.to_s.sub(/\A-h\z/, "-n") }
          end

          super
        end
      end

      module Tools
        extend T::Helpers

        requires_ancestor { T.class_of(DevelopmentTools) }

        sig { params(tool: T.any(String, Symbol)).returns(T.nilable(Pathname)) }
        def locate(tool)
          return Pathname("/usr/bin/xattr") if tool == "xattr"

          super
        end
      end

      module SocketAddresses
        extend T::Helpers

        requires_ancestor { T.class_of(Utils::UNIXSocketExt) }

        # The kernel is still Linux's, which cannot read an address laid out for macOS.
        sig { params(path: String).returns(String) }
        def sockaddr_un(path)
          super
          Socket.sockaddr_un(path)
        end
      end
    end
  end
end

Utils.singleton_class.prepend(Test::Helper::SimulatedMacOS::Linker)
Fiddle.singleton_class.prepend(Test::Helper::SimulatedMacOS::Libraries)
SystemCommand.prepend(Test::Helper::SimulatedMacOS::Commands)
DevelopmentTools.singleton_class.prepend(Test::Helper::SimulatedMacOS::Tools)
Utils::UNIXSocketExt.singleton_class.prepend(Test::Helper::SimulatedMacOS::SocketAddresses)
RSpec.configure do |config|
  # For what the above cannot detect, such as a tool that an example runs itself.
  config.define_derived_metadata(:needs_mac_tools) { |metadata| metadata[:skip] = "Needs tools from a Mac." }
  config.around { |example| catch(:needs_a_mac) { example.run } }
end
