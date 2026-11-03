require 'rails_helper'

RSpec.describe Morphosource::SpecimenSources do
  describe '.configured' do
    around do |example|
      original = Hyrax.config.specimen_record_sources
      example.run
      Hyrax.config.specimen_record_sources = original
    end

    it 'builds the configured sources in priority order' do
      Hyrax.config.specimen_record_sources = [:gbif, :idigbio]
      expect(described_class.configured.map(&:class))
        .to eq([Morphosource::SpecimenSources::GbifSource, Morphosource::SpecimenSources::IDigBioSource])
    end

    it 'defaults to GBIF only' do
      expect(Hyrax::Configuration.new.specimen_record_sources).to eq([:gbif])
    end

    it 'raises for an unknown source key' do
      Hyrax.config.specimen_record_sources = [:nope]
      expect { described_class.configured }.to raise_error(KeyError)
    end
  end

  describe '.stored_source_for' do
    it 'uses remote_source when the specimen has one' do
      document = SolrDocument.new('remote_source_tesim' => ['gbif'], 'gbif_occurrence_key_tesim' => ['5146756742'])
      expect(described_class.stored_source_for(document)).to be_a(Morphosource::SpecimenSources::GbifSource)
    end

    it 'falls back to a stored record ID for specimens imported before remote_source existed' do
      document = SolrDocument.new('idigbio_uuid_tesim' => ['8cfe8d15'])
      expect(described_class.stored_source_for(document)).to be_a(Morphosource::SpecimenSources::IDigBioSource)
    end

    it 'prefers GBIF when a specimen holds IDs from both sources' do
      document = SolrDocument.new('gbif_occurrence_key_tesim' => ['5146756742'], 'idigbio_uuid_tesim' => ['8cfe8d15'])
      expect(described_class.stored_source_for(document)).to be_a(Morphosource::SpecimenSources::GbifSource)
    end

    it 'returns the source even when it is not configured, so GBIF links survive switching GBIF off' do
      expect(Hyrax.config.specimen_record_sources).to eq([:idigbio])
      document = SolrDocument.new('remote_source_tesim' => ['gbif'])
      expect(described_class.stored_source_for(document)).to be_a(Morphosource::SpecimenSources::GbifSource)
    end

    it 'returns nil for a user-created specimen' do
      expect(described_class.stored_source_for(SolrDocument.new({}))).to be_nil
    end

    it 'returns nil for an unknown stored remote_source' do
      document = SolrDocument.new('remote_source_tesim' => ['nope'])
      expect(described_class.stored_source_for(document)).to be_nil
    end
  end
end
