require 'rails_helper'

RSpec.describe Morphosource::SpecimenSources::SearchHit do
  let(:source) { Morphosource::SpecimenSources::GbifSource.new }

  subject(:hit) do
    described_class.new(source: source, id: 5146756742, occurrence_id: '  URN:catalog:MVZ:Bird:1 ',
                        institution_code: '', basis_of_record: 'PRESERVED_SPECIMEN')
  end

  it 'normalizes its values' do
    expect(hit.id).to eq('5146756742')
    expect(hit.occurrence_id).to eq('URN:catalog:MVZ:Bird:1')
    expect(hit.institution_code).to be_nil
  end

  it 'matches occurrence IDs case-insensitively' do
    expect(hit.occurrence_key).to eq('urn:catalog:mvz:bird:1')
  end

  it 'describes its source' do
    expect(hit.source_key).to eq(:gbif)
    expect(hit.source_label).to eq('GBIF')
    expect(hit.url).to eq('https://www.gbif.org/occurrence/5146756742')
  end

  it 'humanizes GBIF and Darwin Core basis of record values' do
    expect(hit.basis_of_record_label).to eq('Preserved specimen')
    expect(described_class.new(source: source, id: 1, basis_of_record: 'FossilSpecimen').basis_of_record_label)
      .to eq('Fossil specimen')
  end

  it 'lists itself before its duplicates' do
    duplicate = described_class.new(source: Morphosource::SpecimenSources::IDigBioSource.new, id: 'uuid')
    hit.duplicates << duplicate
    expect(hit.all_hits).to eq([hit, duplicate])
  end
end
