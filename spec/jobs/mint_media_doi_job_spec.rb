# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MintMediaDoiJob do
  describe '#perform' do
    let(:media) { instance_double(Media, doi: [], mint_doi: '10.1234/M1') }

    before do
      allow(Hyrax.config).to receive(:host_name).and_return('www.example.org')
      allow(Media).to receive(:find).with('m1').and_return(media)
    end

    it 'mints a DOI that points to the media showcase page' do
      described_class.perform_now('m1')

      expect(media).to have_received(:mint_doi).with('https://www.example.org/concern/media/m1')
    end

    it 'skips media that already have a DOI' do
      allow(media).to receive(:doi).and_return(['10.1234/M1'])

      described_class.perform_now('m1')

      expect(media).not_to have_received(:mint_doi)
    end

    it 'raises the error that mint_doi returns' do
      allow(media).to receive(:mint_doi).and_return(StandardError.new('Creator display name is nil'))

      expect { described_class.perform_now('m1') }.to raise_error('Creator display name is nil')
    end
  end
end
