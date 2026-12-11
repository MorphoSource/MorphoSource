module Morphosource
  module SpecimenSources
    # Interface for a remote specimen source that maps its records to Record objects.
    class Base
      # these BSO values expect an array (see: Hyrax::BiologicalSpecimenForm.build_permitted_params)
      BSO_ARRAY_VALUES = ['creator', 'periodic_time', 'related_url'].freeze

      # most hits a search returns per source
      SEARCH_LIMIT = 100
      # seconds; longer than an occurrence ID lookup since a search can match many records
      SEARCH_TIMEOUT = 10

      # Search terms #search accepts, keyed as in PhysicalObjectsSearchService
      SEARCH_TERMS = %w[occurrence_id institution_code collection_code catalog_number
                        taxonomy_genus taxonomy_species].freeze

      # @return [Symbol] key used in Hyrax.config.specimen_record_sources
      def key
        raise NotImplementedError
      end

      # @return [String] display name, e.g. "iDigBio"
      def label
        raise NotImplementedError
      end

      # @return [String] organization Solr field holding this source's dataset IDs
      def org_dataset_field
        raise NotImplementedError
      end

      # @return [Symbol] specimen field holding this source's record ID
      def record_id_field
        raise NotImplementedError
      end

      # @return [Symbol] specimen field holding this source's dataset ID
      def dataset_id_field
        raise NotImplementedError
      end

      # @return [String] value shown in the specimen list's "Source" facet and sort column
      def aggregator_label
        "#{label} Aggregator"
      end

      # @return [Symbol] Organization property holding this source's dataset IDs
      def org_dataset_property
        raise NotImplementedError
      end

      # @return [Array<Record>] records whose occurrence ID matches exactly (case-insensitive)
      # @raise [SourceError]
      def find_by_occurrence_id(occurrence_id)
        raise NotImplementedError
      end

      # @return [Record, nil]
      # @raise [SourceError]
      def find_by_id(id)
        raise NotImplementedError
      end

      # @return [String, nil] public page for one of this source's records, nil when the source has none
      def record_url(id)
        raise NotImplementedError
      end

      # @return [String, nil] public page for one of this source's datasets, nil when the source has none
      def dataset_url(dataset_id)
        raise NotImplementedError
      end

      # @return [Hash] GBIF backbone taxonomy params for the record
      def gbif_taxonomy_params(record)
        raise NotImplementedError
      end

      # Every term given must narrow the search: a source that can't apply a term returns no hits rather than
      # searching without it, which would list records that don't match (e.g. a whole institution's specimens
      # for an institution code + epithet search).
      # @param params [Hash] search terms (see SEARCH_TERMS), string keys
      # @return [Array<SearchHit>] empty when no term can be searched in this source
      # @raise [SourceError]
      def search(params, limit: SEARCH_LIMIT)
        raise NotImplementedError
      end

      private

        def occurrence_id_match?(candidate, occurrence_id)
          candidate.to_s.strip.casecmp?(occurrence_id.to_s.strip)
        end

        # Drop sex values not in the controlled vocabulary
        def filter_sex(params)
          return params unless params.key?('sex')
          sex_field_values = Morphosource::SexFieldService.new.option_values
          params.delete('sex') unless sex_field_values.include?(params['sex'].to_s.capitalize)
          params
        end
    end
  end
end
