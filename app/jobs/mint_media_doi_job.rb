# frozen_string_literal: true

# Mint a Crossref DOI for an existing Media work that does not have one yet.
#
# Each job mints exactly one DOI. perform_later accepts any mix of:
#   - ID strings (or Valkyrie::IDs)
#   - SolrDocuments
#   - Solr hits (plain hashes, or ActiveFedora::SolrHit)
#   - ActiveFedora objects
#   - Valkyrie resources
# individually, as several arguments, or in (nested) arrays, and enqueues one
# job per unique Media:
#
#   MintMediaDoiJob.perform_later(media_id)            # 1 job
#   MintMediaDoiJob.perform_later(solr_doc, media)     # 2 jobs
#   MintMediaDoiJob.perform_later(media_ids)           # one job per ID
#
# Only ID strings are serialized into the queue; each Media is loaded fresh
# when its job runs.
class MintMediaDoiJob < Hyrax::ApplicationJob
  queue_as Hyrax.config.update_slow_queue_name

  # Fans out to one job per Media.
  #
  # @return [Array<MintMediaDoiJob, false>] the enqueued jobs
  # @raise [ArgumentError] for input with no recognizable ID
  def self.perform_later(*works)
    media_ids_for(*works).map { |id| super(id) }
  end

  # Safety net for enqueue paths that bypass .perform_later above
  # (e.g. MintMediaDoiJob.set(wait: 1.hour).perform_later(...)):
  # still serialize only an ID, and refuse to put several Media in one job.
  before_enqueue do |job|
    job.arguments = [job.class.single_media_id(*job.arguments)]
  end

  # @param work [String, Valkyrie::ID, SolrDocument, Hash, ActiveFedora::SolrHit,
  #   ActiveFedora::Base, Valkyrie::Resource]
  # @return [String, nil] the new DOI, or nil if the Media already had one
  # @raise [StandardError] if minting fails, so the job lands in the failed queue
  def perform(work)
    media_id = self.class.single_media_id(work)
    media = Media.find(media_id)
    if media.doi.present?
      Rails.logger.info("DOI for Media #{media_id} exists already")
      return
    end

    result = media.mint_doi(target_url(media_id))

    # DoiBehavior#mint_doi rescues errors and returns them instead of raising
    raise result if result.is_a?(Exception)
    raise StandardError, "No DOI returned for Media #{media_id}" if result.blank?

    result
  end

  # Reduces any supported input (see class docs) to a flat, unique list of ID strings.
  #
  # @raise [ArgumentError] for input with no recognizable ID
  def self.media_ids_for(*works)
    works.flat_map { |work| work.is_a?(Array) ? media_ids_for(*work) : [media_id_for(work)] }.uniq
  end

  # @raise [ArgumentError] unless the input resolves to exactly one Media
  def self.single_media_id(*works)
    ids = media_ids_for(*works)
    return ids.first if ids.one?

    raise ArgumentError, "MintMediaDoiJob mints one DOI per job but got #{ids.size} Media; " \
                         "use MintMediaDoiJob.perform_later to enqueue one job each"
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

  def target_url(media_id)
    Rails.application.routes.url_helpers.media_showcase_url(
      id: media_id, host: ENV['HOST_NAME'], protocol: 'https'
    )
  end
end
