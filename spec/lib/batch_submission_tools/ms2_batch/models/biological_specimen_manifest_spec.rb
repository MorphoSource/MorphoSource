require 'rails_helper'

RSpec.describe BatchSubmissionTools::Ms2Batch::Models::BiologicalSpecimenManifest do
  let(:occurrence_id) { 'urn:catalog:TEST:VP:1234' }
  let(:initial_attrs) do
    { occurrence_id: [occurrence_id], institution_code: ['SHEET'], collection_code: ['C1'], catalog_number: ['1'] }
  end
  let(:resolver) { instance_double(Morphosource::SpecimenSources::Resolver) }
  let(:record) do
    Morphosource::SpecimenSources::Record.new(
      source: Morphosource::SpecimenSources::IDigBioSource.new, id: 'uuid1', dataset_id: 'rs1', occurrence_id: occurrence_id,
      specimen_params: { 'occurrence_id' => occurrence_id, 'institution_code' => 'REMOTE', 'idigbio_uuid' => 'uuid1' },
      provider_taxonomy_params: { 'taxonomy_genus' => 'Cyanocitta' }, raw: {}
    )
  end

  subject(:manifest) do
    described_class.new(initial_attrs: initial_attrs, depositor: 'dep1', organization_id: 'org1')
  end

  before do
    allow(Morphosource::SpecimenSources::Resolver).to receive(:new).with(organization_id: 'org1').and_return(resolver)
  end

  context 'when the occurrence ID resolves to a remote record' do
    before do
      allow(record).to receive(:gbif_taxonomy_params).and_return({})
      allow(resolver).to receive(:find_by_occurrence_id).with([occurrence_id])
        .and_return(Morphosource::SpecimenSources::Resolver::Result.new(status: :found, record: record, candidates: [record]))
    end

    it 'imports the specimen attributes and taxonomy from the record' do
      expect(manifest.work_imported).to eq(true)
      expect(manifest.attrs).to include('institution_code' => 'REMOTE', 'idigbio_uuid' => 'uuid1', organization_id: ['org1'])
      expect(manifest.imported_taxonomy_param_sets).to eq(provider: { 'taxonomy_genus' => 'Cyanocitta' }, gbif: {})
    end
  end

  describe '.find_existing' do
    let(:specimen) { instance_double(BiologicalSpecimen) }
    let(:triplet_query) { { catalog_number: '["1"]', collection_code: '["C1"]', institution_code: '["SHEET"]' } }

    it 'returns the specimen matching the occurrence ID' do
      allow(BiologicalSpecimen).to receive(:where).with(occurrence_id: "[\"#{occurrence_id}\"]").and_return([specimen])

      expect(described_class.find_existing(initial_attrs)).to eq(specimen)
    end

    it 'does not fall back to the triplet when the occurrence ID matches nothing' do
      allow(BiologicalSpecimen).to receive(:where).with(occurrence_id: "[\"#{occurrence_id}\"]").and_return([])

      expect(described_class.find_existing(initial_attrs)).to be_nil
      expect(BiologicalSpecimen).not_to have_received(:where).with(triplet_query)
    end

    it 'returns the specimen matching institution code, collection code and catalog number when the OID is blank' do
      allow(BiologicalSpecimen).to receive(:where).with(triplet_query).and_return([specimen])

      expect(described_class.find_existing(initial_attrs.merge(occurrence_id: []))).to eq(specimen)
    end

    it 'returns nil without a lookup when neither OID nor catalog number is given' do
      allow(BiologicalSpecimen).to receive(:where)

      expect(described_class.find_existing(initial_attrs.merge(occurrence_id: [], catalog_number: []))).to be_nil
      expect(BiologicalSpecimen).not_to have_received(:where)
    end
  end

  [:org_mismatch, :not_found].each do |status|
    context "when the resolver returns #{status}" do
      before do
        allow(resolver).to receive(:find_by_occurrence_id)
          .and_return(Morphosource::SpecimenSources::Resolver::Result.new(status: status, candidates: []))
      end

      it 'creates the specimen from the sheet values' do
        expect(manifest.work_imported).to eq(false)
        expect(manifest.attrs[:institution_code]).to eq(['SHEET'])
        expect(manifest.imported_taxonomy_param_sets).to be_nil
      end
    end
  end
end
