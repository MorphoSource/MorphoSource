require 'rails_helper'

RSpec.describe SubmissionsController, type: :controller do

  let(:user)          { FactoryBot.build(:confirmed_user) }
  let(:contributors)  { Role.create(name: 'contributor') }
  let(:remote_file_submitters)  { Role.create(name: 'remote_file_submitter') }

  before do
    contributors.users << user
    contributors.save
    sign_in user
  end

  describe '#search_po_ajax' do
    let(:form_params) { { submission: { } } }

    it 'should return js' do
      post :search_po_ajax, params: form_params, xhr: true
      expect(response.content_type).to include('text/javascript')
      expect(response).to have_http_status(:success)
    end

    context 'with a biological specimen search' do
      let(:form_params) do
        { submission: { biological_specimen_or_cultural_heritage_object: 'bso',
                        biospec_search_catalog_number: 'MVZ:Bird:178506', biospec_search_taxonomy_genus: '',
                        biospec_search_institution_code: '' } }
      end
      let(:resolver) { instance_double(Morphosource::SpecimenSources::Resolver) }
      let(:search_result) do
        Morphosource::SpecimenSources::Resolver::SearchResult.new(
          hits: [], sources: [Morphosource::SpecimenSources::GbifSource.new], source_errors: [], truncated_sources: []
        )
      end

      before do
        allow(Morphosource::PhysicalObjectsSearchService).to receive(:call).and_return([])
        allow(Morphosource::SpecimenSources::Resolver).to receive(:new).and_return(resolver)
        allow(resolver).to receive(:search).and_return(search_result)
      end

      it 'searches MorphoSource and the specimen record sources with the non-blank search terms' do
        post :search_po_ajax, params: form_params, xhr: true
        expected_terms = { 'catalog_number' => 'MVZ:Bird:178506' }
        expect(Morphosource::PhysicalObjectsSearchService).to have_received(:call).with(BiologicalSpecimen, expected_terms)
        expect(resolver).to have_received(:search).with(expected_terms)
        expect(response).to have_http_status(:success)
      end
    end
  end

  describe '#search_po_ajax with a cultural heritage object search' do
    let(:form_params) do
      { submission: { biological_specimen_or_cultural_heritage_object: 'cho',
                      cultural_heritage_object_search_short_title: 'Ceramic bowl',
                      cultural_heritage_object_search_catalog_number: '' } }
    end

    it 'searches MorphoSource only, with the non-blank search terms' do
      allow(Morphosource::PhysicalObjectsSearchService).to receive(:call).and_return([])
      expect(Morphosource::SpecimenSources::Resolver).not_to receive(:new)
      post :search_po_ajax, params: form_params, xhr: true
      expect(Morphosource::PhysicalObjectsSearchService).to have_received(:call)
        .with(CulturalHeritageObject, { 'short_title' => 'Ceramic bowl' })
      expect(response).to have_http_status(:success)
    end
  end

  describe '#organization_for_dataset' do
    let(:organization) { instance_double(Organization, id: 'org1') }

    it 'finds the one organization with the dataset for the source' do
      allow(Organization).to receive(:where).with(gbif_dataset_key: 'ds1').and_return([organization])
      get :organization_for_dataset, params: { source: 'gbif', dataset_id: 'ds1' }
      expect(JSON.parse(response.body)).to include('organization_found' => true, 'organization_id' => 'org1')
    end

    it 'looks up iDigBio datasets by recordset ID' do
      allow(Organization).to receive(:where).with(recordset_id: 'rs1').and_return([organization])
      get :organization_for_dataset, params: { source: 'idigbio', dataset_id: 'rs1' }
      expect(JSON.parse(response.body)).to include('organization_found' => true)
    end

    it 'finds nothing when several organizations have the dataset' do
      allow(Organization).to receive(:where).and_return([organization, organization])
      get :organization_for_dataset, params: { source: 'gbif', dataset_id: 'ds1' }
      expect(JSON.parse(response.body)).to include('organization_found' => false)
    end

    it 'finds nothing for an unknown source' do
      expect(Organization).not_to receive(:where)
      get :organization_for_dataset, params: { source: 'nope', dataset_id: 'ds1' }
      expect(JSON.parse(response.body)).to include('organization_found' => false)
    end
  end

  describe '#validate_remote_file_ajax' do

    context 'with user is not remote_file_submitter' do
      let(:params) { { u: "https://www.morphosource.org/banner_image.png", o: "does_not_matter" } }

      before do
        sign_in user
      end

      it 'returns not allowed error' do
        post :validate_remote_file_ajax, params: params, xhr: true
        expect(JSON.parse(response.body)).to include_json(
          "status"=>"error",
          "http_code"=>"",
          "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
          "resp_file_ext"=>""
        )
      end
    end

    context 'check org-linked team remote file permissions' do
      let(:depositor)          { FactoryBot.build(:contributor) }
      let(:team)                    { Collection.create(title: ['Team'],
                                      collection_type_gid: team_collection_type.to_global_id,
                                      depositor: user.ms_id, can_submit_remote_files: "Yes",
                                      allowed_remote_source: "www.morphosource.org") }
      let(:org)                 { Organization.create(title: ['org'], institution_code: ['DEF'], team_id: [team.id]) }

      let(:params1) { { u: "https://www.morphosource.org/banner_image.png", o: org.id } }
      let(:params2) { { u: "https://www.notallowed.org/banner_image.png", o: org.id } }

      before do
        remote_file_submitters.users << depositor
        remote_file_submitters.save

        team.create_collection_groups
        team.depositors << depositor
        team.depositors_group.save

        sign_in depositor
      end

      context 'domain allowed' do
        it 'returns success' do
          post :validate_remote_file_ajax, params: params1, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"success",
            "http_code"=>200,
            "message"=>"",
            "resp_file_ext"=>".png"
          )
        end
      end

      context 'domain not allowed' do
        it 'returns error' do
          post :validate_remote_file_ajax, params: params2, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

      context 'team cannot submit remote files' do
        before do
          team.can_submit_remote_files = "No"
          team.save
        end
        it 'returns error' do
          post :validate_remote_file_ajax, params: params2, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

      context 'org has no team' do
        before do
          org.team_id = []
          org.save
        end
        it 'returns error' do
          post :validate_remote_file_ajax, params: params2, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

    end

    context 'check organization collection remote file permissions' do
      let(:depositor)          { FactoryBot.build(:contributor) }
      let(:org)                 { OrganizationCollection.create(
                                  title: ['org'],
                                  depositor: user.ms_id,
                                  institution_code: ['DEF'],
                                  can_submit_remote_files: "No",
                                  allowed_remote_source: "www.morphosource.org") }

      let(:params1) { { u: "https://www.morphosource.org/banner_image.png", o: org.id } }
      let(:params2) { { u: "https://www.notallowed.org/banner_image.png", o: org.id } }

      before do
        remote_file_submitters.users << depositor
        remote_file_submitters.save
        sign_in depositor
      end

      context 'org cannot submit remote files' do
        it 'returns error' do
          post :validate_remote_file_ajax, params: params2, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

      context 'domain not allowed, with organization member permissions' do
        before do
          org.can_submit_remote_files = "Yes"
          org.save
          org.create_collection_groups
          org.depositors << depositor
          org.depositors_group.save
        end
        it 'returns error' do
          post :validate_remote_file_ajax, params: params2, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

      context 'domain allowed, without organization member permissions' do
        before do
          org.can_submit_remote_files = "Yes"
          org.save
        end
        it 'returns success' do
          post :validate_remote_file_ajax, params: params1, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"error",
            "http_code"=>"",
            "message"=>"The path is invalid or not allowed.  Please make sure you have the permissions and the domain is allowed.",
            "resp_file_ext"=>""
          )
        end
      end

      context 'domain allowed, with organization member permissions' do
        before do
          org.can_submit_remote_files = "Yes"
          org.save
          org.create_collection_groups
          org.depositors << depositor
          org.depositors_group.save
        end
        it 'returns success' do
          post :validate_remote_file_ajax, params: params1, xhr: true
          expect(JSON.parse(response.body)).to include_json(
            "status"=>"success",
            "http_code"=>200,
            "message"=>"",
            "resp_file_ext"=>".png"
          )
        end
      end
    end

  end

  describe '#organization_default_media_fields' do
    context 'with no organization information' do
      let(:form_params) { {
        parent_media_list: [],
        organization_id: nil,
        biological_specimen_id: nil,
        cho_id: nil
      } }

      it 'returns JSON error response' do
        post :organization_default_media_fields, params: form_params

        expect(JSON.parse(response.body)).to include_json(
          status: 'FAIL',
          message: 'Organization does not exist',
          default_fields: {},
          organization_alert_message: '',
          organization_title: ''
        )
      end
    end

    context 'with organization information' do
      let(:form_params) { {
        organization_id: '012345678'
      }}

      let(:organization) { Organization.new(
        title: ['Test Title'],
        download_reviewer: ['012345'],
        agreement_uri: ['http://agreement.uri'],
        license: ['CC0'],
        rights_statement: ['In Copyright'],
        permits_commercial_use: ['CommercialUsePermitted'],
        permits_3d_use: ['3DPrintingProhibited'],
        rights_holder: ['Name: Fname, Type: Copyright'],
        download_permission: ['restricted_download'],
        morphosource_use_agreement_type: ['Permissive'],
        required_archival_of_published_derivatives: ['EncouragedButNotRequired'],
        preview_mode: ['Interactive/Embeddable']
      ) }

      before do
        organization.save!
      end

      it 'returns JSON organization response' do
        allow(subject).to receive(:format_reviewers_select2).and_return([ { id: 012345, user_key: '012345', text: 'email@email.com' } ])
        allow(subject).to receive(:find_ancestor_organization).and_return(organization)

        post :organization_default_media_fields, params: form_params

        expect(JSON.parse(response.body)).to include_json(
          status: 'OK',
          message: 'Organization default permission settings retrieved',
          default_fields: {
          'download_reviewer': [ { id: 012345, user_key: '012345', text: 'email@email.com' } ],
          'agreement_uri': ['http://agreement.uri'],
          'license': ['CC0'],
          'rights_statement': ['In Copyright'],
          'permits_commercial_use': ['CommercialUsePermitted'],
          'permits_3d_use': ['3DPrintingProhibited'],
          'rights_holder': ['Name: Fname, Type: Copyright'],
          'morphosource_use_agreement_type': ['Permissive'],
          'required_archival_of_published_derivatives': ['EncouragedButNotRequired'],
          'preview_mode': ['Interactive/Embeddable']
          },
          organization_alert_message: 'This value has been suggested by Test Title',
          organization_title: ['Test Title']
        )
      end
    end
  end

  describe '#save_data' do
    let(:form_params) { { submission: { 'raw_or_derived_media' => 'raw' } } }

    it 'should save params to session variable' do
      session[:submission] = {}
      post :save_data, params: form_params, xhr: true

      expect(response).to have_http_status(:success)
      expect(session[:submission]).to eq( { 'raw_or_derived_media' => 'raw' } )
    end
  end

  describe '#create' do
    describe 'when provided with correct params' do
      form_params = [
        { work: 'taxonomy_resource', params:
          { taxonomy_resource: { title: ['Test Title'] } }
        },
        { work: 'biological_specimen', params:
          { biological_specimen: { title: ['Test Title'] } }
        },
        { work: 'cultural_heritage_object', params:
          { cultural_heritage_object: { title: ['Test Title'] } }
        },
        { work: 'imaging_event_resource', params:
          { imaging_event_resource: { title: ['Test Title'] },
            submission: {
              biological_specimen_or_cultural_heritage_object: 'bso',
              biological_specimen_id: '012345678',
              device_id: '012345678'
            }
          }
        },
        { work: 'processing_event', params:
          { processing_event: { title: ['Test Title'] },
            submission: {
              parent_media_not_in_ms: true,
              imaging_event_id: '012345678'
            }
          }
        },
        { work: 'media', params:
          { media: { title: ['Test Title'] },
            submission: {
              raw_or_derived_media: 'raw',
              imaging_event_id: '012345678'
            }
          }
        }
      ]

      form_params.each do |fp|
        it "tries to create #{fp[:work]} work" do
          session[:submission] = {}
          allow(subject).to receive(:assign_model_params_parents).and_return({ 'title' => ['Test Title'], 'visibility' =>
          'restricted_download' })
          expect(subject).to receive(:create_work)
          post :create, params: fp[:params]
        end
      end
    end

    describe 'with a record selected from a specimen record source' do
      let(:gbif) { Morphosource::SpecimenSources::GbifSource.new }
      let(:idigbio) { Morphosource::SpecimenSources::IDigBioSource.new }
      let(:idigbio_record) do
        Morphosource::SpecimenSources::Record.new(
          source: idigbio, id: 'uuid-1', dataset_id: 'rs-1', occurrence_id: 'urn:catalog:X:Y:12345',
          specimen_params: { 'idigbio_uuid' => 'uuid-1', 'idigbio_recordset_id' => 'rs-1', 'remote_source' => 'idigbio' },
          provider_taxonomy_params: {}, raw: {}
        )
      end
      let(:gbif_record) do
        Morphosource::SpecimenSources::Record.new(
          source: gbif, id: '42', dataset_id: 'ds-1', occurrence_id: 'urn:catalog:X:Y:12345',
          specimen_params: { 'gbif_occurrence_key' => '42', 'remote_source' => 'gbif', 'catalog_number' => '12345' },
          provider_taxonomy_params: {}, raw: {}
        )
      end
      let(:linker) do
        instance_double(Morphosource::SpecimenSources::TaxonomyLinker, canonical_taxonomy_id: nil,
                                                                       taxonomy_id_array: [], taxonomy_params_array: [])
      end
      let(:sources) { [gbif, idigbio] }
      let(:resolver) { instance_double(Morphosource::SpecimenSources::Resolver, sources: sources) }
      let(:specimen_params) { {} }

      before do
        session[:submission] = {}
        allow(Morphosource::SpecimenSources::Resolver).to receive(:new).and_return(resolver)
        allow(Morphosource::SpecimenSources::TaxonomyLinker).to receive(:call).and_return(linker)
        # Capture the specimen params create builds from the remote record, without creating works
        allow(subject).to receive(:create_work_if_needed) do |work, request_params|
          specimen_params.merge!(request_params[:biological_specimen].to_unsafe_h) if work == 'biological_specimen'
        end
      end

      def create_with(source, id)
        post :create, params: { biological_specimen: { title: ['Test Title'] },
                                submission: { remote_record_source: source, remote_record_id: id } }
      end

      context 'from the highest-priority source' do
        it 'imports the selected record without resolving its occurrence ID again' do
          allow(resolver).to receive(:find_by_id).with('gbif', '42').and_return(gbif_record)
          expect(resolver).not_to receive(:find_by_occurrence_id)
          create_with('gbif', '42')
          expect(Morphosource::SpecimenSources::TaxonomyLinker).to have_received(:call).with(gbif_record.taxonomy_param_sets)
          expect(specimen_params).to include('gbif_occurrence_key' => '42', 'remote_source' => 'gbif')
          expect(specimen_params).not_to have_key('idigbio_uuid')
        end
      end

      context 'from a lower-priority source' do
        before do
          allow(resolver).to receive(:find_by_id).with('idigbio', 'uuid-1').and_return(idigbio_record)
        end

        it 'imports the higher-priority record for the occurrence, keeping the selected record IDs' do
          expect(resolver).to receive(:find_by_occurrence_id).with('urn:catalog:X:Y:12345')
            .and_return(Morphosource::SpecimenSources::Resolver::Result.new(status: :found, record: gbif_record, candidates: [gbif_record]))
          create_with('idigbio', 'uuid-1')
          expect(Morphosource::SpecimenSources::TaxonomyLinker).to have_received(:call).with(gbif_record.taxonomy_param_sets)
          expect(specimen_params).to include(
            'gbif_occurrence_key' => '42', 'remote_source' => 'gbif', 'idigbio_uuid' => 'uuid-1', 'idigbio_recordset_id' => 'rs-1'
          )
        end

        it 'imports the selected record when no higher-priority source has the occurrence' do
          allow(resolver).to receive(:find_by_occurrence_id)
            .and_return(Morphosource::SpecimenSources::Resolver::Result.new(status: :not_found, candidates: []))
          create_with('idigbio', 'uuid-1')
          expect(Morphosource::SpecimenSources::TaxonomyLinker).to have_received(:call).with(idigbio_record.taxonomy_param_sets)
          expect(specimen_params).to include('idigbio_uuid' => 'uuid-1', 'remote_source' => 'idigbio')
        end
      end

      context 'when the selected record cannot be retrieved' do
        before do
          allow(resolver).to receive(:find_by_id).with('gbif', '42').and_return(nil)
          allow(Rails.logger).to receive(:error)
        end

        it 'alerts the user and logs that the specimen was created without its details' do
          create_with('gbif', '42')
          expect(controller.alert_message).to include("couldn't retrieve the GBIF record you selected")
          expect(Rails.logger).to have_received(:error).with(/GBIF record 42 couldn't be retrieved/)
        end
      end

      it 'does not alert when the selected record is retrieved' do
        allow(resolver).to receive(:find_by_id).with('gbif', '42').and_return(gbif_record)
        create_with('gbif', '42')
        expect(controller.alert_message).to be_nil
      end

      it 'ignores a selection from an unknown source' do
        expect(Morphosource::SpecimenSources::Resolver).not_to receive(:new)
        create_with('nope', '1')
      end
    end

    describe 'when not provided with correct params' do
      let(:form_params) { { } }

      it 'does not try to create work' do
        expect(subject).not_to receive(:create_work)
        post :create, params: form_params
      end
    end

    it 'calls reindex_catalog_works' do
      expect(subject).to receive(:reindex_catalog_works)
      post :create, params: {}
    end
  end

  describe '#finalize_model_params' do
    before do
      session[:submission] = {}
      subject.instance_variable_set(:@submission, submission)
    end

    context 'imaging_event_resource with biological specimen' do
      let(:submission) { Submission.new(
        biological_specimen_or_cultural_heritage_object: 'bso',
        biological_specimen_id: 'bso123',
        device_id: 'dev456'
      ) }

      it 'merges physical_object_id from biological_specimen_id and device_id' do
        result = subject.send(:finalize_model_params, 'imaging_event_resource', { title: ['Test'] })
        expect(result[:physical_object_id]).to eq(['bso123'])
        expect(result[:device_id]).to eq(['dev456'])
      end
    end

    context 'imaging_event_resource with cultural heritage object' do
      let(:submission) { Submission.new(
        biological_specimen_or_cultural_heritage_object: 'cho',
        cultural_heritage_object_id: 'cho789',
        device_id: 'dev456'
      ) }

      it 'merges physical_object_id from cultural_heritage_object_id and device_id' do
        result = subject.send(:finalize_model_params, 'imaging_event_resource', { title: ['Test'] })
        expect(result[:physical_object_id]).to eq(['cho789'])
        expect(result[:device_id]).to eq(['dev456'])
      end
    end

    context 'imaging_event_resource missing biological_specimen_id' do
      let(:submission) { Submission.new(
        biological_specimen_or_cultural_heritage_object: 'bso',
        biological_specimen_id: nil,
        device_id: 'dev456'
      ) }

      it 'raises an error' do
        expect {
          subject.send(:finalize_model_params, 'imaging_event_resource', { title: ['Test'] })
        }.to raise_error(StandardError, /no biological specimen id/)
      end
    end

    context 'imaging_event_resource missing device_id' do
      let(:submission) { Submission.new(
        biological_specimen_or_cultural_heritage_object: 'bso',
        biological_specimen_id: 'bso123',
        device_id: nil
      ) }

      it 'raises an error' do
        expect {
          subject.send(:finalize_model_params, 'imaging_event_resource', { title: ['Test'] })
        }.to raise_error(StandardError, /no device id/)
      end
    end

    context 'processing_event with parent_media_not_in_ms and a Valkyrie ImagingEventResource parent' do
      let(:submission) { Submission.new(
        parent_media_not_in_ms: true,
        imaging_event_id: 'ie-resource-id'
      ) }

      before do
        allow(subject).to receive(:valkyrie_imaging_event?).with('ie-resource-id').and_return(true)
      end

      it 'sets imaging_event_id on the params' do
        result = subject.send(:finalize_model_params, 'processing_event', { title: ['Test'] })
        expect(result[:imaging_event_id]).to eq('ie-resource-id')
      end

      it 'does not call assign_model_params_parents' do
        expect(subject).not_to receive(:assign_model_params_parents)
        subject.send(:finalize_model_params, 'processing_event', { title: ['Test'] })
      end
    end

    context 'processing_event with parent_media_not_in_ms and an AF ImagingEvent parent' do
      let(:submission) { Submission.new(
        parent_media_not_in_ms: true,
        imaging_event_id: 'ie-af-id'
      ) }

      before do
        allow(subject).to receive(:valkyrie_imaging_event?).with('ie-af-id').and_return(false)
        allow(subject).to receive(:assign_model_params_parents).and_return({})
      end

      it 'calls assign_model_params_parents with the imaging_event_id' do
        expect(subject).to receive(:assign_model_params_parents)
          .with({ title: ['Test'] }, ['ie-af-id'])
        subject.send(:finalize_model_params, 'processing_event', { title: ['Test'] })
      end
    end

    context 'processing_event with parent_media_list' do
      let(:submission) { Submission.new(
        parent_media_not_in_ms: false,
        parent_media_list: 'pe1,pe2'
      ) }

      before do
        allow(subject).to receive(:assign_model_params_parents).and_return({})
      end

      it 'calls assign_model_params_parents with the parsed parent list' do
        expect(subject).to receive(:assign_model_params_parents)
          .with({ title: ['Test'] }, ['pe1', 'pe2'])
        subject.send(:finalize_model_params, 'processing_event', { title: ['Test'] })
      end
    end

    context 'processing_event with no parents' do
      let(:submission) { Submission.new(
        parent_media_not_in_ms: false,
        parent_media_list: nil
      ) }

      it 'does not call assign_model_params_parents' do
        expect(subject).not_to receive(:assign_model_params_parents)
        subject.send(:finalize_model_params, 'processing_event', { title: ['Test'] })
      end
    end
  end

  describe '#valkyrie_imaging_event?' do
    before { session[:submission] = {} }

    context 'when id is blank' do
      it 'returns false for nil' do
        expect(subject.send(:valkyrie_imaging_event?, nil)).to be false
      end

      it 'returns false for empty string' do
        expect(subject.send(:valkyrie_imaging_event?, '')).to be false
      end
    end

    context 'when the query service returns an ImagingEventResource' do
      let(:ie_resource) { ImagingEventResource.new }

      before do
        allow(Hyrax.query_service).to receive(:find_by)
          .with(id: Valkyrie::ID.new('ie-resource-id'))
          .and_return(ie_resource)
      end

      it 'returns true' do
        expect(subject.send(:valkyrie_imaging_event?, 'ie-resource-id')).to be true
      end
    end

    context 'when the query service returns a non-ImagingEventResource' do
      let(:af_ie) { instance_double(ImagingEvent) }

      before do
        allow(Hyrax.query_service).to receive(:find_by)
          .with(id: Valkyrie::ID.new('ie-af-id'))
          .and_return(af_ie)
      end

      it 'returns false' do
        expect(subject.send(:valkyrie_imaging_event?, 'ie-af-id')).to be false
      end
    end

    context 'when the query service raises ObjectNotFoundError' do
      before do
        allow(Hyrax.query_service).to receive(:find_by)
          .and_raise(Valkyrie::Persistence::ObjectNotFoundError)
      end

      it 'returns false' do
        expect(subject.send(:valkyrie_imaging_event?, 'nonexistent-id')).to be false
      end
    end
  end

  describe '#to_id' do
    it 'strips _resource suffix and appends _id' do
      expect(subject.send(:to_id, 'imaging_event_resource')).to eq('imaging_event_id')
    end

    it 'appends _id for non-resource works' do
      expect(subject.send(:to_id, 'media')).to eq('media_id')
      expect(subject.send(:to_id, 'biological_specimen')).to eq('biological_specimen_id')
    end
  end

  describe '#reindex_catalog_works' do
    let(:submission)    { double('Submission', media_id: media.id) }

    let(:media)         { Media.create(title: ['New Media']) }
    let(:old_m_solr)    { SolrDocument.find(media.id) }
    let(:new_m_solr)    { SolrDocument.find(media.id) }

    let(:organization)  { Organization.create(title: ['Organization'] ) }

    let(:specimen)      { BiologicalSpecimen.create(title: ['Specimen'], vouchered: ['Yes'], organization_id: [organization.id]) }
    let(:old_s_solr)    { SolrDocument.find(specimen.id) }
    let(:new_s_solr)    { SolrDocument.find(specimen.id) }

    let(:device)        { FactoryBot.valkyrie_create(:device_resource, title: ['test device'], modality: ['Photogrammetry']) }

    let(:imaging_event) { ImagingEvent.create(title: ['Imaging Event'], device_id: [device.id.to_s], physical_object_id: [specimen.id], ie_modality: device.modality) }

    let(:old_solr_docs) { [old_m_solr, old_s_solr] }

    before do
      imaging_event.members << media
      [specimen, imaging_event].each(&:save)
      subject.instance_variable_set(:@submission, submission)
    end

    it 'reindexes each catalog work' do
      old_solr_docs
      subject.send(:reindex_catalog_works)
      expect(old_m_solr['_version_']).not_to eq(new_m_solr['_version'])
      expect(old_s_solr['_version_']).not_to eq(new_s_solr['_version'])
    end
  end
end
