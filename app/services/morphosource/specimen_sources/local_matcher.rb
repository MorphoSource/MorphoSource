module Morphosource
  module SpecimenSources
    # Finds the MorphoSource specimens that remote search hits already exist as, so a search can offer the
    # existing specimen instead of importing a second copy. A specimen matches a hit when it has the hit's
    # occurrence ID (case-insensitive), or the hit's record ID stored for that source (e.g. gbif_occurrence_key).
    class LocalMatcher
      include SolrHelper

      # @param hits [Array<SearchHit>]
      # @param local_docs [Array<SolrDocument>] specimens already found, e.g. by the MorphoSource search
      def initialize(hits, local_docs: [])
        @hits = hits.flat_map(&:all_hits)
        @docs = (Array(local_docs) + matching_docs).uniq(&:id)
      end

      # @return [SolrDocument, nil] the existing specimen for the hit or any of its duplicates
      def match_for(hit)
        hit.all_hits.each do |candidate|
          doc = docs.find { |d| matches?(d, candidate) }
          return doc if doc
        end
        nil
      end

      private

        attr_reader :hits, :docs

        def matches?(doc, hit)
          return true if hit.occurrence_key && occurrence_keys(doc).include?(hit.occurrence_key)
          field = record_id_field(hit.source_key)
          field.present? && Array(doc["#{field}_tesim"]).include?(hit.id)
        end

        def occurrence_keys(doc)
          Array(doc['occurrence_id_ssim'] || doc['occurrence_id_tesim']).map { |id| id.to_s.strip.downcase }
        end

        # e.g. 'gbif_occurrence_key'; the first of the source's remote ID fields is its record ID
        def record_id_field(source_key)
          ::BiologicalSpecimen::REMOTE_RECORD_ID_FIELDS[source_key.to_s]&.first
        end

        def matching_docs
          clauses = []
          occurrence_ids = hits.map(&:occurrence_id).compact.uniq
          clauses << terms_clause('occurrence_id_ssim', occurrence_ids) if occurrence_ids.any?
          hits.group_by(&:source_key).each do |source_key, source_hits|
            field = record_id_field(source_key)
            clauses << terms_clause("#{field}_tesim", source_hits.map(&:id).uniq) if field.present?
          end
          return [] if clauses.empty?

          query = "#{solrize('has_model', :symbol)}:BiologicalSpecimen AND (#{clauses.join(' OR ')})"
          solr_service.new.get_docs(query, rows: hits.length * 2).map { |hit| SolrDocument.new(hit) }
        rescue StandardError => e
          # Without matches the search still works; hits just aren't marked as already in MorphoSource
          Rails.logger.error "SpecimenSources::LocalMatcher: Solr lookup failed: #{e.message}"
          []
        end

        # Quoted so IDs with spaces, colons, or hyphens match as one phrase
        def terms_clause(field, values)
          "#{field}:(#{values.map { |value| "\"#{RSolr.solr_escape(value.to_s)}\"" }.join(' OR ')})"
        end
    end
  end
end
