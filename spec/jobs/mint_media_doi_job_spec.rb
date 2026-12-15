# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MintMediaDoiJob do
  describe '#perform' do
    let(:media_id) { 'media-123' }
    let(:media)    { double('Media', doi: doi) }
    let(:doi)      { [] }

    before do
      allow(Media).to receive(:find).with(media_id).and_return(media)
      allow(ENV).to receive(:[]).and_call_original
      allow(ENV).to receive(:[]).with('HOST_NAME').and_return('www.example.org')
    end

    context 'when the media has no DOI' do
      it 'mints a DOI pointing at the media showcase page' do
        allow(media).to receive(:mint_doi).and_return('10.1234/m123')

        expect(described_class.perform_now(media_id)).to eq('10.1234/m123')
        expect(media).to have_received(:mint_doi).with('https://www.example.org/concern/media/media-123')
      end

      it 're-raises an error returned by mint_doi so the job fails' do
        allow(media).to receive(:mint_doi).and_return(StandardError.new('Creator display name is nil'))

        expect { described_class.perform_now(media_id) }.to raise_error(StandardError, 'Creator display name is nil')
      end

      it 'raises when no DOI is returned' do
        allow(media).to receive(:mint_doi).and_return(nil)

        expect { described_class.perform_now(media_id) }.to raise_error(StandardError, /No DOI returned/)
      end
    end

    context 'when the media already has a DOI' do
      let(:doi) { ['10.1234/existing'] }

      it 'does not mint a new DOI' do
        allow(media).to receive(:mint_doi)

        described_class.perform_now(media_id)

        expect(media).not_to have_received(:mint_doi)
      end
    end
  end
end
