# frozen_string_literal: true

require 'rails_helper'

RSpec.describe MintMediaDoiJob do
  before do
    allow(Hyrax.config).to receive(:host_name).and_return('www.example.org')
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

    it 'enqueues a single job with the ID string' do
      expect { described_class.perform_later(SolrDocument.new('id' => 'm1')) }
        .to have_enqueued_job(described_class).with('m1').exactly(:once)
    end

    it 'fans out to one job per unique Media' do
      works = [[SolrDocument.new('id' => 'm1'), { 'id' => 'm2' }], 'm3', 'm1']

      expect { described_class.perform_later(works, Valkyrie::ID.new('m4')) }
        .to have_enqueued_job(described_class).exactly(4).times

      enqueued_args = ActiveJob::Base.queue_adapter.enqueued_jobs.map { |job| job[:args] }
      expect(enqueued_args).to eq([['m1'], ['m2'], ['m3'], ['m4']])
    end

    it 'enqueues nothing for an empty array' do
      expect { described_class.perform_later([]) }.not_to have_enqueued_job(described_class)
    end

    it 'raises before enqueuing anything if any input is unsupported' do
      expect { described_class.perform_later(['m1', 42]) }.to raise_error(ArgumentError)
      expect(ActiveJob::Base.queue_adapter.enqueued_jobs).to be_empty
    end

    it 'serializes only the ID when enqueued through .set' do
      expect { described_class.set(priority: 1).perform_later(SolrDocument.new('id' => 'm1')) }
        .to have_enqueued_job(described_class).with('m1')
    end

    it 'refuses several Media in one job when enqueued through .set' do
      expect { described_class.set(priority: 1).perform_later(%w[m1 m2]) }
        .to raise_error(ArgumentError, /one DOI per job/)
    end
  end

  describe '#perform' do
    it 'mints a DOI pointing at the media showcase page' do
      media = stub_media('m1')

      expect(described_class.perform_now('m1')).to eq('10.1234/m1')
      expect(media).to have_received(:mint_doi).with('https://www.example.org/concern/media/m1')
    end

    it 'accepts the same input types as .perform_later' do
      stub_media('m1')

      expect(described_class.perform_now(SolrDocument.new('id' => 'm1'))).to eq('10.1234/m1')
    end

    it 'refuses several Media in one job' do
      expect { described_class.perform_now(%w[m1 m2]) }.to raise_error(ArgumentError, /one DOI per job/)
    end

    it 'skips Media that already have a DOI' do
      media = stub_media('m1', doi: ['10.1234/existing'])

      expect(described_class.perform_now('m1')).to be_nil
      expect(media).not_to have_received(:mint_doi)
    end

    it 're-raises an error returned by mint_doi so the job fails' do
      stub_media('m1', mint_result: StandardError.new('Creator display name is nil'))

      expect { described_class.perform_now('m1') }.to raise_error(StandardError, 'Creator display name is nil')
    end

    it 'raises when no DOI is returned' do
      stub_media('m1', mint_result: nil)

      expect { described_class.perform_now('m1') }.to raise_error(StandardError, /No DOI returned for Media m1/)
    end

    it 'raises when the Media does not exist' do
      allow(Media).to receive(:find).with('missing').and_raise(ActiveFedora::ObjectNotFoundError)

      expect { described_class.perform_now('missing') }.to raise_error(ActiveFedora::ObjectNotFoundError)
    end
  end
end
