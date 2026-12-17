# frozen_string_literal: true

class MintMediaDoiJob < Hyrax::ApplicationJob
  queue_as Hyrax.config.update_slow_queue_name

  # @param media_id [String]
  def perform(media_id)
    media = Media.find(media_id)
    return if media.doi.present?

    result = media.mint_doi(target_url(media_id))
    raise result if result.is_a?(Exception)
  end

  private

  def target_url(media_id)
    Rails.application.routes.url_helpers.media_showcase_url(id: media_id, host: Hyrax.config.host_name, protocol: 'https')
  end
end
