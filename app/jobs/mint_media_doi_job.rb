# frozen_string_literal: true

# Mint Crossref DOIs for existing Media works that do not have one yet.
#
# Accepts one or more Media, given as any mix of:
#   - ID strings (or Valkyrie::IDs)
#   - SolrDocuments
#   - Solr hits (plain hashes, or ActiveFedora::SolrHit)
#   - ActiveFedora objects
#   - Valkyrie resources
# individually, as several arguments, or in (nested) arrays:
#
#   MintMediaDoiJob.perform_later(media_id)
#   MintMediaDoiJob.perform_later(solr_doc, media_object)
#   MintMediaDoiJob.perform_later(media_ids)
#
# Everything is reduced to ID strings before the job is enqueued, so only IDs
# are serialized into the queue and each Media is loaded fresh when the job runs.
#
# Media in one job are minted one after another. For large runs, enqueue
# small batches so workers can process them in parallel:
#
#   media_ids.each_slice(25) { |batch| MintMediaDoiJob.perform_later(batch) }
class MintMediaDoiJob < Hyrax::ApplicationJob
  queue_as Hyrax.config.update_slow_queue_name

  before_enqueue do |job|
    job.arguments = job.class.media_ids_for(*job.arguments)
  end

  # @param works [Array<String, Valkyrie::ID, SolrDocument, Hash, ActiveFedora::SolrHit,
  #   ActiveFedora::Base, Valkyrie::Resource, Array>]
  # @return [Hash{String => String}] Media ID => newly minted DOI
  # @raise [StandardError] if any Media failed; the others are still minted,
  #   and retrying the job skips Media that already have a DOI
  def perform(*works)
    ids = self.class.media_ids_for(*works)
    minted = {}
    failures = {}

    ids.each do |id|
      doi = mint(id)
      minted[id] = doi if doi
    rescue StandardError => e
      failures[id] = e.message
      Rails.logger.error("Error minting DOI for Media #{id}: #{e.message}")
    end

    if failures.any?
      details = failures.map { |id, message| "#{id} (#{message})" }.join('; ')
      raise StandardError, "Failed to mint DOIs for #{failures.size} of #{ids.size} Media: #{details}"
    end

    minted
  end

  # Reduces any supported input (see class docs) to a flat, unique list of ID strings.
  #
  # @raise [ArgumentError] for input with no recognizable ID
  def self.media_ids_for(*works)
    works.flat_map { |work| work.is_a?(Array) ? media_ids_for(*work) : [media_id_for(work)] }.uniq
  end

  def self.media_id_for(work)
    id = case work
         when String then work
         when Hash then work['id'] || work[:id]
         else work.id if work.respond_to?(:id) # SolrDocument, SolrHit, ActiveFedora, Valkyrie resource or ID
         end
    raise ArgumentError, "Can't find a Media ID in #{work.class}: #{work.inspect.truncate(100)}" if id.blank?

    id.to_s
  end
  private_class_method :media_id_for

  private

  # @return [String, nil] the new DOI, or nil if the Media already had one
  def mint(media_id)
    media = Media.find(media_id)
    if media.doi.present?
      Rails.logger.info("DOI for Media #{media_id} exists already")
      return
    end

    result = media.mint_doi(target_url(media_id))

    # DoiBehavior#mint_doi rescues errors and returns them instead of raising
    raise result if result.is_a?(Exception)
    raise StandardError, 'no DOI returned' if result.blank?

    result
  end

  def target_url(media_id)
    Rails.application.routes.url_helpers.media_showcase_url(
      id: media_id, host: ENV['HOST_NAME'], protocol: 'https'
    )
  end
end
