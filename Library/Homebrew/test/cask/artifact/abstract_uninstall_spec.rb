# typed: true
# frozen_string_literal: true

RSpec.describe Cask::Artifact::AbstractUninstall, :cask do
  def expect_skipped_path(path)
    warning = /Skipping delete for path with relative segments '#{Regexp.escape(path.to_s)}'\./
    expect do
      expect(artifact.each_resolved_path(:delete, [path.to_s]).to_a).to be_empty
    end.to output(warning).to_stderr
  end

  test_each([
    [Cask::Artifact::Uninstall, :uninstall],
    [Cask::Artifact::Zap, :zap],
  ]) do |(artifact_class, artifact_dsl_key)|
    describe "#each_resolved_path for #{artifact_dsl_key.inspect}" do
      subject(:artifact) { cask.artifacts.find { |candidate| candidate.is_a?(artifact_class) } }

      let(:cask) { Cask::CaskLoader.from_path(cask_path("with-#{artifact_dsl_key}-delete")) }

      before do
        ENV["HOME"] = TEST_TMPDIR
      end

      it "skips relative paths" do
        aggregate_failures do
          expect do
            expect(artifact.each_resolved_path(:delete, ["relative/path"]).to_a).to be_empty
          end.to output(%r{Skipping delete for relative path 'relative/path'\.}).to_stderr
        end
      end

      context "with an existing target" do
        let(:valid_path) { Pathname.new(TEST_TMPDIR)/"each_resolved_path_#{artifact_dsl_key}" }

        before { FileUtils.touch valid_path }

        after { FileUtils.rm_f(valid_path) }

        it "skips absolute paths containing relative segments" do
          aggregate_failures do
            expect_skipped_path(Pathname.new(TEST_TMPDIR)/"nested/../#{valid_path.basename}")
            expect_skipped_path(Pathname.new(TEST_TMPDIR)/"nested/./#{valid_path.basename}")
          end
        end
      end

      it "skips tilde paths containing relative segments" do
        expect_skipped_path("~/../each_resolved_path_#{artifact_dsl_key}")
      end

      context "with an undeletable glob match" do
        subject(:glob_dir) { Pathname.new(TEST_TMPDIR)/"each_resolved_path_glob_#{artifact_dsl_key}" }

        let(:safe_path) { glob_dir/"safe.plist" }

        let(:undeletable_path) { glob_dir/"undeletable.plist" }

        let(:warning) { /Skipping delete for undeletable path '#{Regexp.escape(undeletable_path.to_s)}'\./ }

        let(:glob) { "#{glob_dir}/*.plist" }

        before do
          [safe_path, undeletable_path].each { |path| write_test_file(path, "") }
          allow(artifact).to receive(:undeletable?) { |target| target == undeletable_path }
        end

        after { FileUtils.rm_rf(glob_dir) }

        it "skips the undeletable path after expansion" do
          aggregate_failures do
            expect do
              expect(artifact.each_resolved_path(:delete, [glob]).to_a).to eq([[glob, [safe_path]]])
            end.to output(warning).to_stderr
          end
        end
      end

      it "surfaces Full Disk Access guidance when globbing raises EPERM" do
        allow(Pathname).to receive(:glob).and_raise(Errno::EPERM)
        allow(Cask::Utils).to receive(:full_disk_access_enabled?).and_return(false)
        Homebrew::SimulateSystem.os = :ventura

        expect { artifact.each_resolved_path(:delete, ["/tmp/each_resolved_path_#{artifact_dsl_key}"]).to_a }
          .to raise_error(SystemExit).and output(/Full Disk Access/).to_stderr
      end
    end
  end
end
