# frozen_string_literal: true
require 'rails_helper'

RSpec.describe 'Morphosource::SolrDocumentBehavior', type: :model do
  let(:document) { SolrDocument.new(attributes) }

  describe 'object_record_source' do
    context 'record has an idigbio id' do
      let(:attributes) { { "idigbio_uuid_tesim"=> ['idigbioid'] } }

      it 'names iDigBio without a link' do
        expect(document.object_record_source).to eq("iDigBio")
      end

      it 'has no remote record url' do
        expect(document.remote_record_url).to eq("")
      end

      it 'returns the raw idigbio url' do
        expect(document.idigbio_url).to eq("https://www.idigbio.org/portal/records/idigbioid")
      end
    end
    context 'record has a gbif occurrence key' do
      let(:attributes) { { "remote_source_tesim" => ['gbif'], "gbif_occurrence_key_tesim" => ['5146756742'] } }

      it 'returns a link to the gbif occurrence' do
        expect(document.object_record_source).to eq("<a href=\"https://www.gbif.org/occurrence/5146756742\">GBIF</a>")
      end

      it 'returns the raw gbif url' do
        expect(document.remote_record_url).to eq("https://www.gbif.org/occurrence/5146756742")
      end
    end

    context 'record has ids from both sources' do
      let(:attributes) do
        { "remote_source_tesim" => ['gbif'],
          "gbif_occurrence_key_tesim" => ['5146756742'],
          "idigbio_uuid_tesim" => ['idigbioid'] }
      end

      it 'links to the source the metadata was imported from' do
        expect(document.object_record_source).to eq("<a href=\"https://www.gbif.org/occurrence/5146756742\">GBIF</a>")
      end
    end

    context 'remote_source is set but the record id is missing' do
      let(:attributes) { { "remote_source_tesim" => ['gbif'] } }

      it 'names the source without an empty link' do
        expect(document.object_record_source).to eq("GBIF")
      end
    end

    context 'record does not have an idigbio id' do
      let(:attributes)  { { } }

      it 'returns user created' do
        expect(document.object_record_source).to eq("User Created")
      end

      it 'has no remote record url' do
        expect(document.remote_record_url).to eq("")
      end
    end
  end

  describe 'collection_member_count' do
    let!(:collection)         { Collection.create(title: ['collection'], collection_type_gid: team_collection_type.to_global_id) }
    let(:attributes)          { {"id" => collection.id } }

    before do
      allow_any_instance_of(Collection).to receive(:group_member_count).and_return(3)
    end

    it 'returns the number of members in the collection' do
      expect(document.collection_member_count).to eq(3)
    end
  end
end
