require 'rails_helper'

RSpec.describe Morphosource::SpecimenSources::LocalMatcher do
  let(:gbif) { Morphosource::SpecimenSources::GbifSource.new }
  let(:idigbio) { Morphosource::SpecimenSources::IDigBioSource.new }
  let(:solr) { instance_double(Morphosource::SolrService) }
  let(:solr_docs) { [] }

  def hit(source, id, occurrence_id = nil)
    Morphosource::SpecimenSources::SearchHit.new(source: source, id: id, occurrence_id: occurrence_id)
  end

  before do
    allow(Morphosource::SolrService).to receive(:new).and_return(solr)
    allow(solr).to receive(:get_docs).and_return(solr_docs)
  end

  describe '#match_for' do
    let(:gbif_hit) { hit(gbif, '5146756742', 'urn:catalog:MVZ:Bird:1') }

    context 'when a specimen has the hit occurrence ID' do
      let(:solr_docs) { [{ 'id' => 'ms1', 'occurrence_id_ssim' => ['URN:catalog:mvz:bird:1'] }] }

      it 'matches it, ignoring case' do
        expect(described_class.new([gbif_hit]).match_for(gbif_hit).id).to eq('ms1')
      end
    end

    context 'when a specimen stores the hit record ID for its source' do
      let(:solr_docs) { [{ 'id' => 'ms2', 'gbif_occurrence_key_tesim' => ['5146756742'] }] }

      it 'matches it' do
        expect(described_class.new([gbif_hit]).match_for(gbif_hit).id).to eq('ms2')
      end
    end

    context "when a specimen stores a duplicate's record ID" do
      let(:idigbio_hit) { hit(idigbio, 'uuid-1', 'urn:catalog:MVZ:Bird:1') }
      let(:solr_docs) { [{ 'id' => 'ms3', 'idigbio_uuid_tesim' => ['uuid-1'] }] }

      it 'matches the hit' do
        gbif_hit.duplicates << idigbio_hit
        expect(described_class.new([gbif_hit]).match_for(gbif_hit).id).to eq('ms3')
      end
    end

    it 'matches specimens found by the MorphoSource search' do
      local_doc = SolrDocument.new('id' => 'ms4', 'occurrence_id_tesim' => ['urn:catalog:MVZ:Bird:1'])
      expect(described_class.new([gbif_hit], local_docs: [local_doc]).match_for(gbif_hit).id).to eq('ms4')
    end

    it 'returns nil when no specimen matches' do
      expect(described_class.new([gbif_hit]).match_for(gbif_hit)).to be_nil
    end

    it 'returns nil instead of raising when Solr fails' do
      allow(solr).to receive(:get_docs).and_raise(StandardError, 'Solr unavailable')
      expect(described_class.new([gbif_hit]).match_for(gbif_hit)).to be_nil
    end
  end

  it 'looks up occurrence IDs and each source record ID field in one query' do
    gbif_hit = hit(gbif, '5146756742', 'urn:catalog:MVZ:Bird:1')
    gbif_hit.duplicates << hit(idigbio, 'uuid-1', 'urn:catalog:MVZ:Bird:1')
    described_class.new([gbif_hit, hit(gbif, '42')])

    expect(solr).to have_received(:get_docs).once do |query, args|
      expect(query).to start_with('has_model_ssim:BiologicalSpecimen AND (')
      expect(query).to include('occurrence_id_tesim:("urn\:catalog\:MVZ\:Bird\:1")')
      expect(query).to include('gbif_occurrence_key_tesim:("5146756742" OR "42")')
      expect(query).to include('idigbio_uuid_tesim:("uuid\-1")')
      expect(args).to eq(rows: described_class::MAX_MATCHING_DOCS)
    end
  end

  it 'does not query Solr without hits' do
    described_class.new([])
    expect(solr).not_to have_received(:get_docs)
  end

  context 'with a specimen indexed in Solr' do
    let(:conn) { ActiveFedora::SolrService.instance.conn }
    let(:stored_occurrence_id) { 'urn:catalog:MVZ:Bird:178506' }

    before do
      allow(Morphosource::SolrService).to receive(:new).and_call_original
      conn.add(id: 'local-matcher-spec-1', has_model_ssim: ['BiologicalSpecimen'],
               occurrence_id_ssim: [stored_occurrence_id], occurrence_id_tesim: [stored_occurrence_id])
      conn.commit
    end

    after do
      conn.delete_by_id('local-matcher-spec-1')
      conn.commit
    end

    it 'finds it when the hit occurrence ID differs only in case' do
      gbif_hit = hit(gbif, '5146756742', stored_occurrence_id.downcase)
      expect(described_class.new([gbif_hit]).match_for(gbif_hit)&.id).to eq('local-matcher-spec-1')
    end

    it 'does not match a different occurrence ID that shares its words' do
      gbif_hit = hit(gbif, '1', "#{stored_occurrence_id}:a")
      expect(described_class.new([gbif_hit]).match_for(gbif_hit)).to be_nil
    end
  end
end
