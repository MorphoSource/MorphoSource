require 'rails_helper'

describe Morphosource::Derivatives::Extract7Zip do
  subject(:tool) { described_class.new(file, dir_path) }

  let(:tmp_dir) { Dir.mktmpdir }
  let(:dir_path) { File.join(tmp_dir, "extracted files (1)") }

  after { FileUtils.rm_rf(tmp_dir) }

  context 'when paths contain spaces and shell characters' do
    let(:file) { File.join(tmp_dir, "bunny deflate64 (copy) & more.zip") }

    before do
      FileUtils.mkdir_p(dir_path)
      FileUtils.cp(File.join(fixture_path, 'bunny/bunny_deflate64.zip'), file)
    end

    it 'extracts the archive files' do
      tool.call
      expect(File.size(File.join(dir_path, 'bunny.ply'))).to be > 0
    end
  end

  context 'when the source file does not exist' do
    let(:file) { File.join(tmp_dir, 'missing.zip') }

    it 'raises Extract7ZipError' do
      expect { tool.call }.to raise_error(Morphosource::Derivatives::Extract7ZipError, /does not exist/)
    end
  end
end
