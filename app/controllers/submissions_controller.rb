require 'net/http'
require 'uri'
require 'json'

class SubmissionsController < ApplicationController
  # Adds Hyrax behaviors to the controller.
  include Hyrax::WorksControllerBehavior
  include MorphosourceHelper
  include Morphosource::PermissionsHelper
  include Morphosource::LinkedTeams::LinkedTeamsManagement
  include SubmissionsControllerAjaxBehavior
  include SubmissionsControllerBehavior

  load_and_authorize_resource except: [:search_po_ajax, :search_taxonomy_ajax, :validate_remote_file_ajax,
    :save_data, :organization_for_dataset, :organization_default_media_fields,
    :new_taxonomy_submit, :new_processing_event_submit]

  before_action :instantiate_work_forms

  class_attribute :device_organizations_search_builder_class
  self.device_organizations_search_builder_class = Morphosource::Catalog::Organizations::DeviceOrganizationsCatalogSearchBuilder

  class_attribute :object_organizations_search_builder_class
  self.object_organizations_search_builder_class = Morphosource::Catalog::Organizations::ObjectOrganizationsCatalogSearchBuilder

  # return all possible organization records for organization search
  configure_blacklight do |config|
    config.max_per_page = 1000000
  end

  # override the layout from WorksControllerBehavior
  def decide_layout
    layout = 'submission'
    File.join(theme, layout)
  end

  def new
    if Hyrax.config.enable_browse_everything && Hyrax.config.enable_browse_everything_google_drive
      # Header needed for Browse Everything to work with Google Drive
      response.headers['Cross-Origin-Opener-Policy'] = 'same-origin-allow-popups'
    end

    if params[:restart]
      clear_session_submission_settings
    end

    session[:submission] ||= {}
    form_data = session[:submission]['form_data'] ||= {}
    work_data = session[:submission]['work_data'] ||= {}

    @submission = Submission.new({
      form_data: form_data,
      work_data: work_data
    })

    get_organizations_and_devices

    if params[:collection]
      begin
        @collection = Collection.find(params[:collection])
        @submission.collection_id = @collection.id
        @submission.collection_name = @collection.title.first
      rescue
      end
    end
  end

  def search_po_ajax
    @po_type = submission_params[:biological_specimen_or_cultural_heritage_object]
    if @po_type == 'bso'
      @docs = search_biospec
      @remote_search = search_specimen_sources
      @local_matcher = Morphosource::SpecimenSources::LocalMatcher.new(@remote_search.hits, local_docs: @docs)
    elsif @po_type == 'cho'
      @docs = search_cho
    end
    respond_to do |format|
      format.js
    end
  end

  def search_taxonomy_ajax
    @submission = Submission.new()
    search_term = params[:q]
    gbif_taxa = Morphosource::GbifSearchService.call({ 'name' => search_term })
    ms_taxa = Qa::Authorities::FindTaxonomies.new().search_submission(search_term, self)

    gbif_ms_ids = gbif_taxa.map { |t| t[:ms] }
    ms_taxa = ms_taxa.reject { |t| gbif_ms_ids.include? t[:id] }

    render :json => gbif_taxa + ms_taxa
  end

  def validate_remote_file_ajax
    if !current_user.can_submit_remote_file?(params[:u], params[:o])
      status = "error"
      message = "The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed."
      http_code = ""
      resp_file_ext = ""
    else
      rf = MorphosourceHelper::RemoteFileInfo.new(params[:u])
      status = rf.status
      http_code = rf.http_code
      message = rf.message
      resp_file_ext = rf.file_ext
    end
    response_object = {
      status: status,
      http_code: http_code,
      message: message,
      resp_file_ext: resp_file_ext
    }
    render :json => response_object
  end

  # The organization whose datasets for a specimen record source include dataset_id, if exactly one does
  def organization_for_dataset
    source = Morphosource::SpecimenSources.for(params[:source]) if Morphosource::SpecimenSources.known?(params[:source])
    organizations = source && params[:dataset_id].present? ? Organization.where(source.org_dataset_property => params[:dataset_id]) : []
    organization = organizations.count == 1 ? organizations.first : nil

    if organization.present?
      status = 'OK'
      organization_found = true
      organization_id = organization.id
    else
      status = 'FAIL'
      organization_found = false
      organization_id = nil
    end

    response_object = {
      status: status,
      organization_found: organization_found,
      organization_id: organization_id
    }
    render :json => response_object
  end

  def organization_default_media_fields
    organization = find_ancestor_organization
    if organization.present?
      status = 'OK'
      default_fields = default_media_permissions(organization)
      message = 'Organization default permission settings retrieved'
      message << ', but no default fields present' if !default_fields.present?
      organization_alert_message = alert(organization)
      organization_title = organization.title
      organization_id = organization.id
      if organization.organization_collection?
        organization_model = 'OrganizationCollection'
        organization_team_id = nil
        organization_team_can_submit_remote_files = organization.can_submit_remote_files
        organization_data_manager = organization_id
        organization_data_manager_name = organization_title
        organization_media_ownership_transfer = organization.media_ownership_transfer
        organization_managers = organization.managers&.map(&:ms_id)
      else
        organization_model = 'Organization'
        organization_team_id = organization.team&.id
        organization_team_can_submit_remote_files = organization.team&.can_submit_remote_files
        organization_data_manager = organization.data_manager&.first
        organization_data_manager_name = User.find_by_user_key(organization_data_manager)&.name_or_email
      end
      organization_permissions_mode = organization.permissions_enforcement_mode&.first || 'Recommend'
    else
      status = 'FAIL'
      message = 'Organization does not exist'
      default_fields = {}
      organization_alert_message = ''
      organization_title = ''
      organization_id = nil
      organization_team_id = nil
      organization_team_can_submit_remote_files = nil
      organization_permissions_mode = nil
      organization_data_manager = nil
      organization_data_manager_name = nil
    end
    response_object = {
      status: status,
      message: message,
      default_fields: default_fields,
      organization_alert_message: organization_alert_message,
      organization_model: organization_model,
      organization_title: organization_title,
      organization_id: organization_id,
      organization_team_id: organization_team_id,
      organization_permissions_mode: organization_permissions_mode,
      organization_data_manager: organization_data_manager,
      organization_data_manager_name: organization_data_manager_name,
      org_team_can_submit_remote_files: organization_team_can_submit_remote_files,
      organization_managers: organization_managers,
      organization_media_ownership_transfer: organization_media_ownership_transfer
    }
    render :json => response_object
  end

  def save_data
    save_params_to_session
  end

  def create
    clear_session_submission_settings
    reinstantiate_submission

    @submission.taxonomy_params_array = []
    @submission.taxonomy_id_array = @submission.taxonomy_id_array.present? ? @submission.taxonomy_id_array.split(',') : []
    @submission.taxonomy_gbif_key_array = @submission.taxonomy_gbif_key_array.present? ? @submission.taxonomy_gbif_key_array.split(',') : []

    if @submission.remote_record_id.present? && Morphosource::SpecimenSources.known?(@submission.remote_record_source)
      record, selected_record = resolve_selected_remote_record
      if record.nil?
        # The record couldn't be fetched (e.g. a timeout), empty specimen created and user warned via flash message
        @remote_import_failed_source = Morphosource::SpecimenSources.for(@submission.remote_record_source)
      end

      # What taxonomy does this specimen have? Do they exist in MS2 or create them?
      linker = Morphosource::SpecimenSources::TaxonomyLinker.call(record&.taxonomy_param_sets)
      if linker.canonical_taxonomy_id.present?
        @submission.canonical_taxonomy_id = linker.canonical_taxonomy_id
      end
      linker.taxonomy_id_array.each do |taxonomy_id|
        @submission.taxonomy_id_array << taxonomy_id unless @submission.taxonomy_id_array.include?(taxonomy_id)
      end
      @submission.taxonomy_params_array.concat(linker.taxonomy_params_array)

      # Get specimen params from the remote record
      specimen_params = record&.specimen_params || {}
      # The selected record is the same occurrence, so keep its IDs when another source supplied the metadata
      if record && selected_record && record.source_key != selected_record.source_key
        selected_source = selected_record.source
        selected_id_fields = [selected_source.record_id_field, selected_source.dataset_id_field].map(&:to_s)
        specimen_params = specimen_params.merge(selected_record.specimen_params.slice(*selected_id_fields))
      end
      params[:biological_specimen] = ActionController::Parameters.new(specimen_params)
    else
      # Manual physical object creation, may need to do extra steps
      if @submission.will_create_taxonomy
        @submission.taxonomy_params_array << params[:taxonomy_resource]
      end

      @submission.taxonomy_gbif_key_array.each do |gbif_key| # this may be empty
        gbif = Morphosource::TaxonomySearchService.call({ gbif_key: gbif_key.to_s })
        if gbif.present?
          @submission.taxonomy_id_array << gbif.first.id unless @submission.taxonomy_id_array.include?(gbif.first.id)
        else
          @submission.taxonomy_params_array << ActionController::Parameters.new(
            Morphosource::GbifSearchService.taxonomy_params_from_gbif(gbif_key))
        end
      end

    end

    # Is the media associated with an existing parent? If so, find organization ID
    # TODO refactor this, possibly put in JS defaultMediaFields code??
    if (
      @submission.parent_media_list.present? &&
      Media.exists?(@submission.parent_media_list&.split(',')&.first) &&
      !@submission.organization_id.present?
    )
      parent_media = Media.find(@submission.parent_media_list&.split(',')&.first)
      @submission.organization_id = parent_media&.organizations&.first&.id
    end

    works.each do |work|
      if work == 'taxonomy_resource' && @submission.taxonomy_params_array.present?
        @submission.taxonomy_params_array.each do |taxon_params|
          new_taxon_id = prepare_and_create_work('taxonomy_resource', { 'taxonomy_resource' => taxon_params })[0]
          @submission.taxonomy_id_array << new_taxon_id
          @submission.canonical_taxonomy_id = new_taxon_id if taxon_params[:canonical]
        end
      else
        #puts("Creating #{work} if necessary")
        create_work_if_needed(work, params)
      end
    end
    reindex_catalog_works
    log_remote_import_failure

    redirect_to main_app.hyrax_media_path(@submission.media_id, locale: 'en'), notice: flash_message, alert: alert_message if @submission.media_id
  end

  def flash_message
    "New media has been added. "
  end

  def alert_message
    alerts = []
    alerts << I18n.t("morphosource.media.alert.browse_everything") if ( params[:selected_files].present? && params[:uploaded_files].present? )
    if @remote_import_failed_source
      alerts << I18n.t('morphosource.submission.remote_import_failed', source: @remote_import_failed_source.label)
    end
    alerts.join(' ').presence
  end

  def new_taxonomy_create(params)
    # this method is expected to be called from the backend
    begin
      prepare_and_create_work('taxonomy_resource', { 'taxonomy_resource' => params[:taxonomy_resource] })[0]
    rescue
      nil
    end
  end

  private

  def works
    ['taxonomy_resource', 'biological_specimen', 'cultural_heritage_object', 'imaging_event_resource', 'processing_event', 'media']
  end

  def create_work_if_needed(work, params)
    if !@submission.public_send(to_id(work)).present? && params[work]
      #puts("Creating #{work}")
      new_work_id, new_work = prepare_and_create_work(work, params)
      @submission.public_send(to_id(work) + '=', new_work_id)
      create_attachment_if_needed(work, new_work_id, new_work) if ['imaging_event_resource', 'processing_event', 'media'].include?(work)

      if work == 'media'
        create_custom_thumbnail(new_work) if params[:media][:custom_thumbnail].present?
        set_new_fund_code if @submission.fund_code.present?
        create_organization_transfer_request(new_work) if (organization_media_transfer == :immediate)
      end
    end
  end

  def prepare_and_create_work(work, params)
    model_params = create_model_params(work, params)
    attributes_for_actor = create_attributes_for_actor(to_model(work), model_params)
    create_work(to_model(work), attributes_for_actor)
  end

  def create_model_params(work, params)
    # Valkyrie or AF?
    if work.include?('_resource')
      # WorkCreateService handles for Valkyrie what form.model_attributes(params) handled for AF.
      # Convert ActionController::Parameters to a plain hash so Reform's validate() doesn't choke.
      work_params = params[work]
      work_params = work_params.to_unsafe_h if work_params.respond_to?(:to_unsafe_h)
      finalize_model_params(work, work_params)
    else
      # TODO: Remove AF branch when all ImagingEvents have been migrated to ImagingEventResource
      # AF
      model_params = to_form(work).model_attributes(params[work])
      if work == 'media'
        addl_params = { uploaded_files: params[:uploaded_files] }
        addl_params[:selected_files] = params[:selected_files] if params[:selected_files].present?
        addl_params[:collection_id] = params[:collection_id] if params[:collection_id].present?
        addl_params[:organization_transfer_on_publish] = true if ( organization_media_transfer == :publication )
        finalize_model_params(work, model_params, addl_params)
      elsif work == 'imaging_event'
        addl_params = { device_id: [@submission.device_id] }
        finalize_model_params(work, model_params, addl_params)
      elsif work == 'biological_specimen' || work == 'cultural_heritage_object'
        organization_id = @submission.organization_id.present? ? @submission.organization_id : Hyrax.config.null_organization_id
        addl_params = { organization_id: [organization_id] }
        finalize_model_params(work, model_params, addl_params)
      else
        finalize_model_params(work, model_params)
      end
    end
  end

  def finalize_model_params(work, model_params, addl_params={})
    case work
    when 'biological_specimen'
      model_params.merge!(addl_params)
      if @submission.taxonomy_id_array.present?
        model_params.merge!(taxonomy_id: Array(@submission.taxonomy_id_array))
      end
      if @submission.canonical_taxonomy_id.present?
        model_params.merge!(canonical_taxonomy: [@submission.canonical_taxonomy_id])
      end
      @biospec_create_params = model_params

    when 'cultural_heritage_object'
      model_params.merge!(addl_params)
      @cho_create_params = model_params

    when 'device'
      if @submission.device_organization_id == 'submission_organization'
        @submission.device_organization_id = @submission.organization_id
      end
      if @submission.device_organization_id.present?
        model_params = assign_model_params_parents(
          model_params,
          [@submission.device_organization_id]
        )
      end
      @device_create_params = model_params

    # TODO: Remove 'imaging_event' case when all ImagingEvents have been migrated to ImagingEventResource
    when 'imaging_event'

      if @submission.biological_specimen_or_cultural_heritage_object == 'bso'
        if !@submission.biological_specimen_id.present?
          raise StandardError.new "Debug no biological specimen id #{@submission.biological_specimen_id}"
        end
        addl_params.merge!({ physical_object_id: [@submission.biological_specimen_id] })
      elsif @submission.biological_specimen_or_cultural_heritage_object == 'cho'
        if !@submission.cultural_heritage_object_id.present?
          raise StandardError.new "Debug no cho id #{@submission.cultural_heritage_object_id}"
        end
        addl_params.merge!({ physical_object_id: [@submission.cultural_heritage_object_id] })
      end
      if !@submission.device_id.present?
          raise StandardError.new "Debug no device id #{@submission.device_id}"
      end
      model_params.merge!(addl_params)
      @imaging_event_create_params = model_params

    when 'imaging_event_resource'
      if @submission.biological_specimen_or_cultural_heritage_object == 'bso'
        if !@submission.biological_specimen_id.present?
          raise StandardError.new "Debug no biological specimen id #{@submission.biological_specimen_id}"
        end
        model_params.merge!(physical_object_id: [@submission.biological_specimen_id])
      elsif @submission.biological_specimen_or_cultural_heritage_object == 'cho'
        if !@submission.cultural_heritage_object_id.present?
          raise StandardError.new "Debug no cho id #{@submission.cultural_heritage_object_id}"
        end
        model_params.merge!(physical_object_id: [@submission.cultural_heritage_object_id])
      end
      if !@submission.device_id.present?
        raise StandardError.new "Debug no device id #{@submission.device_id}"
      end
      model_params.merge!(device_id: [@submission.device_id])
      @imaging_event_create_params = model_params

    when 'processing_event'
      if @submission.parent_media_not_in_ms.presence
        # absentee parent: may be an AF ImagingEvent or a Valkyrie ImagingEventResource
        imaging_event_id = @submission.imaging_event_id
        # TODO: Remove valkyrie_imaging_event? guard (always use imaging_event_id path) when all ImagingEvents have been migrated to ImagingEventResource
        if valkyrie_imaging_event?(imaging_event_id)
          model_params.merge!(imaging_event_id: imaging_event_id)
        else
          model_params = assign_model_params_parents(model_params, [imaging_event_id])
        end
      else
        parents = @submission.parent_media_list&.split(',')
        # in some cases, parents are provided through another route (ajax manually adds to params)
        if parents.present?
          model_params = assign_model_params_parents(model_params, parents)
        end
      end
      @processing_event_create_params = model_params
    when 'media'
      if @submission.raw_or_derived_media == 'raw'
        parent = @submission.imaging_event_id
      elsif @submission.raw_or_derived_media == 'derived'
        parent = @submission.processing_event_id
      end
      if addl_params[:collection_id].present?
        model_params = assign_model_params_collection(model_params, addl_params[:collection_id])
      end
      model_params = assign_model_params_parents(model_params, parent)
      if addl_params[:uploaded_files].present?
        model_params.merge!({ uploaded_files: addl_params[:uploaded_files] })
      end
      if addl_params[:selected_files].present?
        model_params.merge!({ selected_files: addl_params[:selected_files] })
      end
      if addl_params[:organization_transfer_on_publish].present?
        model_params.merge!({ organization_transfer_on_publish: addl_params[:organization_transfer_on_publish] })
      end
      @media_create_params = model_params

    # the below cases are only required for temp show page instance object creation
    when 'organization'
      @organization_create_params = model_params
    when 'taxonomy_resource'
      @taxonomy_create_params = model_params
    when 'device_organization'
      @device_organization_create_params = model_params
    end
  end

  def assign_model_params_parents(model_params, parents)
    parents = Array(parents)
    parent_attributes = {}
    i = 0
    raise StandardError.new "Debug empty parent error" if parents.empty?
    parents.each do |parent|
      raise StandardError.new "Debug parent error with #{parent}" if !parent.present?
      parent_attributes.merge!({ i.to_s => { "id" => parent, "_destroy" => "false" } })
      i += 1
    end
    model_params.merge!('work_parents_attributes' => parent_attributes)
  end

  def assign_model_params_collection(model_params, collection_id)
    raise StandardError.new "Debug collection error" if !collection_id.present?

    new_params = {
      "member_of_collection_ids" => ""
    }

    if model_params.key? "member_of_collections_attributes"
      coll_attrs = {}
      i = 0
      model_params["member_of_collections_attributes"].each do |key, attrs|
        return model_params if attrs["id"] == collection_id # Check for duplicates

        coll_attrs.merge!( { i.to_s => { "id" => attrs["id"], "_destroy" => "false" } } )
        i += 1
      end
      coll_attrs.merge!( { i.to_s => { "id" => collection_id, "_destroy" => "false" } } )

      new_params["member_of_collections_attributes"] = coll_attrs
    else
      new_params["member_of_collections_attributes"] = { "0" => { "id" => collection_id, "_destroy" => "false" } }
    end

    model_params.merge!(new_params)
  end

  def create_attachment_if_needed(work, id, new_work_object)
    fields = attachment_fields[work]
    fields.each do |field|
      if field == 'agreement' && params[:media][:agreement_uri].present?
        # skip since agreement url exists
      else
        formats = (field == 'ie_reference' ? Morphosource.reference_attachment_formats : Morphosource.attachment_formats)
        if params[field].present? && formats.include?(File.extname(params[field].original_filename))
          case field
          when 'pe_description', 'ie_description'
            new_work_object.description_attachment = params[field]
          when 'ie_reference'
            new_work_object.reference_attachment = params[field]
          else
            Morphosource::AttachmentService.create(id, field, params[field], formats)
          end
          params.delete(field)
        elsif field == 'agreement' && submission_params[:organization_for_attachment].present?
          # copy agreement attachment from organization
          organization_for_attachment = (
            Organization.find_by(id: submission_params[:organization_for_attachment]) ||
            OrganizationCollection.find_by(id: submission_params[:organization_for_attachment])
          )
          CopyOrganizationAgreementAttachmentJob.perform_later(
            new_work_object.id,
            organization_for_attachment.id
          )
        end
      end
    end
  end

  def attachment_fields
    {
      'imaging_event_resource' => ['ie_description', 'ie_reference'],
      'processing_event' => ['pe_description'],
      'media' => ['agreement']
    }
  end

  ### Media additional work creation methods

  def create_custom_thumbnail(work)
    if (
      params[:media][:custom_thumbnail].present? &&
      params[:media][:custom_thumbnail].is_a?(ActionDispatch::Http::UploadedFile)
    )
      hyrax_uploaded_file = Hyrax::UploadedFile.create!(
        file: params[:media][:custom_thumbnail],
        user: current_user
      )
      AddCustomThumbnailJob.perform_later(work.id, hyrax_uploaded_file)
    end
  end

  def set_new_fund_code
    return nil if !FundCode.exists?(@submission.fund_code) || !@submission.media_id.present?
    FundCodeMediaAssociation.new(
      fund_code: FundCode.find(@submission.fund_code),
      media: @submission.media_id,
      active: true
    ).save!
  end

  def create_organization_transfer_request(work)
    TransferToOrganizationJob.perform_later(work.id)
  end

  # TODO: Remove this method when all ImagingEvents have been migrated to ImagingEventResource
  # Returns true if the given ID belongs to a Valkyrie ImagingEventResource
  # (Postgres-backed), as opposed to an AF ImagingEvent (Fedora-backed).
  def valkyrie_imaging_event?(id)
    return false unless id.present?
    Hyrax.query_service.find_by(id: Valkyrie::ID.new(id)).is_a?(ImagingEventResource)
  rescue Valkyrie::Persistence::ObjectNotFoundError
    false
  end

  # Utility functions

  def to_id(work)
    if work.include?('_resource')
      work.gsub('_resource', '') + '_id'
    else
      work + '_id'
    end

  end

  def to_form(work)
    work = ( work == 'device_organization' ? 'organization' : work )
    ('Hyrax::' + work.camelize + 'Form').constantize
  end

  def to_model(work)
    work = ( work == 'device_organization' ? 'organization' : work )
    work.camelize.constantize
  end

  def clear_session_submission_settings
    session[:submission] = {}
  end

  def create_attributes_for_actor(model, form_params)
    attributes_for_actor = form_params
    if model == Media
      attributes_for_actor = set_visibilities(attributes_for_actor)
      attributes_for_actor = set_files(attributes_for_actor)
    else
      attributes_for_actor.merge!({ visibility: Hydra::AccessControls::AccessRight::VISIBILITY_TEXT_VALUE_PUBLIC })
    end
    attributes_for_actor
  end

  def set_visibilities(attributes_for_actor)
    selected = attributes_for_actor["visibility"]
    public = Hydra::AccessControls::AccessRight::VISIBILITY_TEXT_VALUE_PUBLIC
    private = Hydra::AccessControls::AccessRight::VISIBILITY_TEXT_VALUE_PRIVATE
    embargo = Hydra::AccessControls::AccessRight::VISIBILITY_TEXT_VALUE_EMBARGO
    lease = Hydra::AccessControls::AccessRight::VISIBILITY_TEXT_VALUE_LEASE

    visibilities = {
      public =>
        { "work_visibility" => public,
          "file_visibility" => "",
          "file_accessibility" => "open"},
      "restricted_download" =>
        { "work_visibility" => public,
          "file_visibility" => "",
          "file_accessibility" => "restricted_download"},
      "preview" =>
        { "work_visibility" => public,
          "file_visibility" => "",
          "file_accessibility" => "preview_only"},
      "hidden" =>
        { "work_visibility" => public,
          "file_visibility" => "restricted",
          "file_accessibility" => "hidden"},
      private =>
        { "work_visibility" => private,
          "file_visibility" => "",
          "file_accessibility" => "private"},
      embargo =>
        { "work_visibility" => embargo,
          "file_visibility" => "",
          "file_accessibility" => ""},
      lease =>
        { "work_visibility" => lease,
          "file_visibility" => "",
          "file_accessibility" => ""} }

    attributes_for_actor["visibility"] = visibilities[selected]["work_visibility"]
    attributes_for_actor["fileset_visibility"] = [visibilities[selected]["file_visibility"]]
    attributes_for_actor["fileset_accessibility"] = [visibilities[selected]["file_accessibility"]]

    return attributes_for_actor
  end

  def set_files(attributes_for_actor)
    # https://github.com/samvera/hyrax/blob/v2.9.0/app/controllers/concerns/hyrax/works_controller_behavior.rb

    # If they selected a BrowseEverything file, but then clicked the
    # remove button, it will still show up in `selected_files`, but
    # it will no longer be in uploaded_files. By checking the
    # intersection, we get the files they added via BrowseEverything
    # that they have not removed from the upload widget.
    uploaded_files = attributes_for_actor.delete(:uploaded_files) || []
    selected_files = attributes_for_actor.delete(:selected_files)&.values || []
    browse_everything_urls = uploaded_files & selected_files.map { |f| f[:url] }

    # we need the hash of files with url and file_name
    browse_everything_files = selected_files.select { |v| uploaded_files.include?(v[:url]) }
    attributes_for_actor[:remote_files] = browse_everything_files

    # Strip out any BrowseEverthing files from the regular uploads.
    attributes_for_actor[:uploaded_files] = uploaded_files - browse_everything_urls

    return attributes_for_actor
  end

  def create_work(model, attributes_for_actor)
    if model < ActiveFedora::Base
      # Create AF work
      curation_concern = model.new
      env = Hyrax::Actors::Environment.new(curation_concern, current_ability, attributes_for_actor)
      Hyrax::CurationConcern.actor.create(env)
      return curation_concern.id, curation_concern
    else
      # Create Valkyrie work
      valkyrie_attribute_key = model.to_s.underscore.to_sym
      valkyrie_work = Morphosource::Action::CreateWorkService.new(
        model: model,
        params: { valkyrie_attribute_key => attributes_for_actor },
        user: current_user,
        work_attributes_key: valkyrie_attribute_key
      ).call.value!
      return valkyrie_work.id.to_s, valkyrie_work
    end
  end

  def instantiate_work_forms
    @biological_specimen_form = Hyrax::WorkFormService.build(BiologicalSpecimen.new, current_ability, self)
    @cho_form = Hyrax::WorkFormService.build(CulturalHeritageObject.new, current_ability, self)
    @imaging_event_form = Hyrax::WorkFormService.build(ImagingEvent.new, current_ability, self)
    @device_form = Hyrax::WorkFormService.build(Device.new, current_ability, self)
    @imaging_event_resource_form = Hyrax::FormFactory.new.build(ImagingEventResource.new, current_ability, self)
    @processing_event_form = Hyrax::WorkFormService.build(ProcessingEvent.new, current_ability, self)
    @organization_form = Hyrax::WorkFormService.build(Organization.new, current_ability, self)
    @media_form = Hyrax::WorkFormService.build(Media.new, current_ability, self)
    @taxonomy_form = Hyrax::FormFactory.new.build(TaxonomyResource.new, current_ability, self)
  end

  def save_params_to_session
    session[:submission].deep_merge!(submission_params) if params[:submission]
  end

  def reinstantiate_submission
    save_params_to_session
    @submission = Submission.new(session[:submission])
  end

  def search_biospec
    Morphosource::PhysicalObjectsSearchService.call(BiologicalSpecimen, physical_object_search_terms('bso'))
  end

  def search_cho
    Morphosource::PhysicalObjectsSearchService.call(CulturalHeritageObject, physical_object_search_terms('cho'))
  end

  # Searches the configured specimen record sources (GBIF, iDigBio, ...) in priority order
  def search_specimen_sources
    Morphosource::SpecimenSources::Resolver.new.search(physical_object_search_terms('bso'))
  end

  # The record selected from the search, and the record to import: a higher-priority source's record for the
  # same occurrence ID when there is one in the specimen's organization, otherwise the selected record.
  # @return [Array(Record, Record)] [record to import, selected record]; either may be nil if a lookup failed
  def resolve_selected_remote_record
    resolver = Morphosource::SpecimenSources::Resolver.new(organization_id: @submission.organization_id)
    selected_record = resolver.find_by_id(@submission.remote_record_source, @submission.remote_record_id)
    return [selected_record, selected_record] unless selected_record&.occurrence_id.present?

    # The search already lists each occurrence under its highest-priority source, so only a selection
    # from a lower-priority source (e.g. one outside the organization's datasets) needs resolving again
    source_keys = resolver.sources.map(&:key)
    selected_rank = source_keys.index(selected_record.source_key) || source_keys.length
    return [selected_record, selected_record] if selected_rank.zero?

    result = resolver.find_by_occurrence_id(selected_record.occurrence_id)
    [result.found? ? result.record : selected_record, selected_record]
  end

  # So a specimen created without its selected remote record's details can be found and fixed
  def log_remote_import_failure
    return unless @remote_import_failed_source

    Rails.logger.error "SubmissionsController#create: #{@remote_import_failed_source.label} record " \
                       "#{@submission.remote_record_id} couldn't be retrieved, so specimen " \
                       "#{@submission.biological_specimen_id} was created without its details"
  end

  # The non-blank search form fields for a physical object type, without their prefix,
  # e.g. { 'occurrence_id' => 'MCZ:Mamm:44851' } from biospec_search_occurrence_id
  def physical_object_search_terms(po_type)
    prefix = "#{PhysicalObjectSearchHelper::PHYSICAL_OBJECT_SEARCH_FORMS.fetch(po_type)[:prefix]}_"
    submission_params
      .select { |k, v| k.start_with?(prefix) && v.present? }
      .to_h
      .transform_keys { |k| k.delete_prefix(prefix) }
  end

  def store_submission
    session[:submission] = { biospec_id: @submission.biospec_id,
                              cho_id: @submission.cho_id,
                              biospec_or_cho: @submission.biospec_or_cho,
                              device_id: @submission.device_id,
                              organization_id: @submission.organization_id,
                              device_organization_id: @submission.device_organization_id,
                              raw_or_derived_media: @submission.raw_or_derived_media,
                              parent_media_how_to_proceed: @submission.parent_media_how_to_proceed,
                              parent_media_list: @submission.parent_media_list,
                              taxonomy_id: @submission.taxonomy_id,
                              canonical_taxonomy_id: @submission.canonical_taxonomy_id,
                              cho_search_collection_code: @submission.cho_search_collection_code,
                              saved_step: @submission.saved_step
      }
    if @submission.saved_step.present?
      cookies.permanent[:saved_step] = @submission.saved_step
    end
  end

  def coerce_strings_to_booleans(params)
    params.transform_values {|p| (p == 'true' || p == 'false') ? ActiveModel::Type::Boolean.new.cast(p) : p  }
  end

  def submission_params
    coerce_strings_to_booleans(
      params
        .fetch(:submission, {})
        .permit(
                { :form_data => {} },
                { :work_data => {} },
                :saved_step,
                :submission_media_type,
                :submission_modality,
                :raw_or_derived_media,
                :parent_media_list,
                :parent_media_not_in_ms,
                :biological_specimen_or_cultural_heritage_object,
                :po_saved_view,
                :biological_specimen_id,
                :remote_record_source,
                :remote_record_id,
                :will_create_biological_specimen,
                :cultural_heritage_object_id,
                :will_create_cultural_heritage_object,
                :organization_id,
                :no_organization,
                :will_create_organization,
                :taxonomy_id,
                :canonical_taxonomy_id,
                :taxonomy_id_array,
                :taxonomy_gbif_key_array,
                :will_create_taxonomy,
                :device_id,
                :will_create_device,
                :device_organization_id,
                :device_no_organization,
                :will_create_device_organization,
                :imaging_event_id,
                :processing_event_id,
                :media_id,
                :collection_id,
                :is_start_over,
                :parent_media_search,
                :biospec_search_catalog_number,
                :biospec_search_collection_code,
                :biospec_search_institution_code,
                :biospec_search_occurrence_id,
                :biospec_search_taxonomy_genus,
                :biospec_search_taxonomy_species,
                :cultural_heritage_object_search_catalog_number,
                :cultural_heritage_object_search_collection_code,
                :cultural_heritage_object_search_institution_code,
                :cultural_heritage_object_search_occurrence_id,
                :cultural_heritage_object_search_short_title,
                :taxonomy_search,
                :organization_search,
                :taxonomy_params_array,
                :organization_for_attachment,
                :fund_code,
                :remote_files
        )
    )
  end

  def find_ancestor_organization
    parent_list = params[:parent_media_list]
    organization_id = params[:organization_id]
    biological_specimen_id = params[:biological_specimen_id]
    cultural_heritage_object_id = params[:cultural_heritage_object_id]

    organization = nil

    if parent_list.present?
      parent = Media.find(parent_list)
      if parent.organizations.present?
        organization = parent.organizations.first
      end
    elsif organization_id.present? && organization_id != 'new'
      organization = find_organization
    elsif biological_specimen_id.present? && biological_specimen_id != 'new'
      specimen = BiologicalSpecimen.find(biological_specimen_id)
      if specimen.organizations.present?
        organization = specimen.organizations.first
      end
    elsif cultural_heritage_object_id.present? && cultural_heritage_object_id != 'new'
      cho = CulturalHeritageObject.find(cultural_heritage_object_id)
      if cho.organizations.present?
        organization = cho.organizations.first
      end
    end
  end

  def default_media_permissions(organization)
    fields = organization.enforced_permissions_fields

    fields.merge!(
      download_reviewer: format_reviewers_select2(organization.download_reviewer)
    ) if organization.download_reviewer.present?

    fields
  end

  def format_reviewers_select2(reviewers)
    reviewers.map do |ms_id|
      if (u = User.where(ms_id: ms_id)&.first).present?
        { id: u.id, user_key: u.user_key, text: u.email.present? ? u.email : '' }
      end
    end.compact
  end

  # reindex works that have catalog facets depending on metadata from associated work types after all works have been linked with each other.
  def reindex_catalog_works
    return if @submission.media_id.blank?

    catalog_works.each do |work|
      work.update_index if work.present?
    end
  end

  # works that have their own catalog controller
  def catalog_works
    media = [Media.find(@submission.media_id)]
    organizations = media.first.organizations
    objects = media.first.physical_objects
    related_media = media.first.related_media
    media + organizations + objects + related_media
  end

  def device_organizations_search_builder
    @device_organizations_search_builder ||=
      self.device_organizations_search_builder_class.new(self).rows(999999)
  end

  def object_organizations_search_builder
    @object_organizations_search_builder ||=
      self.object_organizations_search_builder_class.new(self).rows(999999)
  end
end
