module Morphosource
  # Remote sources specimen metadata is imported from, in Hyrax.config.specimen_record_sources order.
  module SpecimenSources
    # Raised by a source when its API returns an error or times out
    class SourceError < StandardError; end

    # Declaration order is the display precedence used by .stored_source_for
    SOURCES = {
      gbif: 'Morphosource::SpecimenSources::GbifSource',
      idigbio: 'Morphosource::SpecimenSources::IDigBioSource'
    }.freeze

    def self.configured
      Hyrax.config.specimen_record_sources.map { |key| self.for(key) }
    end

    def self.for(key)
      SOURCES.fetch(key.to_sym).constantize.new
    end

    def self.all
      SOURCES.keys.map { |key| self.for(key) }
    end

    # Source a stored specimen's metadata came from, for display.
    # @param record [#remote_source, #gbif_occurrence_key, #idigbio_uuid] specimen, Solr document or presenter
    # @return [Base, nil] nil when nothing identifies a source, i.e. the specimen was user-created
    def self.stored_source_for(record)
      key = Array(record.remote_source).first.presence
      key ||= all.find { |source| Array(record.send(source.record_id_field)).first.present? }&.key
      return nil unless key.present? && SOURCES.key?(key.to_sym)

      self.for(key)
    end

    def self.known?(key)
      key.present? && SOURCES.key?(key.to_s.to_sym)
    end
  end
end
