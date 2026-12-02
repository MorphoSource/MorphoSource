module Morphosource
  module SpecimenSources
    # Finds the best remote record for an occurrence ID, trying sources in priority order.
    class Resolver
      # status is one of :found, :not_found, :org_mismatch, :invalid_occurrence_id; source_errors lists sources whose lookup failed
      Result = Struct.new(:status, :record, :candidates, :source_errors, keyword_init: true) do
        def found?
          status == :found
        end

        def source_errors
          self[:source_errors] || []
        end
      end

      # hits are de-duplicated across sources (see #search); source_errors and truncated_sources list source keys
      SearchResult = Struct.new(:hits, :sources, :source_errors, :truncated_sources, keyword_init: true) do
        def errored_sources
          sources.select { |source| source_errors.include?(source.key) }
        end

        def searched_sources
          sources.reject { |source| source_errors.include?(source.key) }
        end

        def truncated?
          truncated_sources.any?
        end
      end

      attr_reader :organization, :sources

      # valid if 8 characters minimum AND has both a letter and a number
      def self.valid_occurrence_id?(occurrence_id)
        occurrence_id = occurrence_id.to_s
        occurrence_id.length >= 8 && occurrence_id.count('0-9') > 0 && occurrence_id.count('a-zA-Z') > 0
      end

      # @param organization_id [String, Array<String>] ID of the specimen's organization
      # @param sources [Array<Base>]
      def initialize(organization_id: nil, sources: Morphosource::SpecimenSources.configured)
        @sources = sources
        organization_id = Array(organization_id).first
        @organization = organization_id.present? ? SolrDocument.find(organization_id) : nil
      rescue Blacklight::Exceptions::RecordNotFound
        @organization = nil
      end

      # @param occurrence_id [String, Array<String>]
      # @return [Result]
      def find_by_occurrence_id(occurrence_id)
        occurrence_id = Array(occurrence_id).first.to_s.strip
        unless self.class.valid_occurrence_id?(occurrence_id)
          return Result.new(status: :invalid_occurrence_id, candidates: [])
        end

        mismatched = []
        source_errors = []
        sources.each do |source|
          records = lookup(source, source_errors) { source.find_by_occurrence_id(occurrence_id) } || []
          next if records.empty?

          matching = records.select { |record| org_matches?(source, record) }
          if matching.empty?
            Rails.logger.debug "SpecimenSources::Resolver: #{source.label} record(s) for #{occurrence_id} not in organization #{organization&.id} datasets"
            mismatched.concat(records)
            next
          end

          return Result.new(status: :found, record: matching.first, candidates: matching, source_errors: source_errors)
        end

        Result.new(status: mismatched.any? ? :org_mismatch : :not_found, candidates: mismatched, source_errors: source_errors)
      end

      # Searches every source. A record found by more than one source is listed once, under the
      # highest-priority source, with the other sources' hits as its duplicates. Records are matched
      # by occurrence ID; records without one are always listed.
      # @param params [Hash] search terms (see Base::SEARCH_TERMS)
      # @return [SearchResult]
      def search(params, limit: Base::SEARCH_LIMIT)
        params = params.to_h.stringify_keys.slice(*Base::SEARCH_TERMS)
        source_errors = []
        truncated_sources = []
        hits_by_source = sources.map do |source|
          hits = lookup(source, source_errors) { source.search(params, limit: limit) } || []
          truncated_sources << source.key if hits.length >= limit
          hits
        end

        SearchResult.new(hits: merge_duplicates(hits_by_source), sources: sources,
                         source_errors: source_errors, truncated_sources: truncated_sources)
      end

      # @param source_key [Symbol, String]
      # @return [Record, nil]
      def find_by_id(source_key, id)
        source = Morphosource::SpecimenSources.for(source_key)
        lookup(source) { source.find_by_id(id) }
      end

      private

        def lookup(source, source_errors = [])
          yield
        rescue StandardError => e
          Rails.logger.error "SpecimenSources::Resolver: #{source.label} lookup failed: #{e.message}"
          source_errors << source.key
          nil
        end

        # A source can publish the same occurrence ID in several datasets, and those stay listed
        # separately; only another source's copy of an occurrence is folded into the first hit.
        # @param hits_by_source [Array<Array<SearchHit>>] in source priority order
        def merge_duplicates(hits_by_source)
          first_hits = {}
          hits_by_source.each_with_object([]) do |hits, merged|
            listed_here = {}
            hits.each do |hit|
              primary = hit.occurrence_key && first_hits[hit.occurrence_key]
              if primary
                primary.duplicates << hit
              else
                merged << hit
                listed_here[hit.occurrence_key] ||= hit if hit.occurrence_key
              end
            end
            first_hits.merge!(listed_here)
          end
        end

        def org_matches?(source, record)
          org_dataset_ids = Array(organization&.[](source.org_dataset_field))
          return true if org_dataset_ids.empty? || record.dataset_id.blank?
          org_dataset_ids.include?(record.dataset_id)
        end
    end
  end
end
