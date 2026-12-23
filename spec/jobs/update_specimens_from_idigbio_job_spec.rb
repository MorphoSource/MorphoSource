require 'rails_helper'
RSpec.describe UpdateSpecimensFromIdigbioJob do

  let!(:org) { Organization.create({ title: ['test org'], recordset_id: ['abc'] }) }
  let!(:taxonomy) { valkyrie_create(:taxonomy_resource, title: ['test']) }
  let!(:bso) {
    BiologicalSpecimen.create(
      title: ["BSO title"],
      vouchered: ["Yes"],
      organization_id: [org.id],
      occurrence_id: ["occurrence_1"],
      canonical_taxonomy: ["taxonomy_1"],
      taxonomy_id: [taxonomy.id],
      idigbio_uuid: ["uuid_1"],
      idigbio_recordset_id: ["recordset_id_1"],
      vouchered: ["true"],
      institution_code: ["institution_1"],
      collection_code: ["collection_1"],
      catalog_number: ["catalog_1"],
      related_url: ["http://example.com"],
      creator: ["creator_1"],
      periodic_time: ["time_1"],
      original_location: ["location_1"]
    ) }

  describe "#specimen_result" do
    it 'returns a result containing the expected solr fields' do
      result = subject.specimen_result.first
      expect(result["id"]).not_to eq(nil)
      expect(result["organization_id_tesim"]).to eq([org.id])
      expect(result["occurrence_id_tesim"]).to eq(["occurrence_1"])
      expect(result["canonical_taxonomy_tesim"]).to eq(["taxonomy_1"])
      expect(result["taxonomy_id_tesim"]).to eq([taxonomy.id])
      expect(result["idigbio_uuid_tesim"]).to eq(["uuid_1"])
      expect(result["idigbio_recordset_id_tesim"]).to eq(["recordset_id_1"])
      expect(result["vouchered_tesim"]).to eq(["true"])
      expect(result["institution_code_tesim"]).to eq(["institution_1"])
      expect(result["collection_code_tesim"]).to eq(["collection_1"])
      expect(result["catalog_number_tesim"]).to eq(["catalog_1"])
      expect(result["related_url_tesim"]).to eq(["http://example.com"])
      expect(result["creator_tesim"]).to eq(["creator_1"])
      expect(result["periodic_time_tesim"]).to eq(["time_1"])
      expect(result["original_location_tesim"]).to eq(["location_1"])
    end

    context 'with specimens that are already linked to GBIF or have no occurrence ID' do
      let!(:gbif_bso) { BiologicalSpecimen.create(title: ['GBIF BSO'], occurrence_id: ['occurrence_2'], gbif_occurrence_key: ['123']) }
      let!(:no_oid_bso) { BiologicalSpecimen.create(title: ['No OID BSO']) }

      it 'returns only specimens with an occurrence ID and no GBIF key' do
        expect(subject.specimen_result.map { |doc| doc['id'] }).to eq([bso.id])
      end
    end

    context 'when there are more specimens than the limit' do
      let!(:bso_2) { BiologicalSpecimen.create(title: ['BSO 2'], occurrence_id: ['occurrence_2']) }
      let!(:bso_3) { BiologicalSpecimen.create(title: ['BSO 3'], occurrence_id: ['occurrence_3']) }
      let(:ids_in_order) { [bso, bso_2, bso_3].map(&:id).sort }

      it 'checks a different slice each week until every specimen is covered' do
        allow(Time).to receive(:now).and_return(Time.at(0))
        expect(subject.specimen_result(2).map { |doc| doc['id'] }).to eq(ids_in_order.first(2))
        allow(Time).to receive(:now).and_return(Time.at(1.week.to_i))
        expect(subject.specimen_result(2).map { |doc| doc['id'] }).to eq(ids_in_order.last(1))
        allow(Time).to receive(:now).and_return(Time.at(2.weeks.to_i))
        expect(subject.specimen_result(2).map { |doc| doc['id'] }).to eq(ids_in_order.first(2))
      end

      it 'does not ask Solr to sort or to return more than ids for the full list' do
        expect(ActiveFedora::SolrService).to receive(:query).twice.and_wrap_original do |original, query, args|
          expect(args).not_to have_key(:sort)
          expect(args[:fl]).to eq('id') unless query.start_with?('{!terms')
          original.call(query, args)
        end
        subject.specimen_result(2)
      end
    end

    context 'when no specimen needs syncing' do
      before { bso.update(gbif_occurrence_key: ['456']) }

      it 'returns an empty result' do
        expect(subject.specimen_result).to eq([])
      end
    end
  end

  describe "#deep_normalize_for_job" do
    # deep_normalize_for_job is a private method; access it via `send`
    it 'converts ActionController::Parameters to hashes' do
      params = ActionController::Parameters.new({ a: '1', b: '2' })
      normalized = subject.send(:deep_normalize_for_job, params)
      expect(normalized).to be_a(Hash)
      expect(normalized).to eq({ 'a' => '1', 'b' => '2' })
    end

    it 'recursively normalizes nested structures' do
      nested = ActionController::Parameters.new({ x: ActionController::Parameters.new({ y: ['z', ActionController::Parameters.new({ w: 'v' })] }) })
      normalized = subject.send(:deep_normalize_for_job, nested)
      expect(normalized).to eq({ 'x' => { 'y' => ['z', { 'w' => 'v' }] } })
    end

    it 'returns non-parameter primitives unchanged' do
      expect(subject.send(:deep_normalize_for_job, 'string')).to eq('string')
      expect(subject.send(:deep_normalize_for_job, 123)).to eq(123)
      expect(subject.send(:deep_normalize_for_job, nil)).to be_nil
    end
  end

  describe "#perform" do
    let(:hit) { SolrDocument.new('id' => bso.id) }
    let(:source_errors) { [] }
    let(:service) { instance_double(Morphosource::IDigBioGetMetadataService, source_errors: source_errors) }

    before do
      allow(subject).to receive(:specimen_result).and_return([hit])
      allow(Morphosource::IDigBioGetMetadataService).to receive(:new).with(hit, skip_on_source_error: true).and_return(service)
      allow(Rails.logger).to receive(:info)
    end

    it 'checks at most N specimens when given a limit' do
      allow(subject).to receive(:specimen_result).with(5).and_return([hit])
      allow(service).to receive(:call).and_return(nil)
      subject.perform(true, false, 5)
      expect(Rails.logger).to have_received(:info).with(/1 checked/)
    end

    it 'uses the default limit when the limit is not a positive integer' do
      allow(subject).to receive(:specimen_result).with(described_class::DEFAULT_LIMIT).and_return([hit])
      allow(service).to receive(:call).and_return(nil)
      subject.perform(true, false, 'true')
      expect(Rails.logger).to have_received(:info).with(/1 checked/)
    end

    context 'when the record would change fields' do
      let(:record) { instance_double(Morphosource::SpecimenSources::Record, source_key: :gbif) }

      before do
        allow(service).to receive(:call).and_return(biospec_model_params: { 'sex' => 'Male' })
        allow(service).to receive(:record).and_return(record)
        allow(Morphosource::IDigBioGetMetadataService).to receive(:changed_fields)
          .and_return(['sex', 'original_location'])
      end

      it 'tallies the chosen source and the changed fields' do
        subject.perform(false)
        expect(Rails.logger).to have_received(:info).with(/records by source: gbif=1/)
        expect(Rails.logger).to have_received(:info).with(/fields that would change: sex=1, original_location=1/)
      end
    end

    it 'skips specimens when a higher-priority source failed' do
      expect(service).to receive(:call).and_return(nil)
      subject.perform(true)
    end

    context 'when a source lookup failed' do
      let(:source_errors) { ['GBIF'] }

      it 'counts the specimen as skipped rather than as having no record' do
        allow(service).to receive(:call).and_return(nil)
        subject.perform(true)
        expect(Rails.logger).to have_received(:info)
          .with(/1 checked, .*0 with no usable record, 1 skipped after a source lookup failed/)
      end
    end

    it 'counts a specimen the source does not have as having no record' do
      allow(service).to receive(:call).and_return(nil)
      subject.perform(true)
      expect(Rails.logger).to have_received(:info)
        .with(/1 checked, .*1 with no usable record, 0 skipped after a source lookup failed/)
    end
  end
end
