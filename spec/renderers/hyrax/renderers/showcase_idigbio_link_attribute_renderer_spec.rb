# frozen_string_literal: true
require 'rails_helper'

RSpec.describe Hyrax::Renderers::ShowcaseIdigbioLinkAttributeRenderer do
  subject(:renderer) { described_class.new(nil, nil) }

  describe '#generated_link_from_bso' do
    it 'links a GBIF-imported specimen to its occurrence page' do
      document = SolrDocument.new('remote_source_tesim' => ['gbif'], 'gbif_occurrence_key_tesim' => ['5146756742'])
      expect(renderer.generated_link_from_bso(document))
        .to include('https://www.gbif.org/occurrence/5146756742', '>GBIF</a>')
    end

    it 'links an iDigBio-imported specimen to its record page' do
      document = SolrDocument.new('idigbio_uuid_tesim' => ['8cfe8d15'])
      expect(renderer.generated_link_from_bso(document))
        .to include('https://www.idigbio.org/portal/records/8cfe8d15', '>iDigBio</a>')
    end

    it 'shows User Created without a link' do
      expect(renderer.generated_link_from_bso(SolrDocument.new({}))).to eq('<span>User Created</span>')
    end
  end
end
