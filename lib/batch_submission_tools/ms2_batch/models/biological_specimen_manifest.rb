module BatchSubmissionTools
  module Ms2Batch
    module Models
      # Takes initial biological specimen attrs and matches to existing, imports from a remote source, or creates new attributes to work creation
      class BiologicalSpecimenManifest
        attr_accessor :initial_attrs, :depositor, :on_behalf_of, :organization_id
        attr_accessor :id, :work, :work_imported, :attrs, :imported_taxonomy_param_sets
        attr_accessor :occurrence_id, :idigbio_uuid, :institution_code, :collection_code, :catalog_number

        def initialize(initial_attrs: {}, depositor: nil, on_behalf_of: nil, organization_id: nil, id: nil, attrs: {}, work_imported: false, **kwargs)
          @initial_attrs = initial_attrs
          @depositor = depositor
          @on_behalf_of = on_behalf_of
          @organization_id = organization_id
          @id = initial_attrs[:ms_id]&.first || id
          @work = work
          @work_imported = work_imported
          @attrs = attrs

          # match, import, or create BSO
          if attrs.present?
            @occurrence_id = @attrs[:occurrence_id]&.first || @attrs['occurrence_id']
            @institution_code = @attrs[:institution_code]&.first || @attrs['institution_code']
            @collection_code = @attrs[:collection_code]&.first || @attrs['collection_code']
            @catalog_number = @attrs[:catalog_number]&.first || @attrs['catalog_number']
          elsif work.present?
            @id = work.id
            @work_imported = false
            @occurrence_id = work.occurrence_id&.first
            @idigbio_uuid = work.idigbio_uuid&.first
            @institution_code = work.institution_code&.first
            @collection_code = work.collection_code&.first
            @catalog_number = work.catalog_number&.first
          elsif initial_attrs[:occurrence_id].present? && (imported_attrs = import_work).present?
            @attrs = imported_attrs.merge( 
              organization_id: [@organization_id],
              depositor: @depositor,
              on_behalf_of: @on_behalf_of,
              description: description(imported_attrs),
              idigbio_link_origin: ["user"]
            )
            @work_imported = true
            @occurrence_id = @attrs['occurrence_id']
            @institution_code = @attrs['institution_code']
            @collection_code = @attrs['collection_code']
            @catalog_number = @attrs['catalog_number']
          elsif !attrs.present? && initial_attrs.present?
            @attrs = create_new_attributes.merge( 
              organization_id: [@organization_id],
              depositor: @depositor,
              on_behalf_of: @on_behalf_of,
              description: description(initial_attrs)
            )
            @work_imported = false
            @occurrence_id = @attrs[:occurrence_id]&.first
            @institution_code = @attrs[:institution_code]&.first
            @collection_code = @attrs[:collection_code]&.first
            @catalog_number = @attrs[:catalog_number]&.first
          end
        end

        def description(attributes)
          if attributes[:description].present?
            attributes[:description].first.to_s + "\r\n\r\n" + description_text
          else
            description_text
          end
        end

        def description_text
          'Record created by batch submission.'
        end

        def work
          # if specimen ms_id exists, get the object and ignore other BSO columns (occur id, coll code, catalog num, etc) 
          @work ||=
            if (
                id.present? && 
                ::BiologicalSpecimen.exists?(id)
              )
              ::BiologicalSpecimen.find(id)
            else
              self.class.find_existing(initial_attrs)
            end

        end

        # Existing specimen a batch row without an ms_id is matched to; shared with BatchFileValidator.
        # @param [Hash] initial_attrs - the row's biological_specimen values (arrays of strings)
        # @return [BiologicalSpecimen, nil]
        def self.find_existing(initial_attrs)
          if initial_attrs[:occurrence_id].present?
            # if OID is specified but no BSO matches it, there is no need to look up by darwin core triplets
            ::BiologicalSpecimen.where(occurrence_id: initial_attrs[:occurrence_id].to_s).first
          elsif initial_attrs[:catalog_number].present?
            ::BiologicalSpecimen.where(
              catalog_number: initial_attrs[:catalog_number].to_s,
              collection_code: initial_attrs[:collection_code].to_s,
              institution_code: initial_attrs[:institution_code].to_s
            ).first
          end
        end

        def import_work
          result = ::Morphosource::SpecimenSources::Resolver
            .new(organization_id: organization_id)
            .find_by_occurrence_id(initial_attrs[:occurrence_id])
          return {} unless result.found?

          @imported_taxonomy_param_sets = result.record.taxonomy_param_sets
          result.record.specimen_params
        end

        def create_new_attributes
          ::BatchSubmissionsImporter::Factory::BiologicalSpecimenFactory.new(
            initial_attrs.except(:id)
          ).create_attributes
        end

        def to_h
          instance_values.symbolize_keys.except(:work)
        end
      end
    end
  end
end