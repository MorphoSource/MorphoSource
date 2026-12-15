# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MintMediaDoiJob do
  before do
    allow(ENV).to receive(:[]).and_call_original
    allow(ENV).to receive(:[]).with('HOST_NAME').and_return('www.example.org')
  end

  def stub_media(id, doi: [], mint_result: "10.1234/#{id}")
    media = double("Media #{id}", doi: doi)
    allow(media).to receive(:mint_doi).and_return(mint_result)
    allow(Media).to receive(:find).with(id).and_return(media)
    media
  end

  describe '.media_ids_for' do
    it 'accepts an ID string' do
      expect(described_class.media_ids_for('m1')).to eq(['m1'])
    end

    it 'accepts a Valkyrie::ID' do
      expect(described_class.media_ids_for(Valkyrie::ID.new('m1'))).to eq(['m1'])
    end

    it 'accepts a SolrDocument' do
      expect(described_class.media_ids_for(SolrDocument.new('id' => 'm1'))).to eq(['m1'])
    end

    it 'accepts a Solr hit hash with string or symbol keys' do
      expect(described_class.media_ids_for({ 'id' => 'm1' }, { id: 'm2' })).to eq(%w[m1 m2])
    end

    it 'accepts an ActiveFedora::SolrHit' do
      expect(described_class.media_ids_for(ActiveFedora::SolrHit.new('id' => 'm1'))).to eq(['m1'])
    end

    it 'accepts an ActiveFedora object' do
      media = Media.new
      allow(media).to receive(:id).and_return('m1')

      expect(described_class.media_ids_for(media)).to eq(['m1'])
    end

    it 'accepts a Valkyrie resource' do
      resource = Hyrax::Resource.new(id: Valkyrie::ID.new('m1'))

      expect(described_class.media_ids_for(resource)).to eq(['m1'])
    end

    it 'accepts a nested, mixed array and removes duplicates' do
      works = ['m1', [SolrDocument.new('id' => 'm2'), { 'id' => 'm1' }], [[Valkyrie::ID.new('m3')]]]

      expect(described_class.media_ids_for(works)).to eq(%w[m1 m2 m3])
    end

    it 'raises for input without an ID' do
      expect { described_class.media_ids_for(42) }.to raise_error(ArgumentError, /Can't find a Media ID/)
      expect { described_class.media_ids_for({ 'title' => 'x' }) }.to raise_error(ArgumentError)
      expect { described_class.media_ids_for('') }.to raise_error(ArgumentError)
    end
  end

  describe '.perform_later' do
    around do |example|
      original_adapter = ActiveJob::Base.queue_adapter
      ActiveJob::Base.queue_adapter = :test
      example.run
      ActiveJob::Base.queue_adapter = original_adapter
    end

    it 'enqueues only ID strings' do
      expect { described_class.perform_later([SolrDocument.new('id' => 'm1'), { 'id' => 'm2' }], 'm3') }
        .to have_enqueued_job(described_class).with('m1', 'm2', 'm3')
    end

    it 'raises at enqueue time for unsupported input' do
      expect { described_class.perform_later(42) }.to raise_error(ArgumentError)
    end
  end

  describe '#perform' do
    it 'mints a DOI pointing at the media showcase page' do
      media = stub_media('m1')

      expect(described_class.perform_now('m1')).to eq('m1' => '10.1234/m1')
      expect(media).to have_received(:mint_doi).with('https://www.example.org/concern/media/m1')
    end

    it 'mints DOIs for every Media in an array' do
      stub_media('m1')
      stub_media('m2')

      expect(described_class.perform_now([{ 'id' => 'm1' }, SolrDocument.new('id' => 'm2')]))
        .to eq('m1' => '10.1234/m1', 'm2' => '10.1234/m2')
    end

    it 'skips Media that already have a DOI' do
      media = stub_media('m1', doi: ['10.1234/existing'])

      expect(described_class.perform_now('m1')).to eq({})
      expect(media).not_to have_received(:mint_doi)
    end

    it 'mints the rest, then raises listing the Media whose mint_doi returned an error' do
      stub_media('m1', mint_result: StandardError.new('Creator display name is nil'))
      good = stub_media('m2')

      expect { described_class.perform_now(%w[m1 m2]) }
        .to raise_error(StandardError, /1 of 2 Media: m1 \(Creator display name is nil\)/)
      expect(good).to have_received(:mint_doi)
    end

    it 'raises when no DOI is returned' do
      stub_media('m1', mint_result: nil)

      expect { described_class.perform_now('m1') }.to raise_error(StandardError, /m1 \(no DOI returned\)/)
    end

    it 'raises when the Media cannot be found' do
      allow(Media).to receive(:find).with('missing').and_raise(ActiveFedora::ObjectNotFoundError, 'not found')

      expect { described_class.perform_now('missing') }.to raise_error(StandardError, /missing \(not found\)/)
    end
  end
end
