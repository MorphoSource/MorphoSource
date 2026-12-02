module Morphosource
  module SpecimenSources
    # A remote record found by a specimen search, with just enough to list it and select it.
    # Selecting a hit fetches the full Record with Resolver#find_by_id(hit.source_key, hit.id).
    class SearchHit
      attr_reader :source, :id, :dataset_id, :occurrence_id, :institution_code, :collection_code,
                  :catalog_number, :scientific_name, :basis_of_record

      # Hits for the same occurrence from lower-priority sources, set by Resolver#search
      attr_reader :duplicates

      def initialize(source:, id:, dataset_id: nil, occurrence_id: nil, institution_code: nil, collection_code: nil,
                     catalog_number: nil, scientific_name: nil, basis_of_record: nil)
        @source = source
        @id = id.to_s
        @dataset_id = dataset_id.presence
        @occurrence_id = occurrence_id.to_s.strip.presence
        @institution_code = institution_code.presence
        @collection_code = collection_code.presence
        @catalog_number = catalog_number.presence
        @scientific_name = scientific_name.to_s.strip.presence
        @basis_of_record = basis_of_record.presence
        @duplicates = []
      end

      def source_key
        source.key
      end

      def source_label
        source.label
      end

      def url
        source.record_url(id)
      end

      # Occurrence IDs are matched case-insensitively, as in Base#occurrence_id_match?
      def occurrence_key
        occurrence_id&.downcase
      end

      # e.g. "Preserved specimen" from GBIF's PRESERVED_SPECIMEN or iDigBio's "PreservedSpecimen"
      def basis_of_record_label
        return nil unless basis_of_record
        basis_of_record.to_s.underscore.humanize
      end

      # This hit and its duplicates, highest priority first
      def all_hits
        [self] + duplicates
      end
    end
  end
end
