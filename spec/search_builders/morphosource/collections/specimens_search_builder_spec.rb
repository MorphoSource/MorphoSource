require 'rails_helper'

# frozen_string_literal: true
RSpec.describe Morphosource::Collections::SpecimensSearchBuilder do
  let(:user)      { User.create(email: 'registered@email.com', password: 'password') }
  let(:ability)   { ::Ability.new(user) }
  let(:scope)     { double(blacklight_config: CatalogController.blacklight_config, current_ability: ability, params: {}) }

  subject { described_class.new(scope) }

  describe 'return_selected_fields' do
    let(:selected_fields) { 'id,has_model_ssim,title_tesim,taxonomy_tesim,date_uploaded_dtsi,record_source_ssim,remote_source_tesim,gbif_occurrence_key_tesim,idigbio_uuid_tesim' }

    it 'filters by the selected fields' do
      expect(subject.return_selected_fields({})).to eq(selected_fields)
    end

    it 'includes every field the Source column resolves a source from' do
      source_fields = ['remote_source'] + Morphosource::SpecimenSources.all.map(&:record_id_field)
      expected = source_fields.map { |field| ActiveFedora.index_field_mapper.solr_name(field, :stored_searchable) }

      expect(subject.return_selected_fields({}).split(',')).to include(*expected)
    end
  end

  describe 'models' do
    it 'is BiologicalSpecimen' do
      expect(subject.models).to match_array([BiologicalSpecimen])
    end
  end
end
