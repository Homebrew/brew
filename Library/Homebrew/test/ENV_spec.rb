# typed: true
# frozen_string_literal: true

require "extend/ENV"

RSpec.describe "ENV" do
  subject(:env) { {}.extend(EnvActivation).extend(described_class) }

  it "configures the process environment", :integration_test do
    expect do
      brew "ruby", "-e", <<~RUBY
        require "extend/ENV"
        ENV.activate_extensions!
        ENV.setup_build_environment(build_bottle: true, bottle_arch: Hardware.oldest_cpu.to_s, debug_symbols: true)
        puts ENV.build_bottle?, ENV.bottle_arch, ENV.debug_symbols?
      RUBY
    end.to output("true\n#{Hardware.oldest_cpu}\ntrue\n").to_stdout.and not_to_output.to_stderr.and be_a_success
  end

  it "loads build state without preloading formula" do
    ENV["HOMEBREW_SORBET_RUNTIME"] = "1"

    expect(Utils.popen_read(*HOMEBREW_RUBY_EXEC_ARGS,
                            "-I", $LOAD_PATH.join(File::PATH_SEPARATOR), "-rglobal",
                            "-e", 'require "extend/ENV/super"; {}.extend(Superenv); puts "loaded"', err: :out))
      .to eq("loaded\n")
  end

  describe "#activate_extensions!" do
    let(:inactive_env) { {}.extend(EnvActivation) }

    it "uses the standard build environment when it is requested", :aggregate_failures do
      inactive_env.activate_extensions!(env: "std")

      expect(inactive_env).to be_a(Stdenv)
      expect(inactive_env).not_to be_a(Superenv)
    end
  end

  shared_examples EnvActivation do
    include Context

    it "keeps compiler choices separate for copied environments" do
      subject.clang
      copy = subject.dup.extend(EnvActivation).extend(described_class)
      copy.public_send(:"gcc-9")

      expect([subject.compiler, copy.compiler]).to eq([:clang, "gcc-9"])
    end

    it "preserves the compiler when a copied environment is activated later" do
      subject.clang
      copy = subject.dup
      subject.public_send(:"gcc-9")
      copy.extend(EnvActivation).extend(described_class)

      expect([subject.compiler, copy.compiler]).to eq(["gcc-9", :clang])
    end

    it "supports switching compilers" do
      subject.clang
      expect([subject["LD"], subject["CC"]]).to match([be_nil, eq(subject["OBJC"])])
    end

    describe "#with_build_environment" do
      it "restores the environment" do
        before = subject.dup

        subject.with_build_environment do
          subject["foo"] = "bar"
        end

        expect([subject["foo"], subject]).to match([be_nil, eq(before)])
      end

      it "ensures the environment is restored", :aggregate_failures do
        before = subject.dup

        expect do
          subject.with_build_environment do
            subject["foo"] = "bar"
            raise StandardError
          end
        end.to raise_error(StandardError)

        expect(subject["foo"]).to be_nil
        expect(subject).to eq(before)
      end

      it "returns the value of the block" do
        expect(subject.with_build_environment { 1 }).to eq(1)
      end

      it "does not mutate the interface", :aggregate_failures do
        # Lazy-loaded gems may add methods to Hash without extending this object.
        expected = subject.singleton_methods

        subject.with_build_environment do
          expect(subject.singleton_methods).to eq(expected)
        end

        expect(subject.singleton_methods).to eq(expected)
      end
    end

    describe "#append" do
      it "appends to an existing key" do
        subject["foo"] = "bar"
        subject.append "foo", "1"
        expect(subject["foo"]).to eq("bar 1")
      end

      it "appends to an existing empty key" do
        subject["foo"] = ""
        subject.append "foo", "1"
        expect(subject["foo"]).to eq("1")
      end

      it "appends to a non-existent key" do
        subject.append "foo", "1"
        expect(subject["foo"]).to eq("1")
      end

      # NOTE: This may be a wrong behavior; we should probably reject objects that
      #       do not respond to `#to_str`. For now this documents existing behavior.
      it "coerces a value to a string" do
        subject.append "foo", 42
        expect(subject["foo"]).to eq("42")
      end
    end

    describe "#prepend" do
      it "prepends to an existing key" do
        subject["foo"] = "bar"
        subject.prepend "foo", "1"
        expect(subject["foo"]).to eq("1 bar")
      end

      it "prepends to an existing empty key" do
        subject["foo"] = ""
        subject.prepend "foo", "1"
        expect(subject["foo"]).to eq("1")
      end

      it "prepends to a non-existent key" do
        subject.prepend "foo", "1"
        expect(subject["foo"]).to eq("1")
      end

      # NOTE: this may be a wrong behavior; we should probably reject objects that
      # do not respond to #to_str. For now this documents existing behavior.
      it "coerces a value to a string" do
        subject.prepend "foo", 42
        expect(subject["foo"]).to eq("42")
      end
    end

    describe "#append_path" do
      it "appends to a path" do
        subject.append_path "FOO", "/usr/bin"
        expect { subject.append_path "FOO", "/bin" }
          .to change { subject["FOO"] }.from("/usr/bin").to("/usr/bin#{File::PATH_SEPARATOR}/bin")
      end
    end

    describe "#prepend_path" do
      it "prepends to a path" do
        subject.prepend_path "FOO", "/usr/local"
        expect { subject.prepend_path "FOO", "/usr" }
          .to change { subject["FOO"] }.from("/usr/local").to("/usr#{File::PATH_SEPARATOR}/usr/local")
      end
    end

    example "deparallelize_block_form_restores_makeflags", :aggregate_failures do
      subject["MAKEFLAGS"] = "-j4"

      subject.deparallelize do
        expect(subject["MAKEFLAGS"]).to be_nil
      end

      expect(subject["MAKEFLAGS"]).to eq("-j4")
    end

    describe "#compiler" do
      it "allows switching compilers" do
        subject.public_send(:"gcc-9")
        expect(subject.compiler).to eq("gcc-9")
      end

      it "uses the compiler named by HOMEBREW_CC" do
        subject["HOMEBREW_CC"] = "llvm_clang"

        expect(subject.compiler).to eq(:llvm_clang)
      end

      it "raises an error for an unknown HOMEBREW_CC" do
        subject["HOMEBREW_CC"] = "tcc"

        expect { subject.compiler }.to raise_error(RuntimeError, "Invalid value for HOMEBREW_CC: tcc")
      end

      context "when HOMEBREW_CC names a Homebrew GCC", :no_api do
        before { subject["HOMEBREW_CC"] = "gcc-14" }

        it "uses the versioned GCC formula when it is installed" do
          stub_formula_loader(formula("gcc", url: "https://brew.sh/gcc-15.1.0.tar.gz"))
          versioned_gcc = formula("gcc@14", url: "https://brew.sh/gcc-14.2.0.tar.gz")
          stub_formula_loader(versioned_gcc)
          versioned_gcc.opt_prefix.mkpath

          expect(subject.compiler).to eq(:"gcc-14")
        end

        it "uses the gcc formula when it provides the requested version" do
          gcc = formula("gcc", url: "https://brew.sh/gcc-14.2.0.tar.gz") do
            def version_suffix = "14"
          end
          stub_formula_loader(gcc)
          gcc.opt_prefix.mkpath

          expect(subject.compiler).to eq(:"gcc-14")
        end

        it "raises an error when the GCC formula is not installed" do
          stub_formula_loader(formula("gcc", url: "https://brew.sh/gcc-15.1.0.tar.gz"))
          stub_formula_loader(formula("gcc@14", url: "https://brew.sh/gcc-14.2.0.tar.gz"))

          expect { subject.compiler }.to raise_error(RuntimeError, <<~EOS)
            The requested Homebrew GCC was not installed. You must:
              brew install gcc@14
          EOS
        end

        it "raises an error when the GCC formula is unavailable" do
          expect { subject.compiler }
            .to raise_error(RuntimeError, "Homebrew GCC requested, but formula gcc not found!\n")
        end
      end
    end

    it "reads compiler variables through their reader methods" do
      readers = { cc: "CC", cxx: "CXX", cflags: "CFLAGS", cxxflags: "CXXFLAGS", cppflags: "CPPFLAGS",
                  ldflags: "LDFLAGS", fc: "FC", fflags: "FFLAGS", fcflags: "FCFLAGS" }
      readers.each_value { |variable| subject[variable] = "#{variable} value" }

      expect(readers.to_h { |reader, variable| [variable, subject.public_send(reader)] })
        .to eq(readers.values.to_h { |variable| [variable, "#{variable} value"] })
    end

    describe "#remove_cc_etc" do
      it "removes and returns the compiler variables", :aggregate_failures do
        subject["CC"] = "clang"
        subject["LDFLAGS"] = "-L/usr/local/lib"

        expect(subject.remove_cc_etc).to include("CC" => "clang", "LDFLAGS" => "-L/usr/local/lib", "CXX" => nil)
        expect(subject).not_to include("CC", "LDFLAGS")
      end
    end

    describe "#append_to_rustflags" do
      it "appends to HOMEBREW_RUSTFLAGS" do
        subject["HOMEBREW_RUSTFLAGS"] = "--cap-lints=warn"
        subject.append_to_rustflags "-Ctarget-cpu=native"

        expect(subject["HOMEBREW_RUSTFLAGS"]).to eq("--cap-lints=warn -Ctarget-cpu=native")
      end
    end

    describe "#prepend_create_path" do
      it "creates the directory before prepending it", :aggregate_failures do
        directory = mktmpdir/"pkgconfig"
        subject["FOO"] = "/usr/lib"
        subject.prepend_create_path "FOO", directory

        expect(directory).to be_a_directory
        expect(subject["FOO"]).to eq("#{directory}#{File::PATH_SEPARATOR}/usr/lib")
      end
    end

    describe "#fortran" do
      def gfortran_in(directory)
        gfortran = directory/"gfortran"
        directory.mkpath
        FileUtils.touch gfortran
        gfortran.chmod 0755
        gfortran
      end

      it "keeps the compiler named by FC with a warning", :aggregate_failures do
        subject["FC"] = "ifort"

        expect { subject.fortran }.to output(/Building with an unsupported Fortran compiler/).to_stderr
        expect(subject["F77"]).to eq("ifort")
      end

      it "only warns about an unsupported compiler once", :aggregate_failures do
        subject["FC"] = "ifort"
        expect { subject.fortran }.to output.to_stderr

        expect { subject.fortran }.not_to output.to_stderr
      end

      it "prefers Homebrew's gfortran and gives it the C compiler flags", :aggregate_failures do
        gfortran = gfortran_in(HOMEBREW_PREFIX/"bin")
        subject["CFLAGS"] = "-O2"

        expect { subject.fortran }.to output(<<~EOS).to_stdout
          ==> Using Homebrew-provided Fortran compiler
          This may be changed by setting the `$FC` environment variable.
        EOS
        expect(subject.values_at("FC", "F77")).to all(eq(gfortran.to_s))
        expect(subject.values_at("FCFLAGS", "FFLAGS")).to all(start_with("-O2"))
      end

      it "falls back to a gfortran from the original PATH", :aggregate_failures do
        gfortran = gfortran_in(mktmpdir)
        stub_const("ORIGINAL_PATHS", [gfortran.dirname])

        expect { subject.fortran }
          .to output(a_string_including("Using a Fortran compiler found at #{gfortran}")).to_stdout
        expect(subject["FC"]).to eq(gfortran.to_s)
      end

      it "leaves FC unset when there is no Fortran compiler", :aggregate_failures do
        stub_const("ORIGINAL_PATHS", [])

        expect { subject.fortran }.not_to output.to_stdout
        expect(subject["FC"]).to be_nil
      end
    end

    describe "#sensitive_environment" do
      it "list sensitive environment" do
        subject["SECRET_TOKEN"] = "password"
        expect(subject.sensitive_environment).to include("SECRET_TOKEN")
      end
    end

    describe "#clear_sensitive_environment!" do
      it "removes sensitive environment variables" do
        subject["SECRET_TOKEN"] = "password"
        subject.clear_sensitive_environment!
        expect(subject).not_to include("SECRET_TOKEN")
      end

      it "preserves excepted sensitive environment variables" do
        subject["SECRET_TOKEN"] = "password"
        subject.clear_sensitive_environment!(except: ["SECRET_TOKEN"])
        expect(subject["SECRET_TOKEN"]).to eq("password")
      end

      it "leaves non-sensitive environment variables alone" do
        subject["FOO"] = "bar"
        subject.clear_sensitive_environment!
        expect(subject["FOO"]).to eq "bar"
      end
    end

    describe "#clear_sensitive_environment! with sensitive variables" do
      let(:result) do
        subject.clear_sensitive_environment! do
          subject["FOO"] = "baz"
          subject["OTHER_TOKEN"] = "secret"

          [subject["SECRET_TOKEN"], subject["FOO"]]
        end
      end

      before do
        subject["SECRET_TOKEN"] = "password"
        subject["FOO"] = "bar"
      end

      it "restores the environment after yielding", :aggregate_failures do
        expect(result).to eq([nil, "baz"])
        expect(subject["SECRET_TOKEN"]).to eq("password")
        expect(subject["FOO"]).to eq("bar")
        expect(subject).not_to include("OTHER_TOKEN")
      end
    end

    describe "#clear_sensitive_environment_for_eval!" do
      it "defers HOMEBREW_ secrets to a placeholder", :aggregate_failures do
        subject["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"

        deferred = subject.clear_sensitive_environment_for_eval! { subject["HOMEBREW_PRIVATE_TOKEN"] }

        expect(deferred).not_to eq("glpat-secret")
        expect(deferred).not_to be_empty
        expect(subject.expand_deferred_environment("PRIVATE-TOKEN: #{deferred}")).to eq("PRIVATE-TOKEN: #{deferred}")
      end

      it "never expands a non-HOMEBREW_ secret back to its real value" do
        subject["SECRET_TOKEN"] = "password"
        deferred = subject.clear_sensitive_environment_for_eval! { subject["SECRET_TOKEN"] }

        with_context(deferred_environment_expansion: true) do
          expect(subject.expand_deferred_environment("X: #{deferred}")).not_to include("password")
        end
      end

      it "keeps HOMEBREW_GITHUB_API_TOKEN readable during eval" do
        subject["HOMEBREW_GITHUB_API_TOKEN"] = "gh-token"
        expect(subject.clear_sensitive_environment_for_eval! do
          subject["HOMEBREW_GITHUB_API_TOKEN"]
        end).to eq("gh-token")
      end

      it "restores the environment after yielding" do
        subject["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        subject.clear_sensitive_environment_for_eval! { nil }
        expect(subject["HOMEBREW_PRIVATE_TOKEN"]).to eq("glpat-secret")
      end
    end

    describe "#expand_deferred_environment" do
      it "leaves values without a deferred placeholder unchanged" do
        expect(subject.expand_deferred_environment("PRIVATE-TOKEN: plain")).to eq("PRIVATE-TOKEN: plain")
      end

      it "expands placeholders only during download strategy fetches" do
        subject["HOMEBREW_PRIVATE_TOKEN"] = "glpat-secret"
        deferred = subject.clear_sensitive_environment_for_eval! { subject["HOMEBREW_PRIVATE_TOKEN"] }

        with_context(deferred_environment_expansion: true) do
          expect(subject.expand_deferred_environment("PRIVATE-TOKEN: #{deferred}"))
            .to eq("PRIVATE-TOKEN: glpat-secret")
        end
      end
    end
  end

  describe Stdenv do
    include_examples EnvActivation

    describe "#libxml2" do
      it "is deprecated" do
        expect(env).to receive(:odeprecated)
          .with("ENV.libxml2", "`pkg-config` or explicit include paths")

        env.libxml2
      end
    end

    describe "#remove_macosxsdk", :needs_macos do
      it "removes a deployment target without a minor version" do
        allow(MacOS).to receive(:sdk_path).and_return(nil)
        env["CFLAGS"] = "-O2 -mmacosx-version-min=14"

        env.remove_macosxsdk

        expect(env["CFLAGS"]).to eq("-O2")
      end
    end

    test_each(%w[O0 O1]) do |level|
      describe "##{level}" do
        it "replaces the optimisation level in the compiler flags" do
          env["CFLAGS"] = "-Os -w -pipe"
          env.public_send(level)

          expect(env["CFLAGS"]).to end_with("-w -pipe -#{level}")
        end
      end
    end

    describe "#cxx11" do
      it "selects C++11 and libc++ when building with Clang" do
        env.clang
        env.cxx11

        expect(env["CXX"]).to end_with("clang++ -std=c++11 -stdlib=libc++")
      end

      it "selects C++11 without libc++ when building with GCC" do
        env.public_send(:"gcc-14")
        env.cxx11

        expect(env["CXX"]).to end_with("g++-14 -std=c++11")
      end
    end
  end

  describe Superenv do
    include_examples EnvActivation

    it "initializes deps" do
      expect([env.deps, env.keg_only_deps]).to all(eq([]))
    end

    describe ".shims_path" do
      it "has the compiler shim on every operating system", :every_os do
        expect((described_class.shims_path/"cc").realpath).to eq((HOMEBREW_SHIMS_PATH/"super/cc").realpath)
      end
    end

    describe "#cxx11" do
      it "supports gcc-11" do
        env["HOMEBREW_CC"] = "gcc-11"
        env.cxx11
        expect(env["HOMEBREW_CCCFG"]).to include("x").and exclude("g")
      end

      it "supports clang" do
        env["HOMEBREW_CC"] = "clang"
        env.cxx11
        expect(env["HOMEBREW_CCCFG"]).to include("x", "g")
      end
    end

    describe "#permit_arch_flags" do
      it "tells the compiler shim to keep architecture flags" do
        env.permit_arch_flags
        expect(env["HOMEBREW_CCCFG"]).to include("K")
      end
    end

    describe "#runtime_cpu_detection" do
      it "tells the compiler shim to keep -march flags" do
        env.runtime_cpu_detection
        expect(env["HOMEBREW_CCCFG"]).to include("d")
      end
    end

    describe "#libcxx" do
      it "selects libc++ when building with Clang" do
        env.clang
        env.libcxx

        expect(env["HOMEBREW_CCCFG"]).to include("g")
      end

      it "does nothing when building with GCC" do
        env.public_send(:"gcc-14")
        env.libcxx

        expect(env["HOMEBREW_CCCFG"]).to be_nil
      end
    end

    test_each(%w[O0 O1 O3]) do |level|
      describe "##{level}" do
        it "sets the optimisation level" do
          env.public_send(level)

          expect(env["HOMEBREW_OPTIMIZATION_LEVEL"]).to eq(level)
        end

        it "sets the process's optimisation level only while a block runs" do
          ENV["HOMEBREW_OPTIMIZATION_LEVEL"] = "Os"
          levels = T.let([], T::Array[String])
          env.public_send(level) { levels << ENV.fetch("HOMEBREW_OPTIMIZATION_LEVEL") }
          levels << ENV.fetch("HOMEBREW_OPTIMIZATION_LEVEL")

          expect(levels).to eq([level, "Os"])
        end
      end
    end

    describe "#set_debug_symbols" do
      it "sets the debug symbols flag" do
        env.set_debug_symbols
        expect(env["HOMEBREW_CCCFG"]).to include("D")
      end
    end

    describe "#llvm_clang" do
      before { env.llvm_clang }

      it "sets HOMEBREW_CC to shim name" do
        expect(env["HOMEBREW_CC"]).to eq "llvm_clang"
      end

      it "sets CC/CXX to real names" do
        expect(env).to include("CC" => "clang", "CXX" => "clang++", "OBJC" => "clang", "OBJCXX" => "clang++")
      end
    end

    describe "when using versioned GCC" do
      let(:gcc) { "gcc-#{CompilerConstants::GNU_GCC_VERSIONS.last}" }

      before { env.method(gcc).call }

      it "sets versioned HOMEBREW_CC" do
        expect(env["HOMEBREW_CC"]).to eq gcc
      end

      it "sets unversioned CC/CXX on Linux", :needs_linux do
        expect(env).to include("CC" => "gcc", "CXX" => "g++", "OBJC" => "gcc", "OBJCXX" => "g++")
      end

      # We keep versioned name on macOS as /usr/bin/gcc is Clang which may not
      # be compatible with binaries created with GCC, e.g. if using libstdc++.
      it "sets versioned CC/CXX on macOS", :needs_macos do
        expect(env).to include(
          "CC"     => eq(gcc),
          "CXX"    => eq(gcc.sub("gcc", "g++")),
          "OBJC"   => eq(gcc),
          "OBJCXX" => eq(gcc.sub("gcc", "g++")),
        )
      end
    end

    describe "#setup_build_environment", :needs_macos do
      it "passes the macOS major version to the shims" do
        env.setup_build_environment
        expect(env["HOMEBREW_MACOSX_DEPLOYMENT_TARGET"]).to eq MacOS.version.to_s
      end
    end
  end
end
