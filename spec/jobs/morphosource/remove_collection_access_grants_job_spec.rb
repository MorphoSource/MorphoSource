require 'rails_helper'

RSpec.describe Morphosource::RemoveCollectionAccessGrantsJob do
  let(:collection_id) { 'team001' }

  let(:media) do
    Media.create(title: ['media']).tap do |work|
      work.edit_groups += ['team001_managers', 'other001_managers']
      work.download_groups += ['team001_downloaders']
      work.read_groups += ['team001_viewers']
      work.discover_groups += ['team001_viewers']
      work.save!
    end
  end

  let(:specimen) do
    BiologicalSpecimen.create(title: ['specimen'], vouchered: ['Yes']).tap do |work|
      work.read_groups += ['team001_viewers']
      work.save!
    end
  end

  let(:unrelated) do
    Media.create(title: ['unrelated']).tap do |work|
      work.edit_groups += ['other001_managers']
      work.save!
    end
  end

  before { ActiveJob::Base.queue_adapter = :test }

  describe '.enqueue_for' do
    before do
      media
      specimen
      unrelated
      ActiveFedora::SolrService.add({ id: 'fileset001', has_model_ssim: ['FileSet'], read_access_group_ssim: ['team001_viewers'] }, commit: true)
    end

    it 'enqueues every record granting the collection groups except FileSets' do
      expect(described_class.enqueue_for(collection_id)).to contain_exactly(media.id, specimen.id)
      expect(described_class).to have_been_enqueued.with(collection_id: collection_id, work_id: match_array([media.id, specimen.id]))
    end

    it 'logs a FileSet with no parent Media instead of enqueueing it' do
      allow(Rails.logger).to receive(:warn)

      described_class.enqueue_for(collection_id)

      expect(Rails.logger).to have_received(:warn).with(/fileset001/)
    end

    it 'enqueues the parent Media of a FileSet that still grants the collection groups' do
      ActiveFedora::SolrService.add({ id: 'parent001', has_model_ssim: ['Media'], file_set_ids_ssim: ['fileset001'] }, commit: true)

      expect(described_class.enqueue_for(collection_id)).to contain_exactly(media.id, specimen.id, 'parent001')
    end

    it 'enqueues nothing when no record grants the collection groups' do
      expect(described_class.enqueue_for('gone001')).to be_empty
      expect(described_class).not_to have_been_enqueued
    end
  end

  describe '#perform' do
    it 'removes the collection groups at every access level and keeps other groups' do
      described_class.perform_now(collection_id: collection_id, work_id: [media.id, specimen.id])

      media.reload
      expect(media.edit_groups).to eq(['other001_managers'])
      expect(media.download_groups).to be_empty
      expect(media.read_groups).to be_empty
      expect(media.discover_groups).to be_empty
      expect(specimen.reload.read_groups).to be_empty
    end

    it 'copies the new permissions to FileSets only for Media' do
      described_class.perform_now(collection_id: collection_id, work_id: [media.id, specimen.id])

      expect(InheritPermissionsJob).to have_been_enqueued.exactly(:once)
    end

    it 'still copies permissions to FileSets for a Media that already lost the groups' do
      allow(ActiveFedora::Base).to receive(:find).and_call_original
      allow(ActiveFedora::Base).to receive(:find).with(unrelated.id).and_return(unrelated)
      expect(unrelated).not_to receive(:save!)

      described_class.perform_now(collection_id: collection_id, work_id: unrelated.id)

      expect(InheritPermissionsJob).to have_been_enqueued.with(unrelated)
    end

    it 'does not save a record that has none of the collection groups' do
      allow(ActiveFedora::Base).to receive(:find).and_call_original
      allow(ActiveFedora::Base).to receive(:find).with(unrelated.id).and_return(unrelated)
      expect(unrelated).not_to receive(:save!)

      described_class.perform_now(collection_id: collection_id, work_id: unrelated.id)
    end

    it 'skips a record missing from Fedora and continues' do
      described_class.perform_now(collection_id: collection_id, work_id: ['missing001', media.id])

      expect(media.reload.edit_groups).to eq(['other001_managers'])
    end
  end
end
