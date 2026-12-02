module Morphosource
  module SpecimenSources
    # Specimen records from the GBIF occurrence API
    class GbifSource < Base
      # Darwin Core term (local name) => specimen field
      DATA_BSO_MAPPING = {
        'institutionCode' => 'institution_code',
        'collectionCode' => 'collection_code',
        'catalogNumber' => 'catalog_number',
        'occurrenceID' => 'occurrence_id',
        'references' => 'related_url',
        'recordedBy' => 'creator',
        'sex' => 'sex',
        'decimalLatitude' => 'latitude',
        'decimalLongitude' => 'longitude',
        'earliestEpochOrLowestSeries' => 'periodic_time',
        'locality' => 'original_location',
        'verbatimLocality' => 'original_location',
        'country' => 'original_location'
      }.freeze

      TAXONOMY_MAPPING = {
        'kingdom' => 'taxonomy_kingdom',
        'phylum' => 'taxonomy_phylum',
        'class' => 'taxonomy_class',
        'order' => 'taxonomy_order',
        'family' => 'taxonomy_family',
        'genus' => 'taxonomy_genus',
        'specificEpithet' => 'taxonomy_species',
        'infraspecificEpithet' => 'taxonomy_subspecies'
      }.freeze

      # seconds; short so a slow source falls through to the next one
      LOOKUP_TIMEOUT = 5

      # Search term => GBIF occurrence search parameter; codes and occurrence IDs match case-insensitively
      SEARCH_MAPPING = {
        'occurrence_id' => 'occurrenceID',
        'institution_code' => 'institutionCode',
        'collection_code' => 'collectionCode',
        'catalog_number' => 'catalogNumber'
      }.freeze

      # Kinds of GBIF record (basisOfRecord) a specimen search returns. GBIF's values:
      #   PRESERVED_SPECIMEN  included  a physical specimen in a collection
      #   FOSSIL_SPECIMEN     included  a physical fossil in a collection
      #   LIVING_SPECIMEN     included  alive in a zoo, aquarium, or botanic garden
      #   OCCURRENCE          included  unspecified; some museums publish their specimens this way
      #   MATERIAL_SAMPLE     excluded  tissue, DNA, or environmental samples, mostly GenBank and barcode records; a
      #                                 voucher, if any, is usually published separately as a PRESERVED_SPECIMEN.
      #                                 Could be included if MorphoSource specimens turn up as samples.
      #   MATERIAL_CITATION   excluded  a specimen mentioned in a publication, a second copy of a real specimen
      #   HUMAN_OBSERVATION   excluded  sightings (iNaturalist, eBird); most of GBIF, and would bury specimens
      #   MACHINE_OBSERVATION excluded  camera traps, acoustic and other sensors
      #   OBSERVATION         excluded  unspecified observations
      # see: https://gbif.github.io/gbif-api/apidocs/org/gbif/api/vocabulary/BasisOfRecord.html
      SEARCH_BASIS_OF_RECORD = %w[PRESERVED_SPECIMEN FOSSIL_SPECIMEN LIVING_SPECIMEN OCCURRENCE].freeze

      def key
        :gbif
      end

      def label
        'GBIF'
      end

      def org_dataset_field
        'gbif_dataset_key_tesim'
      end

      def record_id_field
        :gbif_occurrence_key
      end

      def dataset_id_field
        :gbif_dataset_key
      end

      def org_dataset_property
        :gbif_dataset_key
      end

      def search(params, limit: SEARCH_LIMIT)
        query = search_query(params)
        # GBIF ignores parameters it doesn't support, so an empty query would match every occurrence
        return [] if query.empty?

        query << ['limit', limit]
        result = Morphosource::Gbif.occurrence_search(RestClient::ParamsArray.new(query), timeout: SEARCH_TIMEOUT, retry_rate_limits: false)
        raise SourceError, error_message(result) unless result[:status] == :success

        occurrences = Array(result[:data])
        # A full-text epithet search can also match other fields, e.g. a locality; keep exact epithet matches
        if (epithet = epithet_only(params))
          occurrences = occurrences.select { |occurrence| occurrence['specificEpithet'].to_s.casecmp?(epithet) }
        end
        occurrences.map { |occurrence| to_search_hit(occurrence) }
      end

      def find_by_occurrence_id(occurrence_id)
        result = Morphosource::Gbif.occurrence_search({ occurrenceID: occurrence_id, limit: 20 }, timeout: LOOKUP_TIMEOUT)
        raise SourceError, error_message(result) unless result[:status] == :success

        Array(result[:data])
          .select { |occurrence| occurrence_id_match?(occurrence['occurrenceID'], occurrence_id) }
          .map { |occurrence| to_record(occurrence) }
      end

      def find_by_id(occurrence_key)
        return nil unless occurrence_key.present?

        result = Morphosource::Gbif.occurrence(occurrence_key, timeout: LOOKUP_TIMEOUT)
        raise SourceError, error_message(result) unless result[:status] == :success

        result[:data].present? ? to_record(result[:data]) : nil
      end

      def record_url(occurrence_key)
        "https://www.gbif.org/occurrence/#{occurrence_key}"
      end

      def dataset_url(dataset_key)
        "https://www.gbif.org/dataset/#{dataset_key}"
      end

      def gbif_taxonomy_params(record)
        taxon_key = record.raw['acceptedTaxonKey'].presence || record.raw['taxonKey']
        return {} unless taxon_key.present?
        Morphosource::GbifSearchService.taxonomy_params_from_gbif(taxon_key).presence || {}
      end

      private

        # @return [Array<Array>] [parameter, value] pairs; ParamsArray repeats basisOfRecord as GBIF expects
        def search_query(params)
          query = SEARCH_MAPPING.filter_map do |term, parameter|
            value = params[term].to_s.strip
            [parameter, value] if value.present?
          end

          name = scientific_name_query(params['taxonomy_genus'], params['taxonomy_species'])
          query << ['scientificName', name] if name.present?
          epithet = epithet_only(params)
          query << ['q', epithet] if epithet
          return [] if query.empty?

          SEARCH_BASIS_OF_RECORD.each { |basis| query << ['basisOfRecord', basis] }
          query
        end

        # GBIF searches names, not ranks: a genus, or a binomial built from genus and epithet
        def scientific_name_query(genus, species)
          genus = genus.to_s.strip
          species = species.to_s.strip
          return species if species.include?(' ')
          return "#{genus} #{species}" if genus.present? && species.present?
          genus.presence
        end

        # An epithet without a genus isn't a name GBIF can search, and GBIF has no epithet parameter (it ignores
        # unknown ones), so it's searched as full text and the hits filtered to that epithet
        def epithet_only(params)
          species = params['taxonomy_species'].to_s.strip
          return nil if species.blank? || species.include?(' ') || params['taxonomy_genus'].present?
          species
        end

        def to_search_hit(occurrence)
          SearchHit.new(
            source: self,
            id: occurrence['key'],
            dataset_id: occurrence['datasetKey'],
            occurrence_id: occurrence['occurrenceID'],
            institution_code: occurrence['institutionCode'],
            collection_code: occurrence['collectionCode'],
            catalog_number: occurrence['catalogNumber'],
            scientific_name: [occurrence['genus'], occurrence['specificEpithet']].compact.join(' ').presence ||
                             occurrence['scientificName'],
            basis_of_record: occurrence['basisOfRecord']
          )
        end

        def to_record(occurrence)
          verbatim = verbatim_terms(occurrence['key'])
          Record.new(
            source: self,
            id: occurrence['key'].to_s,
            dataset_id: occurrence['datasetKey'],
            occurrence_id: occurrence['occurrenceID'],
            specimen_params: specimen_params(occurrence, verbatim),
            provider_taxonomy_params: taxonomy_params(verbatim),
            raw: occurrence
          )
        end

        # Verbatim values keyed by DwC local name, or {} if the verbatim record can't be fetched
        def verbatim_terms(occurrence_key)
          result = Morphosource::Gbif.occurrence_verbatim(occurrence_key, timeout: LOOKUP_TIMEOUT)
          unless result[:status] == :success && result[:data].is_a?(Hash)
            Rails.logger.error "SpecimenSources::GbifSource: verbatim lookup failed for #{occurrence_key}: #{error_message(result)}"
            return {}
          end

          result[:data].each_with_object({}) do |(term, value), terms|
            terms[term.to_s.split('/').last] = value.to_s if value.present? && !value.is_a?(Enumerable)
          end
        end

        # original_location is set to whichever of locality, verbatimLocality, country occurs first
        def specimen_params(occurrence, verbatim)
          bso_params = {
            'gbif_occurrence_key' => occurrence['key'].to_s,
            'gbif_dataset_key' => occurrence['datasetKey'],
            'remote_source' => key.to_s,
            'vouchered' => 'Yes'
          }
          DATA_BSO_MAPPING.each do |term, field|
            value = verbatim[term].presence || occurrence[term].presence&.to_s
            next unless value.present?
            bso_params[field] ||= BSO_ARRAY_VALUES.include?(field) ? [value] : value
          end
          filter_sex(bso_params)
        end

        def taxonomy_params(verbatim)
          TAXONOMY_MAPPING.each_with_object({}) do |(term, field), params|
            params[field] = verbatim[term] if verbatim[term].present?
          end
        end

        def error_message(result)
          result[:message] || result[:data].to_s
        end
    end
  end
end
