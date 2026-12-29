# typed: strict
# frozen_string_literal: true

require "executables_db"

RSpec.describe Homebrew::ExecutablesDB do
  describe "#update!" do
    it "skips a bottle that does not list its executables", :aggregate_failures do
      bottle_json = mktmpdir/"foo.bottle.json"
      bottle_json.write(JSON.generate({
        "homebrew/core/foo" => { "formula" => { "name" => "foo" },
                                 "bottle"  => { "tags" => { "arm64_sequoia" => {} } } },
      }))
      db = described_class.new((mktmpdir/"executables.txt").to_s)

      expect { db.update!(bottle_json_dir: bottle_json.dirname.to_s) }
        .to output(%r{Skipping homebrew/core/foo: no `path_exec_files` in #{bottle_json}}).to_stderr
      expect(db.to_hash).to be_empty
    end
  end
end
