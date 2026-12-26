require 'rails_helper'

RSpec.describe Morphosource::RemoveCollectionAccessGrantsJob do
  include ActiveJob::TestHelper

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
      expect(described_class).to have_been_enqueued.with(
        collection_id: collection_id, work_id: match_array([media.id, specimen.id]), roles: Collection::DEFAULT_GROUP_ROLES
      )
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

    it 'removes only the groups for the roles it is given' do
      described_class.perform_now(collection_id: collection_id, work_id: media.id, roles: %w[managers viewers])

      media.reload
      expect(media.edit_groups).to eq(['other001_managers'])
      expect(media.read_groups).to be_empty
      expect(media.download_groups).to eq(['team001_downloaders'])
    end

    it 'removes an organization group from a Valkyrie device' do
      device = FactoryBot.valkyrie_create(:device_resource, title: ['device'], modality: ['Photogrammetry'])
      manager = device.permission_manager
      manager.edit_groups = ['org001_managers', 'org001_editors', 'admin']
      manager.acl.save

      expect(described_class.enqueue_for('org001')).to include(device.id.to_s)

      described_class.perform_now(collection_id: 'org001', work_id: device.id.to_s)

      expect(Hyrax.query_service.find_by(id: device.id).permission_manager.edit_groups.to_a).to eq(['admin'])
    end

    it 'skips a record missing from Fedora and continues' do
      described_class.perform_now(collection_id: collection_id, work_id: ['missing001', media.id])

      expect(media.reload.edit_groups).to eq(['other001_managers'])
    end

    context 'with a migrated device whose Fedora copy remains' do
      let(:user) { FactoryBot.create(:user) }
      let(:legacy_device) do
        FactoryBot.create(:device, title: ['device'], creator: [user.ms_id], depositor: user.ms_id)
      end

      it 'updates the Valkyrie ACL without saving or reindexing the Fedora copy' do
        legacy_device.edit_groups = ['team001_managers', 'admin']
        legacy_device.save!
        MigrateResourcesJob.perform_now(ids: [legacy_device.id])

        described_class.perform_now(collection_id: collection_id, work_id: legacy_device.id)

        expect(Hyrax.query_service.find_by(id: legacy_device.id).permission_manager.edit_groups.to_a).to eq(['admin'])
        expect(legacy_device.reload.edit_groups).to contain_exactly('team001_managers', 'admin')
        expect(SolrDocument.find(legacy_device.id)['has_model_ssim']).to include('DeviceResource')
        expect(SolrDocument.find(legacy_device.id)['edit_access_group_ssim']).to eq(['admin'])
      end

      it 'removes organization grants assigned after migration when the organization is destroyed' do
        organization = FactoryBot.create(:organization_collection, depositor: user.ms_id)
        groups = ["#{organization.id}_managers", "#{organization.id}_editors"]
        MigrateResourcesJob.perform_now(ids: [legacy_device.id])
        change_set = Hyrax::ChangeSet.for(Hyrax.query_service.find_by(id: legacy_device.id))
        change_set.organization_id = [organization.id]
        transaction = Morphosource::Transactions::Device::WorkUpdate.new(steps: [
          'device_change_set.update_organization_access', 'change_set.apply',
          'work_resource.save_acl', 'work_resource.update_work_members'
        ])
        expect(transaction.call(change_set)).to be_success
        expect(Hyrax.query_service.find_by(id: legacy_device.id).permission_manager.edit_groups.to_a).to include(*groups)
        expect(legacy_device.reload.edit_groups & groups).to be_empty

        perform_enqueued_jobs(only: described_class) { organization.destroy }

        expect(Hyrax.query_service.find_by(id: legacy_device.id).permission_manager.edit_groups.to_a & groups).to be_empty
      end
    end
  end
end
