module Morphosource
  class RemoveCollectionAccessGrantsJob < ApplicationJob
    queue_as Hyrax.config.update_slow_queue_name

    BATCH_SIZE = 100

    ACCESS_TYPES = %w[edit read download discover].freeze

    # FileSets follow their Media through InheritPermissionsJob; Valkyrie FileSets can't be
    # loaded through ActiveFedora here.
    FILE_SET_MODELS = %w[FileSet Hyrax::FileSet].freeze

    # Enqueues grant removal for every record still granting the collection's groups, members or not,
    # plus the parent Media of every FileSet still granting them.
    #
    # @param collection_id [String]
    # @param roles [Array<String>] the deleted collection type's roles, e.g. MediaList::DEFAULT_GROUP_ROLES
    # @return [Array<String>] the ids enqueued
    def self.enqueue_for(collection_id, roles: ::Collection::DEFAULT_GROUP_ROLES)
      ids = (granted_ids(collection_id, roles, file_sets: false) + parent_media_ids(collection_id, roles)).uniq
      ids.each_slice(BATCH_SIZE) { |batch| perform_later(collection_id: collection_id, work_id: batch, roles: roles) }
      ids
    end

    # @param collection_id [String]
    # @param roles [Array<String>]
    # @return [Array<String>]
    def self.group_names(collection_id, roles = ::Collection::DEFAULT_GROUP_ROLES)
      roles.map { |role| "#{collection_id}_#{role}" }
    end

    def self.granted_ids(collection_id, roles, file_sets:)
      groups = group_names(collection_id, roles).map { |group| "\"#{group}\"" }.join(' OR ')
      grants = ACCESS_TYPES.map { |type| "#{type}_access_group_ssim:(#{groups})" }.join(' OR ')
      models = "has_model_ssim:(#{FILE_SET_MODELS.map { |model| "\"#{model}\"" }.join(' OR ')})"

      Morphosource::SolrService.new.get_docs(
        '*:*', fq: [grants, file_sets ? models : "-#{models}", "-id:#{collection_id}"], fl: 'id'
      ).map { |doc| doc['id'] }
    end
    private_class_method :granted_ids

    def self.parent_media_ids(collection_id, roles)
      file_set_ids = granted_ids(collection_id, roles, file_sets: true)
      return [] if file_set_ids.empty?

      parents = Morphosource::SolrService.new.get_docs(
        'has_model_ssim:Media', fq: ["{!terms f=file_set_ids_ssim}#{file_set_ids.join(',')}"], fl: 'id,file_set_ids_ssim'
      )
      orphans = file_set_ids - parents.flat_map { |doc| Array(doc['file_set_ids_ssim']) }
      if orphans.any?
        Rails.logger.warn("[RemoveCollectionAccessGrantsJob] FileSets with no parent Media keep #{collection_id} " \
                          "grants: #{orphans.join(', ')}")
      end

      parents.map { |doc| doc['id'] }
    end
    private_class_method :parent_media_ids

    def perform(collection_id: nil, work_id: nil, roles: ::Collection::DEFAULT_GROUP_ROLES)
      return false if collection_id.blank? || work_id.blank?

      groups = self.class.group_names(collection_id, roles)
      Array(work_id).each do |id|
        work = find_work(id)
        if work.is_a?(Valkyrie::Resource)
          remove_valkyrie_grants(work, groups)
          next
        end

        if (granted_groups(work) & groups).any?
          work.edit_groups -= groups
          work.download_groups -= groups
          work.read_groups -= groups
          work.discover_groups -= groups
          work.save!
        end
        InheritPermissionsJob.perform_later(work) if work.is_a? Media
      rescue ActiveFedora::ObjectNotFoundError, Valkyrie::Persistence::ObjectNotFoundError, Hyrax::ObjectNotFoundError, Ldp::Gone
        Rails.logger.warn("[RemoveCollectionAccessGrantsJob] #{id} could not be loaded; #{collection_id} grants left in place")
      end
    end

    private

    def find_work(id)
      # Migrated records can still have an outdated Fedora copy.
      Hyrax.query_service.postgres_service.find_by(id: Valkyrie::ID.new(id))
    rescue Valkyrie::Persistence::ObjectNotFoundError
      ActiveFedora::Base.find(id)
    end

    def granted_groups(work)
      work.edit_groups + work.download_groups + work.read_groups + work.discover_groups
    end

    def remove_valkyrie_grants(work, groups)
      manager = work.permission_manager
      return if (granted_groups(manager).to_a & groups).empty?

      manager.edit_groups = manager.edit_groups.to_a - groups
      manager.download_groups = manager.download_groups.to_a - groups
      manager.read_groups = manager.read_groups.to_a - groups
      manager.discover_groups = manager.discover_groups.to_a - groups
      manager.acl.save
    end
  end
end
