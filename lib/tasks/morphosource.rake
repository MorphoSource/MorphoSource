require 'rails/tasks'
require 'morphosource'
require 'ms1to2'
require 'importer'

namespace :morphosource do
  desc 'Runs rake task db:schema:load if no tables exist'
  task db_schema_load_if_needed: :environment do
    if !ActiveRecord::Base.connection.data_sources.present?
      Rake::Task['db:schema:load'].invoke
    end
  end

  desc 'Runs db:create, morphosource:db_schema_load_if_needed, db:migrate'
  task db_setup_idempotent: :environment do
    Rake::Task['db:create'].invoke
    Rake::Task['morphosource:db_schema_load_if_needed'].invoke
    Rake::Task['db:migrate'].invoke
  end

  desc 'MorphoSource Setup'
  task :setup  => :environment do
    Rails.logger.info('Create default admin set')
    Rake::Task["hyrax:default_admin_set:create"].invoke

    Rails.logger.info('Create team and project collection types')
    Rake::Task['morphosource:create_collection_types'].invoke

    Rails.logger.info('Create admin role')
    Rake::Task['morphosource:create_admin_role'].invoke

    Rails.logger.info('Create globus file submitter role')
    Rake::Task['morphosource:create_globus_file_submitter_role'].invoke

    Rails.logger.info('Create remote file submitter role')
    Rake::Task['morphosource:create_remote_file_submitter_role'].invoke

    Rails.logger.info('Create batch submission contributor role')
    Rake::Task['morphosource:create_batch_submission_contributor_role'].invoke

    Rails.logger.info('Create contributor role')
    Rake::Task['morphosource:create_contributor_role'].invoke

    Rails.logger.info('Create charge api role')
    Rake::Task['morphosource:create_charge_api_role'].invoke
  end

  desc 'MorphoSource Docker Setup'
  task :docker_setup => :environment do
    Rails.logger.info('Setup DB')

    Rails.logger.info('db:create')
    Rake::Task['db:create'].invoke

    Rails.logger.info('morphosource:db_schema_load_if_needed')
    Rake::Task['morphosource:db_schema_load_if_needed'].invoke

    Rails.logger.info('db:migrate')
    Rake::Task['db:migrate'].invoke

    Rails.logger.info('Clear cache')
    Rake::Task['tmp:cache:clear'].invoke

    Rails.logger.info('Load workflow')
    Rake::Task['hyrax:workflow:load'].invoke

    Rails.logger.info('Setup MorphoSource app')
    Rake::Task['morphosource:setup'].invoke

    Rails.logger.info('Create initial users')
    Rake::Task['morphosource:create_production_users'].invoke

    Rails.logger.info('Initiate dev caching')
    Rake::Task['morphosource:dev_cache_on'].invoke

    Rails.logger.info('Create null organization')
    Rake::Task['morphosource:create_null_organization'].invoke
  end

  desc 'MorphoSource Docker Test Suite Setup'
  task :docker_test_setup => :environment do
    Rails.logger.info('Setup DB')
    Rake::Task['db:create'].invoke
    Rake::Task['morphosource:db_schema_load_if_needed'].invoke
    Rake::Task['db:migrate'].invoke
    Rails.logger.info('Load workflow')
    Rake::Task['hyrax:workflow:load'].invoke
    Rails.logger.info('Create collection types')
    Rake::Task['morphosource:create_collection_types'].invoke
  end

  # Runs rails command dev:cache to turn on caching only if it is off
  task dev_cache_on: :environment do
    system('bundle exec rails dev:cache') if !Rails.root.join('tmp', 'caching-dev.txt').exist?
  end

  # Loosely adapted from https://github.com/curationexperts/nurax/blob/master/lib/tasks/nurax.rake
  # Hyrax's CharacterizeJob performs file characterization and then queues up CreativeDerivativesJob.
  desc 'Loop over all FileSets, (re-)characterize the files, and (re-)generate derivatives'
  task :characterize_and_generate_derivatives => :environment do
    FileSet.find_each do |fs|
      if fs.original_file.nil?
        Rails.logger.warn("No :original_file relation returned for FileSet (#{fs.id})" )
        next
      end
      wrapper = JobIoWrapper.find_by(file_set_id: fs.id)
      path_hint = wrapper.uploaded_file ? wrapper.uploaded_file.uploader.path : wrapper.path
      Rails.logger.debug("(Re-)characterizing files and (re-)generating derivatives for FileSet #{fs.id} in the background")
      CharacterizeJob.perform_later(fs, fs.original_file.id, path_hint)
    end
  end

  desc 'Re-characterize and generate derivatives for all FileSets without derivatives'
  task :characterize_and_generate_derivatives_if_missing => :environment do
    FileSet.find_each do |fs|
      next if !fs.original_file.presence
      m = fs.parents&.first
      media_type = m&.media_type&.first
      derivatives = Morphosource::DerivativePath.derivatives_for_reference(fs)
      if derivatives.length == 0
        Rails.logger.warn("FileSet ID #{fs.id} (Media work ID #{m&.id.to_s}, media type #{media_type.to_s}) with mime type #{fs.mime_type} has no derivatives, re-characterizing and generating derivatives")
        wrapper = JobIoWrapper.find_by(file_set_id: fs.id)
        path_hint = wrapper.uploaded_file ? wrapper.uploaded_file.uploader.path : wrapper.path
        CharacterizeJob.perform_later(fs, fs.original_file.id, path_hint)
      end
    end
  end

  # Loosely adapted from https://github.com/curationexperts/nurax/blob/master/lib/tasks/nurax.rake
  # Performs CreateDerivativesJob independently of CharacterizeJob.
  desc 'Loop over all FileSets and (re-)generate derivatives'
  task :generate_derivatives => :environment do
    FileSet.find_each do |fs|
      if fs.original_file.nil?
        Rails.logger.warn("No :original_file relation returned for FileSet (#{fs.id})" )
        next
      end
      wrapper = JobIoWrapper.find_by(file_set_id: fs.id)
      path_hint = wrapper.uploaded_file ? wrapper.uploaded_file.uploader.path : wrapper.path
      Rails.logger.debug("(Re-)generating derivatives for FileSet #{fs.id} in the background")
      CreateDerivativesJob.perform_later(fs, fs.original_file.id, path_hint)
    end
  end

  desc "switch logger to stdout"
  task :to_stdout => [:environment] do
    Rails.logger = Logger.new(STDOUT)
  end

  desc 'Loop over all FileSets and determine how many are missing derivatives'
  task :check_derivatives => :environment do
    Rails.logger.info("#{Media.count} Media works deposited, #{FileSet.count} FileSets deposited")

    n = 0
    FileSet.find_each do |fs|
      next if !fs.original_file.presence
      m = fs.parents&.first
      media_type = m&.media_type&.first
      derivatives = Morphosource::DerivativePath.derivatives_for_reference(fs)
      if derivatives.length == 0
        Rails.logger.warn("FileSet ID #{fs.id} (Media work ID #{m&.id.to_s}, media type #{media_type.to_s}) with mime type #{fs.mime_type} has no derivatives")
        n += 1
      end
    end
    Rails.logger.warn("#{n} FileSets lack derivatives")
  end

  desc 'Loop over media and check how many lack FileSets or have FileSets without original_file'
  task :check_file_ingests => :environment do
    Rails.logger.info("#{Media.count} Media works deposited, #{FileSet.count} FileSets deposited")

    n = 0
    Media.find_each do |m|
      media_type = m&.media_type&.first
      if !m.file_sets.presence
        Rails.logger.warn("Media work ID #{m&.id.to_s} (media type #{media_type.to_s}) has no FileSets")
        n += 1
      else
        fs_error = false

        m.file_sets.each do |fs|
          if !fs.original_file.presence
            Rails.logger.warn("Media work ID #{m&.id.to_s} (media type #{media_type.to_s}) has FileSet (ID: #{fs.id}), but FileSet lacks original_file")
            fs_error = true
          end
        end

        n += 1 if fs_error
      end
    end

    Rails.logger.warn("#{n} Media works lack FileSets or have FileSets missing original_file")
  end

  desc 'Mass ingest data'
  task :mass_ingest, [:admin_email, :update, :update_only_if_no_file] => :environment do |task, args|
    u = User.find_by(email: args[:admin_email])
    if args[:update].present? && args[:update].to_i == true
      update = true
    else
      update = false
    end
    if args[:update_only_if_no_file].present? && args[:update_only_if_no_file].to_i == true
      update_only_if_no_file = true
    else
      update_only_if_no_file = false
    end
    MassIngestJob.perform_later({
      csv_path: File.expand_path("tmp/ingest/"),
      admin_email: u,
      update: update,
      update_only_if_no_file: update_only_if_no_file
    })
  end

  desc 'Mass ingest data not in a job context'
  task :mass_ingest_no_job, [:admin_email, :update, :update_only_if_no_file]  => :environment do |task, args|
    u = User.find_by(email: args[:admin_email])
    if args[:update].present? && args[:update].to_i == 1
      update = true
    else
      update = false
    end
    if args[:update_only_if_no_file].present? && args[:update_only_if_no_file].to_i == 1
      update_only_if_no_file = true
    else
      update_only_if_no_file = false
    end
    Ms1to2::Importer.new(File.expand_path("tmp/ingest/"), u, update, update_only_if_no_file).call
  end

  desc 'Mass ingest work relationships'
  task :mass_ingest_relationships, [:input_csv] => :environment do |task, args|
    input_csv = args[:input_csv]
    Ms1to2::ImportWorkRelationships.new(input_csv).call
  end

  desc 'Mass ingest collection membership'
  task :mass_ingest_collection_membership, [:input_csv] => :environment do |task, args|
    input_csv = args[:input_csv]
    Ms1to2::ImportCollectionMembers.new(input_csv).call
  end

  desc 'Mass media metadata update'
  task :mass_update_all_media_metadata, [:input_csv] => :environment do |task, args|
    input_csv = args[:input_csv]
    Ms1to2::UpdateAllMediaMetadata.new(input_csv).call
  end

  desc 'Update blank organization institution and collection codes'
  task :fix_organization_blanks => :environment do
    Organization.all.each do |o|
      changed = false
      if o.institution_code.include?('blank')
        o.institution_code = o.institution_code.map { |x| x == 'blank' ? '' : x }
        changed = true
      end
      if o.collection_code.include?('blank')
        o.collection_code = o.collection_code.map { |x| x == 'blank' ? '' : x }
        changed = true
      end
      o.save! if changed
    end
  end

  desc 'Set up MS email user'
  task :create_email_sender_user => :environment do
    if Hyrax.config.contact_email.present? && !User.find_by(email: Hyrax.config.contact_email)
      u = User.new(email: Hyrax.config.contact_email, password: Morphosource.ms_init_pw)
      u.skip_confirmation!
      u.save!
    end
  end

  desc 'Set up MS dev team user accounts'
  task :create_production_users => :environment do
    emails = Morphosource.ms_init_usr.split(',')
    password = Morphosource.ms_init_pw
    admin = Role.where("name = 'admin'")[0] || Role.create(name: 'admin')
    emails.each do |email|
      if !User.find_by(email: email)
        u = User.new(email: email, password: password)
        u.skip_confirmation!
        u.save!
      end
      admin.users << User.find_by(email: email)
    end
    admin.save

    # account for accessibility testing
    test_usr = Morphosource.ms_test_usr
    test_pw = Morphosource.ms_test_pw
    if test_usr != "NOT_SET" && !User.find_by(email: test_usr)
      u = User.new(email: test_usr, password: test_pw)
      u.skip_confirmation!
      u.save!
    end

    # create email sender user
    Rake::Task['morphosource:create_email_sender_user'].invoke
  end

  desc 'Set up MS development user accounts'
  task :create_development_users => :environment do
    defaults = Morphosource::Users::Defaults
    # create user accounts
    admin = User.new(defaults::ADMIN)
    admin.skip_confirmation!
    admin.save!
    contributor = User.new(defaults::CONTRIBUTOR)
    contributor.skip_confirmation!
    contributor.save!
    registered = User.new(defaults::REGISTERED)
    registered.skip_confirmation!
    registered.save!
    # assign admin to admin role
    admins = Role.find_or_create_by(name: 'admin')
    admins.users += [admin]
    admins.save
    # assign contributor to contributor role
    contributors = Role.find_or_create_by(name: 'contributor')
    contributors.users += [contributor]
    contributors.save
    # create email sender user
    Rake::Task['morphosource:create_email_sender_user'].invoke
  end

  desc 'Re-index specified model, one job per doc'
  task :update_index_by_model, [:model, :perdoc] => :environment do |task, args|
    class_eval <<-RUBY
    def model
      #{args[:model]}
    end
    RUBY
    if args[:perdoc].present? && args[:perdoc] == 'true'
      per_doc = true
    else
      per_doc = false
    end
    if model.present?
      if per_doc == false
        Rails.logger.warn ("Re-indexing all #{args[:model]}... ")
        UpdateAllModelWorksIndexesJob.perform_later(args[:model])
        Rails.logger.warn ("Re-indexing #{args[:model]} completed ")
      else
        model.find_each do |o|
          Rails.logger.warn ("Re-indexing begin: #{args[:model]} id:#{o.id}")
          UpdateWorkIndexSlowJob.perform_later(o.id)
          Rails.logger.warn ("Re-indexing done: #{args[:model]} id:#{o.id}")
        end
      end
    else
      Rails.logger.warn("No valid model specified.")
    end
  end

  desc 'Mint ARK on specified model, one job per work'
  task :mint_work_by_model, [:model] => :environment do |task, args|
    class_eval <<-RUBY
    def model
      #{args[:model]}
    end
    RUBY
    if model.present?
      model.find_each do |o|
        Rails.logger.info ("Minting: #{args[:model]} id:#{o.id}")
        MintWorkArkJob.perform_later(o.id)
      end
    else
      Rails.logger.warn("No valid model specified.")
    end
  end

  desc 'Run InheritPermissionsJob on all media'
  task :inherit_permissions_on_media => :environment do
    Media.find_each do |m|
      Rails.logger.warn ("Running InheritPermissionsJob on id:#{m.id}")
      InheritPermissionsJob.perform_later(m.id)
    end
  end

  desc 'Set up Admin Role'
  task :create_admin_role => :environment do
    Role.find_or_create_by(name: 'admin')
  end

  desc 'Set up Team, Project, Media List, Sequential Section List, and Organization collection types'
  task :create_collection_types => :environment do
    if !Hyrax::CollectionType.where(title: Morphosource::CollectionTypes::Teams::SETTINGS[:title]).present?
      team = Hyrax::CollectionType.create(Morphosource::CollectionTypes::Teams::SETTINGS)
      Hyrax::CollectionTypes::CreateService.add_default_participants(team.id)
    end
    if !Hyrax::CollectionType.where(title: Morphosource::CollectionTypes::Projects::SETTINGS[:title]).present?
      project = Hyrax::CollectionType.create(Morphosource::CollectionTypes::Projects::SETTINGS)
      Hyrax::CollectionTypes::CreateService.add_default_participants(project.id)
    end
    if !Hyrax::CollectionType.where(title: Morphosource::CollectionTypes::MediaLists::SETTINGS[:title]).present?
      media_list = Hyrax::CollectionType.create(Morphosource::CollectionTypes::MediaLists::SETTINGS)
      Hyrax::CollectionTypes::CreateService.add_default_participants(media_list.id)
    end
    if !Hyrax::CollectionType.where(title: Morphosource::CollectionTypes::SequentialSectionLists::SETTINGS[:title]).present?
      sequential_section_list = Hyrax::CollectionType.create(Morphosource::CollectionTypes::SequentialSectionLists::SETTINGS)
      Hyrax::CollectionTypes::CreateService.add_default_participants(sequential_section_list.id)
    end
    if !Hyrax::CollectionType.where(title: Morphosource::CollectionTypes::Organizations::SETTINGS[:title]).present?
      organization = Hyrax::CollectionType.create(Morphosource::CollectionTypes::Organizations::SETTINGS)
      Hyrax::CollectionTypes::CreateService.add_default_participants(organization.id)
    end
  end

  desc 'Set Up Globus File Submitter Role'
  task :create_globus_file_submitter_role => :environment do
    Role.find_or_create_by(name: 'globus_file_submitter')
  end

  desc 'Set Up Remote File Submitter Role'
  task :create_remote_file_submitter_role => :environment do
    Role.find_or_create_by(name: 'remote_file_submitter')
  end

  desc 'Set Up Batch Submission Contributor Role'
  task :create_batch_submission_contributor_role => :environment do
    Role.find_or_create_by(name: 'batch_submission_contributor')
  end

  desc 'Set Up Contributor Role'
  task :create_contributor_role => :environment do
    Role.find_or_create_by(name: 'contributor')
  end

  desc 'Set Up Fund Code Charge API User Role'
  task :create_charge_api_role => :environment do
    Role.find_or_create_by(name: 'charge_api')
  end

  desc 'Create Initial Simple Pages'
  task :create_simple_pages, [:force] => :environment do |task, args|
    # Iteratively read all yml files in config/pages and load each YML as hash
    # If force is 'true', overwrite any existing pages matching the slug
    force = args[:force] == 'true'

    Dir.glob(Rails.root.join('config', 'pages', '*.yml')).each do |file|
      begin
        page_data = YAML.load_file(file)
        Rails.logger.info("Loaded page data from #{file}")

        if page_data['pages'].present? && page_data['pages'].is_a?(Array)
          page_data['pages'].each do |page|
            if (
              page['title'].present? &&
              page['slug'].present? &&
              page['visibility'].present? &&
              page['markdown_content'].present?
            )
              @page = Page.find_or_initialize_by(slug: page['slug'])
              if @page.persisted? && !force
                Rails.logger.info("Skipping page creation, page already exists: #{@page.slug}")
                next
              end

              @page.title = page['title']
              @page.visibility = page['visibility'].to_sym
              @page.content = Redcarpet::Markdown.new(Redcarpet::Render::HTML).render(page['markdown_content']).html_safe

              if @page.save
                Rails.logger.info("Page created/updated: #{@page.slug}")
              else
                Rails.logger.error("Failed to save page: #{@page.slug}")
                Rails.logger.error(@page.errors.full_messages.join(', '))
              end
            else
              Rails.logger.error("Invalid page data in #{file}: #{page.inspect}")
            end
          end
        else
          Rails.logger.error("Invalid pages data in #{file}: #{page_data.inspect}")
        end
      rescue StandardError => e
        Rails.logger.error("Failed to load page data from #{file}: #{e.message}")
      end
    end
  end

  # For development use only
  # For production environments, create a null organization manually then update Hyrax.config.null_organization_id with its id.
  # ENV['NULL_ORGANIZATION_ID'] is set in vendor/docker-compose.env
  desc 'Create Null Organization'
  task :create_null_organization => :environment do
    unless OrganizationCollection.find_by(id: ENV['NULL_ORGANIZATION_ID'])
      admin = Role.find_by(name: 'admin').users.first.ms_id
      OrganizationCollection.create(id: ENV['NULL_ORGANIZATION_ID'], depositor: admin, institution_name: ['No Organization'], title: ['No Institution'], organization_type: ["Collection and Scanning Facility"])
    end
  end

  desc 'Update reviewers column for all cart items'
  task :update_cartitem_reviewers => :environment do
    CartItem.find_each do |item|
      unless item.date_downloaded.present?
        begin
          media = Media.find(item.work_id)
          if media.present?
            item.reviewers = media.reviewer
            item.save
            puts("CartItem #{item.id} updated")
          end
        rescue
          puts "Exception on finding media #{item.work_id}"
          # most likely LDP gone exception
        end
      end
    end
  end

  desc 'Find, generate and assign 2D preview images for project media'
  task :find_and_set_preview_for_project_media, [:project_id, :delete_only, :delete_dry_run] => :environment do |task, args|

    project_id = args[:project_id]
    if project_id.nil?
      puts "no project ID"
    else

      if args[:delete_only].present? && args[:delete_only] == "true"
        delete_only = true
      else
        delete_only = false
      end
      puts "delete_only = " + delete_only.to_s
      if args[:delete_dry_run].present? && args[:delete_dry_run] == "true"
        delete_dry_run = true
      else
        delete_dry_run = false
      end
      puts "delete_dry_run = " + delete_dry_run.to_s

      match_media = {}
      report_list = []
      proj_image_qry = "member_of_project_ids_ssim:#{project_id} AND has_model_ssim:Media AND media_type_tesim:Image"
      media_solr = ActiveFedora::SolrService.query(proj_image_qry, rows: 999999)
      media_solr.each do |image_media_hit|
        image_media = Media.find(image_media_hit.id)
        image_pe = ProcessingEvent.where('member_ids_ssim' => image_media.id)&.first
        if image_pe.present?
          ie = ImagingEvent.where('member_ids_ssim' => image_pe.id)&.first
        end
        if ie.present?
          pe_list = ie.members.select{ |o| o.processing_event? }
          image_list = []
          mesh_list = []
          pe_list.each do |p|
            medias = p.members.select{ |o| o.media? }
            medias.each do |m|
              if m.media_type == ["Image"]
                image_list << m.id
              elsif m.media_type == ["Mesh"]
                mesh_list << m.id
              end
            end
          end
          if image_list.count == 1 && mesh_list.count == 1 && image_list.first == image_media.id
            if delete_only == true
              puts 'Deleting Image ' + image_media.id
              unless delete_dry_run == true
                image_media.destroy
                puts 'Image ' + image_media.id + ' destroyed'
              end
            else
              match_media[mesh_list.first] = image_media.id
              puts 'MATCH: Image ' + image_media.id + ' will be set as preview for Mesh ' + mesh_list.first
              mesh_media = Media.find(mesh_list.first)

              fs = image_media.file_sets&.first
              if fs.present?
                new_thumbnail_path = Morphosource::DerivativePath.derivative_path_for_reference(fs.id, 'thumbnail')
                mesh_thumbnail_path = Hyrax::DerivativePath.derivative_path_for_reference(mesh_media, 'thumbnail')
                FileUtils.mkdir_p(File.dirname(mesh_thumbnail_path))
                mesh_thumbnail_url = "file://#{mesh_thumbnail_path}"
                begin
                  ::Morphosource::Derivatives::CroppedImageDerivatives.create(
                    new_thumbnail_path,
                    outputs: [{
                      label: :thumbnail,
                      url: mesh_thumbnail_url,
                    }]
                    )

                  mesh_media.thumbnail_id = mesh_media.id
                  mesh_media.save
                  puts 'SAVED: Mesh ' + mesh_media.id + ' with Preview Image ' + image_media.id
                rescue Exception => e
                  puts "Exception calling CroppedImageDerivatives.create on Mesh " + mesh_media.id + ": " + e.message
                end

              else
                puts "File sets not present for Image : " + image_media.id
              end

            end

          else

            puts 'REPORT: IE ' + ie.id + ' has ' + mesh_list.count.to_s + ' mesh type media '
            puts mesh_list.join(', ')
            puts 'REPORT: IE ' + ie.id + ' has ' + image_list.count.to_s + ' image type media '
            puts image_list.join(', ')
            report_list << ie.id
          end
        end

      end
      puts "MATCH MEDIA COUNT: " + match_media.count.to_s
      puts "REPORT COUNT: " + report_list.count.to_s

    end
  end # /find_and_set_preview_for_project_media

  desc 'Update media ip holder field'
  task :update_media_ip_holder => :environment do
    # find media with rights holder metadata with 'Name:' format
    ids = Morphosource::SolrService.new.get_docs('rights_holder_tesim:"Name:"').map{|d| d["id"]}
    ids.each do |id|
      m = Media.find(id)
      # ex: ["Name: Name1, Type: Copyright and License", "Name: Name3, Type: License", "Name: Name2, Type: Copyright"]
      rights_holder = m.rights_holder
      # double-check it is name-type format
      next unless (rights_holder.first.include?("Name: ") && rights_holder.first.include?("Type: "))
      # assemble new rights_holder
      new_rh = rights_holder.each_with_object([]) do |rh, new_rights_holder|
        name = /(?<=^Name: ).*?(?=, Type: )/.match(rh)
        type = /(?<=, Type: ).*?(\z)/.match(rh)
        next if (name.nil? || name[0].empty?)
        if type.nil? || type[0].empty?
          new_rights_holder << name[0].strip
        else
          new_rights_holder << name[0].strip.concat(" (#{type[0]})").strip
        end
      end
      m.rights_holder = new_rh
      m.save!
    end
  end

  desc 'Create new fund code billing cycle (dates in m/d/Y format)'
  task :create_new_fund_code_billing_cycle, [:start_date, :end_date] => :environment do |task, args|
    start_date = args[:start_date].present? ? Date.strptime(args[:start_date], '%m/%d/%Y') : nil
    end_date   = args[:end_date].present?   ? Date.strptime(args[:end_date], '%m/%d/%Y')   : nil
    Morphosource::FundCodes::BillingCycleService.call(custom_start_date: start_date, custom_end_date: end_date)
  end

  desc 'Find solr documents corresponding to deleted fedora objects'
  task :find_extra_solr_records => :environment do
    Morphosource::FindExtraSolrJob.perform_later
    puts "Checking for extra solr docs. When complete, results will be written to extra_solr_docs.txt"
  end

  desc "Update access to physical objects for org-linked teams"
  task :update_org_linked_po_access, [:update] => :environment do |task, args|
    if args[:update].present? && args[:update] == 'true'
      update = true
    else
      update = false
    end
    # update all bso and cho with org linked team
    qry = "linked_organization_id_ssi:* AND has_model_ssim:Collection AND collection_type_gid_ssim:\"gid://#{GlobalID.app}/Hyrax::CollectionType/#{Morphosource::CollectionTypesService.team_collection_type_id}\""
    result = ActiveFedora::SolrService.query(qry, rows: 999999)
    puts "#{result.count} org-linked teams found "
    result.each do |hit|
      team = Collection.find(hit.id)
      if team.present?
        UpdateOrgLinkedTeamPoJob.perform_now(team, update)
      end
    end
  end

  desc "Update access to media for org-linked teams"
  task :update_org_linked_media_access, [:po_type, :update] => :environment do |task, args|
    po_type = args[:po_type]
    if po_type == 'BSO'
      po_type_qs = "Biological Specimen"
    elsif po_type == 'CHO'
      po_type_qs = "Cultural Heritage Object"
    else
      po_type_qs = nil
    end
    if args[:update].present? && args[:update] == 'true'
      update = true
    else
      update = false
    end
    # update all bso and cho with org linked team
    qry = "linked_organization_id_ssi:* AND has_model_ssim:Collection AND collection_type_gid_ssim:\"gid://#{GlobalID.app}/Hyrax::CollectionType/#{Morphosource::CollectionTypesService.team_collection_type_id}\""
    result = ActiveFedora::SolrService.query(qry, rows: 999999)
    puts "#{result.count} org-linked teams found "
    result.each do |hit|
      team = Collection.find(hit.id)
      if team.present?
        UpdateOrgLinkedTeamMediaJob.perform_now(po_type_qs, team, update)
      end
    end
  end

  desc "Merge duplicate specimens"
  task :find_and_merge_duplicate_specimens, [:merge, :send_email] => :environment do |task, args|
    if args[:merge].present?
      if args[:merge] == 'true'
        merge = true
        report_only = false
      elsif args[:merge] == 'merge_report_only'
        merge = true
        report_only = true
      else
        merge = false
      end
    else
      merge = false
    end

    # Progress/status is logged to STDOUT only (captured by cluster log aggregation,
    # tagged with a prefix so it's easy to grep/filter). A plain Logger-backed file is
    # kept temporarily, solely to give the outcome email something to attach -- it's not
    # written to a shared/durable mount, just the container's local (ephemeral) path.
    log_prefix = "[dedupe_specimens]"
    if report_only == true
      log_file = File.join('log', 'duplicate_specimens_report_' + Time.now.strftime("%m-%d-%Y_%H-%M") + '.log')
    else
      log_file = File.join('log', 'duplicate_specimens_merge_' + Time.now.strftime("%m-%d-%Y_%H-%M") + '.log')
    end
    log = Logger.new(log_file)

    # Sends the outcome email (or logs why it didn't), reusable for both the normal
    # completion path and the fatal-error path below.
    send_report_email = lambda do |action, extra_note = nil, attention: false|
      if args[:send_email] != "true"
        puts "#{log_prefix} email not sent -- send_email arg was #{args[:send_email].inspect}, expected the string \"true\""
      elsif Hyrax.config.system_report_recipients.blank?
        puts "#{log_prefix} email not sent -- Hyrax.config.system_report_recipients is not configured"
      else
        begin
          subject_prefix = attention ? "[ATTENTION] " : ""
          body = "Duplicate specimens report #{action} attached."
          body += " #{extra_note}" if extra_note
          ApplicationMailer.send_email_with_attachment(
            Hyrax.config.system_report_recipients,
            "#{subject_prefix}MS duplicate specimens report #{action}" + Time.now.strftime("%m-%d-%Y_%H-%M"),
            body,
             log_file).deliver_now
          puts "#{log_prefix} email sent to #{Hyrax.config.system_report_recipients} with attachment #{log_file}"
        rescue => e
          puts "#{log_prefix} email FAILED -- #{e.class}: #{e.message}"
        end
      end
    end

    ie_total = 0
    blocked_count = 0
    begin
      bso_list = []
      qry = "has_model_ssim:BiologicalSpecimen AND occurrence_id_tesim:[* TO *] AND idigbio_uuid_tesim:[* TO *]"
      bso_list = ActiveFedora::SolrService.query(qry, rows: 999999)
      grouped = bso_list.group_by{|b| [ b["occurrence_id_tesim"], b["idigbio_uuid_tesim"] ]}
      filtered = grouped.values.select { |a| a.size > 1 }.flatten.group_by { |b| [ b["occurrence_id_tesim"], b["idigbio_uuid_tesim"] ] }
      puts "#{log_prefix} report_only: #{report_only}"
      log.info "report_only: #{report_only}"
      puts "#{log_prefix} #{filtered.count} duplicate groups found"
      log.info "#{filtered.count} duplicate groups found"
      filtered.each do |key, dups|
        # To minimize the merging time, sort the specimen by the media count, and keep the first specimen (with the most media)
        sorted_dups = dups.sort_by { |dup| -(dup['related_media_ids_ssim']&.count || 0) }
        puts "#{log_prefix} Duplicate group #{key} with specimens #{sorted_dups.map{|x| x['id'] }}"
        log.info "Duplicate group #{key} with specimens #{sorted_dups.map{|x| x['id'] }}"
        if merge == true
          delete_dup = (report_only == false)
          merge_to = sorted_dups.first['id']
          sorted_dups.drop(1).each do |dup|
            merge_from = dup['id']
            # Raises if an ImagingEvent fails to save (see MergeBiologicalSpecimenService)
            # -- deliberately fatal, caught below, rather than skipped and continued.
            media_list, ie_list, outcome = Morphosource::MergeBiologicalSpecimenService.call(merge_to, merge_from, delete_dup, report_only)
            outcome_text = case outcome
                           when :destroyed then "specimen #{merge_from} destroyed"
                           when :not_destroyed_media_referencing
                             blocked_count += 1
                             "specimen #{merge_from} NOT destroyed -- Solr still shows media referencing it"
                           when :not_destroyed_pending_reindex
                             blocked_count += 1
                             "specimen #{merge_from} NOT destroyed -- reassigned media hadn't finished reindexing in time"
                           when :not_destroyed_has_media_guard
                             blocked_count += 1
                             "specimen #{merge_from} NOT destroyed -- destroy call was vetoed (e.g. by the has-media guard)"
                           else "specimen #{merge_from} not attempted (report_only)"
                           end
            msg = " #{outcome_text} -- considered media #{media_list} for move from specimen #{merge_from} to specimen #{merge_to}"
            puts "#{log_prefix}#{msg}"
            log.info msg
            ie_total += ie_list.count
          end
          msg = " duplicate group #{key} processed -> target specimen #{merge_to}"
          puts "#{log_prefix}#{msg}"
          log.info msg
        end
      end
    rescue => e
      fatal_msg = "FATAL -- #{e.class}: #{e.message} -- aborting the rest of this run"
      puts "#{log_prefix} #{fatal_msg}"
      log.error fatal_msg
      send_report_email.call("(FAILED) ", "Run aborted: #{e.message}", attention: true)
      raise
    end

    if report_only
      puts "#{log_prefix} This is a report only. Total imaging event count: #{ie_total}"
      log.info "This is a report only. Total imaging event count: #{ie_total}"
      action = "(report only) "
    else
      action = "(merge) "
    end

    if blocked_count > 0
      blocked_note = "#{blocked_count} specimen(s) NOT destroyed -- see log for why (media still referencing, media not yet reindexed, or destroy blocked), needs review."
      send_report_email.call(action, blocked_note, attention: true)
    else
      send_report_email.call(action)
    end
  end

  desc "Verify remote backed media files"
  task :verify_remote_backed_media => :environment do
    RemoteFileHealth.delete_all
    qry = "has_model_ssim:Media AND remote_origin_url_tesim:* AND file_set_ids_ssim:*"
    media_solr = ActiveFedora::SolrService.query(qry, rows: 999999)
    media_solr.each do |hit|
      m = Media.find(hit.id)
      m.set_remote_file_health if m.present?
    end
    puts "Number of remote-backed media checked: #{media_solr.count}"
  end

  desc "Update specimens from IDigbio"
  task :update_specimens_from_idigbio, [:update, :limit] => :environment do |task, args|
    Rails.logger = Logger.new(STDOUT)
    Rails.logger.debug "update_specimens_from_idigbio started."
    if args[:update].present? && args[:update] == 'true'
      update = true
    else
      update = false
    end
    UpdateSpecimensFromIdigbioJob.perform_later(save_work=update, force_update=false, limit=args[:limit])
  end

  # MCZ slide import
  desc "Get new MCZ sequential section slides from GBIF"
  task :get_new_slides => :environment do
    occurrence_keys = Morphosource::Import::Slides::GetNewSlidesService.call
    puts "#{occurrence_keys.count} job(s) queued to import records for GBIF occurrence keys: #{occurrence_keys}"
    if Hyrax.config.system_report_recipients.present?
      ApplicationMailer.send_email(
        Hyrax.config.system_report_recipients,
        "GetNewSlidesService called: #{occurrence_keys.count} job(s) queued",
        "#{occurrence_keys.count} job(s) queued to import records for GBIF occurrence keys: #{occurrence_keys} at #{Time.now.strftime("%m-%d-%Y_%H-%M")}").deliver_now
    end
  end

  desc "Create MCZ slide import records"
  task :create_slide_records => :environment do
    Morphosource::Import::SlideSeries::CreateSlideRecordsService.call
  end

  # Google Analytics-based media view statistics import

  desc "Import Media work view stats from Google Analytics, starting from 2021-01-1 or last saved statistic date"
  task :import_media_view_stats => :environment do
    Morphosource::Analytics::MediaViewStatImporter.new({
      verbose: true,
      logging: true,
      retries: 3
    }).import
  end

  desc "Import Media work view stats from Google Analytics for the last 3 days prior to today, excluding today"
  task :import_media_view_stats_3_days => :environment do
    Morphosource::Analytics::MediaViewStatImporter.new({
      start_date: Date.current - 3.day,
      end_date: Date.current - 1.day,
      verbose: true,
      logging: true,
      retries: 3
    }).import
  end

  # Attachment migration (AttachmentService -> CarrierWave)
  desc "Migrate attachments to use CarrierWave"
  task :migrate_attachments, [:model, :field, :old_attachment_field, :action, :and_query] => :environment do |task, args|
    model_name = args[:model]
    field_name = args[:field]
    old_attachment_field = args[:old_attachment_field]
    case args[:action]
    when "migrate"
      action = 'migrate'
    when "count_only"
      action = 'count_only'
    when "delete_old_attachments"
      action = 'delete_old_attachments'
    else
      puts "invalid action"
      exit
    end
    and_query = args[:and_query]

    unless model_name.present? && field_name.present? && old_attachment_field.present?
      puts "Valid arguments required: model, field, old_attachment_field"
      exit
    end

    begin
      model_class = model_name.constantize
    rescue StandardError => e
      puts "Error resolving model '#{model_name}': #{e.message}"
      exit
    end

    unless model_class.method_defined?(field_name)
      puts "Field '#{field_name}' is not defined on model '#{model_name}'"
      exit
    end

    solr_query = "has_model_ssim:#{model_name}"
    solr_query += " AND #{and_query}" if and_query.present?

    puts "Querying Solr with: #{solr_query}"
    results = ActiveFedora::SolrService.query(solr_query, rows: 999999, fl: 'id')
    puts "Found #{results.count} records for model #{model_name}"

    old_attachment_count = 0
    processed_attachment_count = 0

    results.each do |hit|
      begin
        old_attachment_path = Morphosource::AttachmentService.get(hit.id, old_attachment_field)
        next unless old_attachment_path.present?

        old_attachment_count += 1
        next if action == 'count_only'

        if action == 'delete_old_attachments'
          puts "Deleting old attachment #{old_attachment_path}"
          Morphosource::MigrateAttachmentJob.perform_later(model_name, hit.id, field_name, old_attachment_field, old_attachment_path, delete_only: true)
          processed_attachment_count += 1
          next
        end

        # action == 'migrate'
        work = model_class.find(hit.id)
        next unless work.present?

        if work.send(field_name).present?
          puts "Skipping #{model_name} ##{hit.id}: #{field_name} already has a new attachment"
          next
        end

        unless File.exist?(old_attachment_path)
          puts "Skipping #{model_name} ##{hit.id}: Old attachment file does not exist #{old_attachment_path}"
          next
        end

        puts "Migrating ##{hit.id} old attachment #{old_attachment_path}... "
        Morphosource::MigrateAttachmentJob.perform_later(model_name, work.id, field_name, old_attachment_field, old_attachment_path)
        processed_attachment_count += 1

      rescue StandardError => e
        puts "Error processing #{model_name} ##{hit.id}: #{e.message}"
        next
      end
    end # /result.each
    puts "Migrating attachment #{old_attachment_field} to #{field_name}"
    puts "Old attachment #{old_attachment_field} count: #{old_attachment_count}"
    puts "#{action} action performed for #{processed_attachment_count} attachments."
  end

  # Rollback attachment migration (CarrierWave -> AttachmentService)
  desc "Rollback for Migrate attachments to use CarrierWave"
  task :rollback_migrate_attachments, [:model, :field, :solr_field, :old_attachment_field, :option, :and_query] => :environment do |task, args|
    model_name = args[:model]
    field_name = args[:field]
    solr_field = args[:solr_field]
    old_attachment_field = args[:old_attachment_field]
    option = args[:option]
    and_query = args[:and_query]

    unless model_name.present? && field_name.present? && solr_field.present? && old_attachment_field.present?
      puts "Valid arguments required: model, field, solr_field, old_attachment_field"
      exit
    end

    no_delete = (option.present? && option == "no_delete")

    begin
      model_class = model_name.constantize
    rescue StandardError => e
      puts "Error resolving model '#{model_name}': #{e.message}"
      exit
    end

    unless model_class.method_defined?(field_name)
      puts "Field '#{field_name}' is not defined on model '#{model_name}'"
      exit
    end

    solr_query = "has_model_ssim:#{model_name}"
    solr_query += " AND #{and_query}" if and_query.present?
    fl_params = "id,#{solr_field}"

    puts "Querying Solr with: #{solr_query}"
    results = ActiveFedora::SolrService.query(solr_query, rows: 999999, fl: fl_params)
    puts "Found #{results.count} records for model #{model_name}"

    cw_attachment_count = 0
    created_old_attachment_count = 0

    results.each do |hit|
      begin
        next unless hit[solr_field].present? # no new migrated attachment

        cw_attachment_count += 1
        old_attachment_path = Morphosource::AttachmentService.get(hit.id, old_attachment_field)
        if old_attachment_path.present?
          puts "#{model_name} ##{hit.id}: old attachment #{old_attachment_field} has not been deleted yet, no need to create the file again"
        else
          puts "Migrating ##{hit.id} old attachment #{old_attachment_path}... "
          Morphosource::RollbackMigrateAttachmentJob.perform_later(model_name, hit.id, field_name, old_attachment_field, old_attachment_path, no_delete)
          created_old_attachment_count += 1
        end

      rescue StandardError => e
        puts "Error processing #{model_name} ##{hit.id}: #{e.message}"
        next
      end
    end # /result.each
    puts "Rolling back migration for attachment field #{field_name} -> #{old_attachment_field}"
    puts "CarrierWave attachments found: #{cw_attachment_count}"
    puts "#{created_old_attachment_count} old attachments creation in progress."
  end

  # Set and clear sitewide announcement messages and time until maintenance

  desc "Set sitewide flash-based announcement message"
  task :set_announcement, [:msg] => :environment do |task, args|
    if args[:msg].present? && Hyrax.config.redis_connection
      Hyrax.config.redis_connection.set "morphosource:announcement", args[:msg]
    end
  end

  desc "Clear sitewide flash-based announcement message"
  task :clear_announcement => :environment do
    Hyrax.config.redis_connection.del("morphosource:announcement") if Hyrax.config.redis_connection
  end

  desc "Set time until maintenance, which will be announced sitewide"
  task :set_time_until_maintenance_in_minutes, [:minutes] => :environment do |task, args|
    return unless Hyrax.config.redis_connection
    minutes = args[:minutes].present? ? args[:minutes].to_i : 10
    maintenance_time = Time.current + minutes.minutes
    Hyrax.config.redis_connection.set "morphosource:maintenance_time", maintenance_time.utc.iso8601
  end

  task :clear_time_until_maintenance_in_minutes => :environment do
    Hyrax.config.redis_connection.del("morphosource:maintenance_time") if Hyrax.config.redis_connection
  end

  desc "Verify FileSetSizeInfo rows against source records (Solr + filesystem). " \
       "Logs discrepancies between stored and computed sizes. Safe to run in any environment."
  task verify_file_set_size_infos: :environment do
    solr         = Morphosource::SolrService.new
    discrepancies = 0
    checked       = 0
    page          = 0
    page_size     = 500

    loop do
      docs = solr.get_docs(
        nil,
        rows: page_size,
        start: page * page_size,
        fq: ['has_model_ssim:FileSet'],
        fl: ['id', 'file_size_lts', 'label_tesim']
      )
      break if docs.empty?

      docs.each do |doc|
        fs_id = doc['id']
        row   = FileSetSizeInfo.find_by(file_set_id: fs_id)

        unless row
          Rails.logger.warn "[verify_file_set_size_infos] MISSING FileSetSizeInfo for FileSet #{fs_id}"
          discrepancies += 1
          next
        end

        # Recompute binary size from Solr and derivative sizes from disk.
        expected_binary = (doc['file_size_lts'] || 0).to_i
        deriv_paths     = Morphosource::DerivativePath.derivatives_for_reference(fs_id)
        expected_deriv  = deriv_paths.map { |p| File.size?(p) }.compact.sum
        expected_total  = expected_binary + expected_deriv

        if row.binary_file_size != expected_binary
          Rails.logger.warn "[verify_file_set_size_infos] binary_file_size mismatch for FileSet #{fs_id}: " \
                            "stored=#{row.binary_file_size} expected=#{expected_binary}"
          discrepancies += 1
        end

        if row.summed_derivatives_file_size != expected_deriv
          Rails.logger.warn "[verify_file_set_size_infos] summed_derivatives_file_size mismatch for FileSet #{fs_id}: " \
                            "stored=#{row.summed_derivatives_file_size} expected=#{expected_deriv}"
          discrepancies += 1
        end

        if row.sum_file_size != expected_total
          Rails.logger.warn "[verify_file_set_size_infos] sum_file_size mismatch for FileSet #{fs_id}: " \
                            "stored=#{row.sum_file_size} expected=#{expected_total}"
          discrepancies += 1
        end

        checked += 1
      end

      page += 1
    end

    Rails.logger.info "[verify_file_set_size_infos] Done. Checked: #{checked}, discrepancies: #{discrepancies}."
    puts "verify_file_set_size_infos complete. Checked: #{checked}, discrepancies: #{discrepancies}."
  end
end
