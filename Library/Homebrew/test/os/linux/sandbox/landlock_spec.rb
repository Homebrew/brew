# typed: strict
# frozen_string_literal: true

require "sandbox"

RSpec.describe Sandbox::Landlock do
  describe "system call wrappers" do
    # Stands in for the addresses that `dlopen(3)` resolves in the C library.
    sig { returns(T::Hash[String, Integer]) }
    def libc = { "syscall" => 1, "prctl" => 2, "open" => 3, "close" => 4 }

    # A subclass starts without the parent's memoised C library functions.
    sig { returns(T.class_of(Sandbox::Landlock)) }
    def backend = Class.new(described_class)

    # Replaces a C library function so that no real system call can change the test process.
    sig { params(name: String, arguments: T::Array[T.any(Integer, String)], result: Integer).void }
    def expect_libc_call(name, arguments, result)
      function = instance_double(Fiddle::Function)
      allow(Fiddle::Function).to receive(:new).with(libc.fetch(name), any_args).and_return(function)
      expect(function).to receive(:call).with(*arguments).and_return(result)
    end

    before do
      require "fiddle"
      allow(Fiddle).to receive(:dlopen).with(nil).and_return(libc)
    end

    it "adds a rule to a ruleset with the landlock_add_rule system call" do
      landlock_add_rule = 445
      expect_libc_call("syscall", [landlock_add_rule, 3, 1, "attributes", 0], 0)

      expect(backend.landlock_add_rule(3, 1, "attributes", 0)).to eq(0)
    end

    it "enforces a ruleset with the landlock_restrict_self system call" do
      landlock_restrict_self = 446
      expect_libc_call("syscall", [landlock_restrict_self, 3, 0], -1)

      expect(backend.landlock_restrict_self(3, 0)).to eq(-1)
    end

    it "gives up the ability to gain privileges with prctl" do
      pr_set_no_new_privs = 38
      expect_libc_call("prctl", [pr_set_no_new_privs, 1, 0, 0, 0], 0)

      expect(backend.set_no_new_privileges).to eq(0)
    end

    it "opens a path as a close-on-exec reference that cannot be read or written" do
      o_path = 010000000
      o_cloexec = 02000000
      expect_libc_call("open", ["/usr/lib", o_path | o_cloexec], 5)

      expect(backend.open_path("/usr/lib")).to eq(5)
    end

    it "closes a file descriptor" do
      expect_libc_call("close", [5], 0)

      expect(backend.close_file_descriptor(5)).to eq(0)
    end

    it "reports the error number that the last system call left behind" do
      allow(Fiddle).to receive(:last_error).and_return(Errno::EACCES::Errno)

      expect(backend.last_error).to eq(Errno::EACCES::Errno)
    end
  end

  context "with every system call replaced" do
    sig { returns(Sandbox) }
    let(:sandbox) { Sandbox.new }

    sig { returns(Integer) }
    def ruleset_fd = 17

    sig { returns(Integer) }
    def path_fd = 18

    # Prepares the backend the way `Sandbox#run` does before it forks.
    sig { params(tmpdir: Pathname).returns(Sandbox::Landlock) }
    def prepared_landlock(tmpdir = mktmpdir)
      landlock = described_class.new(sandbox.profile)
      landlock.command(["true"], tmpdir.to_s)
      landlock
    end

    before do
      described_class.reset_state!
      allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(true)
      # A real system call here would restrict the test process itself.
      allow(described_class).to receive_messages(
        landlock_create_ruleset: ruleset_fd, landlock_add_rule: 0, landlock_restrict_self: 0,
        set_no_new_privileges: 0, open_path: path_fd, close_file_descriptor: 0, last_error: Errno::EPERM::Errno
      )
      kernel_abi = 6
      allow(described_class).to receive(:landlock_create_ruleset).with(nil, 0, 1).and_return(kernel_abi)
    end

    after { described_class.reset_state! }

    describe "::failure_reason" do
      it "explains that Linux sandboxing is disabled" do
        allow(Homebrew::EnvConfig).to receive(:sandbox_linux?).and_return(false)

        expect(described_class.failure_reason).to eq("Landlock cannot be used because Linux sandboxing is disabled.")
      end

      it "is unspecific when the kernel rejects Landlock for an unexpected reason" do
        allow(described_class).to receive(:landlock_create_ruleset).with(nil, 0, 1).and_return(-1)

        expect(described_class.failure_reason).to eq("Landlock is not available.")
      end
    end

    describe "#readable_paths" do
      it "leaves out a path that it is not permitted to inspect" do
        parent = mktmpdir.realpath
        %w[denied readable unreadable].each { |name| (parent/name).mkpath }
        allow(File).to receive(:lstat).and_call_original
        allow(File).to receive(:lstat).with("#{parent}/unreadable").and_raise(Errno::EACCES)
        # The host may not permit inspecting the rest of its root directory either.
        allow(Dir).to receive(:foreach).and_call_original
        allow(Dir).to receive(:foreach).with("/").and_yield(parent.each_filename.first)

        readable_paths = described_class.new(sandbox.profile).readable_paths([parent/"denied"])

        expect(readable_paths.select { |path| path.start_with?(parent.to_s) }).to eq(["#{parent}/readable"])
      end
    end

    describe "#apply!" do
      # Records the file descriptors that the backend closes, in order.
      sig { returns(T::Array[Integer]) }
      def closed_file_descriptors
        closed = T.let([], T::Array[Integer])
        allow(described_class).to receive(:close_file_descriptor) do |file_descriptor|
          closed << file_descriptor
          0
        end
        closed
      end

      it "closes every path that it opens for a rule, then the ruleset" do
        opened = T.let([], T::Array[Integer])
        allow(described_class).to receive(:open_path) { opened.push(path_fd + opened.size).last }
        closed = closed_file_descriptors

        prepared_landlock.apply!

        expect(closed).to eq([*opened, ruleset_fd]).and include(path_fd)
      end

      it "does not restrict reading for a denied path that does not exist" do
        sandbox.deny_read_path(mktmpdir/"missing")
        handled_access = T.let(nil, T.nilable(Integer))
        allow(described_class).to receive(:landlock_create_ruleset).with(instance_of(String), 8, 0) do |attributes|
          handled_access = attributes.unpack1("Q")
          ruleset_fd
        end

        prepared_landlock.apply!

        execute_and_read_access = 0x1 | 0x4 | 0x8
        expect(handled_access&.nobits?(execute_and_read_access)).to be(true)
      end

      it "fails without closing anything when the ruleset cannot be created" do
        allow(described_class).to receive(:landlock_create_ruleset).with(instance_of(String), 8, 0).and_return(-1)
        allow(described_class).to receive(:close_file_descriptor).and_raise("there is no file descriptor to close")

        expect { prepared_landlock.apply! }.to raise_error(Errno::EPERM, /landlock_create_ruleset/)
      end

      it "closes the ruleset when a path cannot be opened" do
        allow(described_class).to receive(:open_path).and_return(-1)
        closed = closed_file_descriptors

        expect { prepared_landlock.apply! }
          .to raise_error(Errno::EPERM, /open/)
          .and change { closed.dup }.from([]).to([ruleset_fd])
      end

      it "closes the path and the ruleset when a rule cannot be added" do
        allow(described_class).to receive(:landlock_add_rule).and_return(-1)
        closed = closed_file_descriptors

        expect { prepared_landlock.apply! }
          .to raise_error(Errno::EPERM, /landlock_add_rule/)
          .and change { closed.dup }.from([]).to([path_fd, ruleset_fd])
      end

      it "fails when a file descriptor cannot be closed" do
        allow(described_class).to receive(:close_file_descriptor).and_return(-1)

        expect { prepared_landlock.apply! }.to raise_error(Errno::EPERM, /close/)
      end

      it "fails before enforcing the ruleset when the process cannot give up the ability to gain privileges" do
        allow(described_class).to receive(:set_no_new_privileges).and_return(-1)
        allow(described_class).to receive(:landlock_restrict_self).and_raise("the ruleset must not be enforced")

        expect { prepared_landlock.apply! }.to raise_error(Errno::EPERM, /prctl/)
      end

      it "fails when the ruleset cannot be enforced" do
        allow(described_class).to receive(:landlock_restrict_self).and_return(-1)

        expect { prepared_landlock.apply! }.to raise_error(Errno::EPERM, /landlock_restrict_self/)
      end
    end
  end
end
