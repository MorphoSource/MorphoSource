module Morphosource
  module SolrDocumentBehavior
    extend ActiveSupport::Concern
    include Morphosource::Works::MimeTypes

    # The remote source this specimen's metadata was imported from, nil when user-created
    def remote_record_source
      Morphosource::SpecimenSources.stored_source_for(self)
    end

    # displays the record source for specimens
    def object_record_source
      source = remote_record_source
      return 'User Created' unless source

      url = remote_record_url
      url.present? ? ActionController::Base.helpers.link_to(source.label, url) : source.label
    end

    # Public page for this specimen's record at the source it was imported from
    def remote_record_url
      source = remote_record_source
      return "" unless source

      record_id = Array(send(source.record_id_field)).first
      record_id.present? ? source.record_url(record_id).to_s : ""
    end

    def idigbio_url
      if idigbio_uuid
        "https://www.idigbio.org/portal/records/#{idigbio_uuid.first}"
      else
        ""
      end
    end

    def collection_member_count
      Collection.find(id).group_member_count
    end
  end
end
