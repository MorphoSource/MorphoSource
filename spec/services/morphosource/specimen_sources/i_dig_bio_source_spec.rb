require 'rails_helper'
require 'vcr_helper'

RSpec.describe Morphosource::SpecimenSources::IDigBioSource, :vcr do
  subject(:source) { described_class.new }

  describe '#find_by_id' do
    let(:uuid) { '061594f4-69a3-41ff-9396-dac55cc8409b' }

    it 'returns a record with params suitable for BiologicalSpecimen construction' do
      record = source.find_by_id(uuid)
      expect(record.id).to eq(uuid)
      expect(record.source_label).to eq('iDigBio')
      expect(record.url).to be_nil
      expect(record.specimen_params['idigbio_uuid']).to eq(uuid)
      expect(record.specimen_params).to have_key('idigbio_recordset_id')
      expect(record.specimen_params['vouchered']).to eq('Yes')
      expect(record.specimen_params['remote_source']).to eq('idigbio')
      expect(record.taxonomy_param_sets).to include(:provider, :gbif)
    end

    it 'returns nil for a blank UUID' do
      expect(source.find_by_id('')).to be_nil
    end
  end

  describe '#find_by_occurrence_id' do
    it 'returns exact occurrence ID matches' do
      records = source.find_by_occurrence_id('urn:catalog:CM:VP:604')
      expect(records).not_to be_empty
      expect(records.first.occurrence_id.downcase).to eq('urn:catalog:cm:vp:604')
      expect(records.first.taxonomy_param_sets).to include(:provider, :gbif)
    end

    it 'returns no records for an unknown occurrence ID' do
      expect(source.find_by_occurrence_id('urn:catalog:CM:VP:604-not-found')).to eq([])
    end

    it 'raises SourceError when the API errors' do
      allow(Morphosource::IDigBio).to receive(:search).and_return(status: :error, message: 'timed out')
      expect { source.find_by_occurrence_id('urn:catalog:CM:VP:604') }
        .to raise_error(Morphosource::SpecimenSources::SourceError, 'timed out')
    end
  end

  describe '#search' do
    # Replays a search recorded before iDigBio retired its search API
    it 'returns hits mapped from matching records' do
      hits = source.search({ 'taxonomy_genus' => 'parvisipho', 'taxonomy_species' => 'lewisiana' })
      expect(hits.length).to eq(4)
      hit = hits.first
      expect(hit.id).to eq('061594f4-69a3-41ff-9396-dac55cc8409b')
      expect(hit.source_label).to eq('iDigBio')
      expect(hit.dataset_id).to eq('ba77d411-4179-4dbd-b6c1-39b8a71ae795')
      expect(hit.occurrence_id).to eq('urn:catalog:UWBM:InvertebratePaleontology:66079')
      expect(hit.institution_code).to eq('UWBM')
      expect(hit.collection_code).to eq('Invertebrate Paleontology')
      expect(hit.catalog_number).to eq('66079')
      expect(hit.scientific_name).to eq('Parvisipho lewisiana')
      expect(hit.basis_of_record_label).to eq('Fossil specimen')
    end

    it 'sends the mapped search terms' do
      expect(Morphosource::IDigBio).to receive(:search)
        .with({ 'catalognumber' => '66079', 'institutioncode' => 'UWBM' }, 100, timeout: described_class::SEARCH_TIMEOUT)
        .and_return(status: :success, data: [])
      source.search({ 'catalog_number' => ' 66079 ', 'institution_code' => 'UWBM', 'collection_code' => '' })
    end

    it 'returns no hits without search terms' do
      expect(Morphosource::IDigBio).not_to receive(:search)
      expect(source.search({})).to eq([])
    end

    it 'raises SourceError when the API errors' do
      allow(Morphosource::IDigBio).to receive(:search).and_return(status: :error, message: '404 Not Found')
      expect { source.search({ 'catalog_number' => '1' }) }
        .to raise_error(Morphosource::SpecimenSources::SourceError, '404 Not Found')
    end
  end

  describe 'sex filtering' do
    let(:idb) do
      { 'uuid' => 'u1', 'indexTerms' => { 'recordset' => 'rs1' },
        'data' => { 'dwc:occurrenceID' => 'urn:catalog:X:Y:12345', 'dwc:sex' => sex } }
    end

    before do
      allow(Morphosource::IDigBio).to receive(:view).and_return(status: :success, data: idb)
    end

    context 'with a controlled sex value' do
      let(:sex) { 'male' }

      it 'keeps it' do
        expect(source.find_by_id('u1').specimen_params['sex']).to eq('male')
      end
    end

    context 'with an uncontrolled sex value' do
      let(:sex) { 'not a sex' }

      it 'drops it' do
        expect(source.find_by_id('u1').specimen_params).not_to have_key('sex')
      end
    end
  end

  describe 'display attributes' do
    it 'has no record or recordset pages to link to' do
      expect(source.record_url('8cfe8d15')).to be_nil
      expect(source.dataset_url('rs1')).to be_nil
    end

    it 'names the specimen fields holding its IDs' do
      expect(source.record_id_field).to eq(:idigbio_uuid)
      expect(source.dataset_id_field).to eq(:idigbio_recordset_id)
    end

    it 'labels the Source facet value' do
      expect(source.aggregator_label).to eq('iDigBio Aggregator')
    end
  end
end
