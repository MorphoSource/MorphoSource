require 'rails_helper'

# Sample archives (spec/fixtures/archive_service) share the same contents in each archive format:
#   series/slice_01.tif ... series/slice_10.tif, series/.DS_Store
#   other/slice_a.tif, other/slice_b.tif
#   docs/file with space.txt
#   mesh.obj
#   .hidden_file
describe Morphosource::Files::ArchiveService do
  subject(:service) { described_class.new(archive_path) }

  let(:extract_dest) { Dir.mktmpdir }

  after { FileUtils.rm_rf(extract_dest) }

  let(:series_files) { (1..10).map { |i| format('series/slice_%02d.tif', i) } }
  let(:visible_files) do
    series_files + ['other/slice_a.tif', 'other/slice_b.tif', 'docs/file with space.txt', 'mesh.obj']
  end

  shared_examples 'an archive' do |format_method|
    it 'identifies the archive format' do
      expect(service.send(format_method)).to be true
      expect(%i[zip? tar? seven_zip?].count { |m| service.send(m) }).to eq 1
    end

    describe '#each_file' do
      it 'yields visible files, skipping hidden files and directories' do
        names = []
        service.each_file { |f| names << f.name }
        expect(names).to match_array(visible_files)
      end
    end

    describe '#largest_file_group' do
      it 'returns the largest group of matching files in one location' do
        group, ext = service.largest_file_group(['.tif'], cutoff: 10)
        expect(ext).to eq '.tif'
        expect(group).to match_array(series_files)
        expect(service.all_contents_files).to match_array(visible_files)
      end

      it 'returns no group when no group reaches the cutoff' do
        expect(service.largest_file_group(['.tif'], cutoff: 11)).to eq [[], nil]
      end
    end

    describe '#extract_archive' do
      it 'extracts all visible files preserving directory structure' do
        extracted = service.extract_archive(extract_dest)
        expect(extracted).to match_array(visible_files.map { |f| File.join(extract_dest, f) })
        expect(extracted).to all(satisfy { |f| File.file?(f) })
        expect(File.read(File.join(extract_dest, 'series/slice_05.tif'))).to eq "slice 05\n"
        expect(File.exist?(File.join(extract_dest, '.hidden_file'))).to be false
        expect(File.exist?(File.join(extract_dest, 'series/.DS_Store'))).to be false
      end

      it 'extracts only listed files without directory structure' do
        extracted = service.extract_archive(extract_dest, ['series/slice_03.tif', 'docs/file with space.txt'], false)
        expect(extracted).to match_array([
          File.join(extract_dest, 'slice_03.tif'),
          File.join(extract_dest, 'file with space.txt')
        ])
        expect(Dir.children(extract_dest)).to match_array(['slice_03.tif', 'file with space.txt'])
        expect(File.read(File.join(extract_dest, 'slice_03.tif'))).to eq "slice 03\n"
      end
    end

    describe '#extract_single_file' do
      it 'extracts one file preserving directory structure' do
        service.extract_single_file(extract_dest, 'other/slice_b.tif')
        expect(File.read(File.join(extract_dest, 'other/slice_b.tif'))).to eq "slice b\n"
      end

      it 'extracts one file without directory structure' do
        service.extract_single_file(extract_dest, 'other/slice_b.tif', false)
        expect(Dir.children(extract_dest)).to eq ['slice_b.tif']
      end
    end

    describe '#get_contents_file' do
      it 'reads one file from the archive' do
        content = service.get_contents_file('mesh.obj')
        content = content.read if content.respond_to?(:read)
        expect(content).to eq "v 0 0 0\nv 1 0 0\nv 0 1 0\nf 1 2 3\n"
      end
    end
  end

  context 'with a ZIP archive' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample.zip') }

    it_behaves_like 'an archive', :zip?
  end

  context 'with a TAR archive' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample.tar') }

    it_behaves_like 'an archive', :tar?
  end

  context 'with a 7z archive' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample.7z') }

    it_behaves_like 'an archive', :seven_zip?

    it 'returns nil when reading a file not in the archive' do
      expect(service.get_contents_file('missing.obj')).to be_nil
    end

    it 'refuses to extract a file outside of the destination' do
      archive = Morphosource::Files::SevenZipArchive.new(archive_path)
      allow(Morphosource::Files::SevenZipArchive).to receive(:new).and_return(archive)
      allow(archive).to receive(:entries).and_return([
        Morphosource::Files::SevenZipArchive::Entry.new('../escaped.txt', 4, false)
      ])
      expect(archive).not_to receive(:extract)

      expect { service.extract_archive(extract_dest) }
        .to raise_error(Morphosource::Files::SevenZipArchive::Error, /outside of destination/)
    end
  end

  # Sample archive contains: crânes/crâne_01.tif, 標本.obj
  context 'with a 7z archive with non-ASCII file names' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample_unicode.7z') }

    it 'lists file names as UTF-8' do
      names = []
      service.each_file { |f| names << f.name }
      expect(names).to match_array(['crânes/crâne_01.tif', '標本.obj'])
    end

    it 'extracts files to paths with their names' do
      extracted = service.extract_archive(extract_dest)
      expect(extracted).to match_array([
        File.join(extract_dest, 'crânes/crâne_01.tif'),
        File.join(extract_dest, '標本.obj')
      ])
      expect(File.read(File.join(extract_dest, 'crânes/crâne_01.tif'))).to eq "crâne 1\n"
    end

    it 'reads one file from the archive' do
      expect(service.get_contents_file('標本.obj').force_encoding(Encoding::UTF_8)).to eq "標本\n"
    end
  end

  context 'with a 7z archive that does not exist' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/missing.7z') }

    it 'raises Errno::ENOENT' do
      expect { service.each_file { |_f| } }.to raise_error(Errno::ENOENT)
    end
  end

  context 'with a password-protected 7z archive' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample_encrypted.7z') }

    it 'lists files but raises an error reading them' do
      names = []
      service.each_file { |f| names << f.name }
      expect(names).to eq ['mesh.obj']
      expect { service.get_contents_file('mesh.obj') }
        .to raise_error(Morphosource::Files::SevenZipArchive::Error, /Wrong password/)
    end

    it 'raises an error extracting files' do
      expect { service.extract_archive(extract_dest) }
        .to raise_error(Morphosource::Files::SevenZipArchive::Error, /Wrong password/)
    end
  end

  context 'with a 7z archive with encrypted file names' do
    let(:archive_path) { File.join(fixture_path, 'archive_service/sample_encrypted_headers.7z') }

    it 'raises an error listing files' do
      expect { service.each_file { |_f| } }
        .to raise_error(Morphosource::Files::SevenZipArchive::Error, /Wrong password/)
    end
  end
end
