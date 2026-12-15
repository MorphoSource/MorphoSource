# frozen_string_literal: true

# Mint a Crossref DOI for an existing Media work that does not have one yet.
#
# Intended for bulk minting, so each DOI is minted in a background worker
# instead of a long-running console loop on a web pod:
#
#   media_ids.each { |id| MintMediaDoiJob.perform_later(id) }
class MintMediaDoiJob < Hyrax::ApplicationJob
  queue_as Hyrax.config.update_slow_queue_name

  # @param media_id [String]
  def perform(media_id)
    media = Media.find(media_id)
    return Rails.logger.info("DOI for Media #{media_id} exists already") if media.doi.present?

    result = media.mint_doi(target_url(media_id))

    # DoiBehavior#mint_doi rescues errors and returns them, so re-raise to
    # fail the job and send it to the failed queue for retry.
    raise result if result.is_a?(Exception)
    raise StandardError, "No DOI returned for Media #{media_id}" if result.blank?

    result
  end

  private

  def target_url(media_id)
    Rails.application.routes.url_helpers.media_showcase_url(
      id: media_id, host: ENV['HOST_NAME'], protocol: 'https'
    )
  end
end
