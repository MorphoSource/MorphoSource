require 'rails_helper'
require 'hydra/works/services/archive_contents_characterization_service'

describe Hydra::Works::ArchiveContentsCharacterizationService do
  subject(:service) { described_class.new(object, source, {}) }

  let(:object) { double('characterization proxy').as_null_object }

  # Record what characterization receives, as the tmp location is removed once characterization finishes
  let(:characterized) { {} }

  before do
    allow(Hydra::FileCharacterization).to receive(:characterize) do |content, file_name, _tools|
      characterized[:content] = content
      characterized[:file_name] = file_name
      characterized[:data] = File.read(content.path) if content.is_a?(File)
      characterized[:dir_files] = Dir.children(File.dirname(content.path)) if content.is_a?(File)
      nil
    end
  end

  context 'with a 7z archive' do
    let(:source) { File.join(fixture_path, 'archive_service/sample.7z') }

    it 'characterizes the representative file from disk instead of reading it into memory' do
      expect_any_instance_of(Morphosource::Files::ArchiveService).not_to receive(:get_contents_file)

      service.characterize

      expect(characterized[:content]).to be_a(File)
      expect(characterized[:file_name]).to eq 'series/slice_06.tif'
      expect(characterized[:data]).to eq "slice 06\n"
    end

    it 'closes the representative file and removes the tmp location' do
      service.characterize

      expect(characterized[:content]).to be_closed
      expect(File.exist?(service.tmp_dir_path)).to be false
    end
  end

  context 'with a 7z archive holding a GLTF mesh' do
    let(:source) { File.join(fixture_path, 'whale/whale-mpc-677-150k-4096-gltf.7z') }

    it 'characterizes the GLTF with its other files in one tmp location, then removes it' do
      expect(SecureRandom).to receive(:uuid).once.and_call_original

      service.characterize

      expect(characterized[:content]).to be_a(File)
      expect(characterized[:file_name]).to eq 'whale-mpc-677-150k-4096-web.gltf'
      expect(characterized[:dir_files]).to include('whale-mpc-677-150k-4096-web.bin')
      expect(characterized[:content]).to be_closed
      expect(File.exist?(service.tmp_dir_path)).to be false
    end
  end
end
