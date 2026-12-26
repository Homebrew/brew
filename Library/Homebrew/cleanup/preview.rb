# typed: strict
# frozen_string_literal: true

module Homebrew
  class Cleanup
    sig { params(output: String, ohai: T::Boolean).returns(T::Boolean) }
    def self.printed_dry_run_output?(output, ohai: false)
      return false if output.blank?

      if ohai
        ohai "Would `brew cleanup`"
      else
        puts "Would `brew cleanup`:"
      end
      print output
      puts unless output.end_with?("\n")
      true
    end

    sig { params(args: String, formulae: T::Array[Formula], quiet: T::Boolean).returns(String) }
    def self.dry_run_output(*args, formulae: [], quiet: false)
      output = StringIO.new
      old_stdout = $stdout
      begin
        $stdout = output
        cleanup = Cleanup.new(*args, dry_run: true)
        if formulae.empty?
          cleanup.clean!(quiet:)
        else
          formulae.each { |formula| cleanup.cleanup_formula(formula, quiet:) }
        end
      ensure
        $stdout = old_stdout
      end
      output.string
    end

    sig { params(path: Pathname, _block: T.proc.void).void }
    def cleanup_path(path, &_block)
      return if !path.exist? && !path.symlink?
      return unless @cleaned_up_paths.add?(path)

      disk_usage = path.disk_usage

      if dry_run?
        @output.puts "Would remove: #{path} (#{path.abv})"
      else
        @output.puts "Removing: #{path}... (#{path.abv})"
        yield
      end

      @disk_cleanup_size += disk_usage
    end

    sig { params(dirs: T.nilable(T::Array[Pathname])).void }
    def rm_ds_store(dirs = nil)
      return if dry_run?

      dirs ||= Keg.prefix_subdirectories + [
        HOMEBREW_CELLAR,
        HOMEBREW_PREFIX/"Caskroom",
      ]
      dirs.select(&:directory?)
          .flat_map { |d| Pathname.glob("#{d}/**/.DS_Store") }
          .each do |dir|
            dir.unlink
          rescue Errno::EACCES
            # don't care if we can't delete a .DS_Store
            nil
          end
    end
  end
end
