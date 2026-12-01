# View helpers for the submission physical object search. Biological specimens are searched in MorphoSource
# and the configured specimen record sources (GBIF, iDigBio, ...); cultural heritage objects in MorphoSource only.
module PhysicalObjectSearchHelper
  # Search form fields for each physical object type: the submission attribute prefix, and rows of fields
  # (each row is split into equal columns, with an "and/or" divider between rows)
  PHYSICAL_OBJECT_SEARCH_FORMS = {
    'bso' => {
      prefix: 'biospec_search',
      rows: [%w[occurrence_id], %w[institution_code collection_code catalog_number], %w[taxonomy_genus taxonomy_species]],
      new_object_label: 'morphosource.submission.new_specimen'
    },
    'cho' => {
      prefix: 'cultural_heritage_object_search',
      rows: [%w[occurrence_id], %w[institution_code collection_code catalog_number], %w[short_title]],
      new_object_label: 'morphosource.submission.new_object'
    }
  }.freeze

  def physical_object_search_form(po_type)
    PHYSICAL_OBJECT_SEARCH_FORMS.fetch(po_type)
  end

  # What the search covers, e.g. "MorphoSource, GBIF, and iDigBio"; specimen record sources only hold specimens
  def physical_object_search_scope(po_type)
    labels = po_type == 'bso' ? Morphosource::SpecimenSources.configured.map(&:label) : []
    (['MorphoSource'] + labels).to_sentence
  rescue KeyError
    'MorphoSource'
  end

  # e.g. "GBIF and iDigBio"
  def specimen_source_labels(sources)
    sources.map(&:label).to_sentence
  end

  def specimen_source_badge(source_key, label)
    content_tag(:span, label, class: "specimen-source-badge specimen-source-badge-#{source_key.to_s.parameterize}")
  end

  # e.g. "MVZ · Ornithology"
  def specimen_hit_codes(hit)
    [hit.institution_code, hit.collection_code].compact.join(' · ')
  end

  # A link to a source's public page, or the same content as plain text when the source has none (e.g. iDigBio,
  # whose record pages are gone; see Base#record_url)
  def specimen_source_link(url, **options, &block)
    return content_tag(:span, options, &block) if url.blank?
    link_to(url, target: '_blank', rel: 'noopener', **options, &block)
  end

  # [label, url] for each specimen record source a MorphoSource specimen is linked to, e.g. [["GBIF", "https://..."]];
  # url is nil when the source has no public record page
  def specimen_source_links(doc)
    BiologicalSpecimen::REMOTE_RECORD_ID_FIELDS.filter_map do |source_key, (record_id_field, _dataset_field)|
      next unless Morphosource::SpecimenSources.known?(source_key)
      record_id = Array(doc["#{record_id_field}_tesim"]).first
      next if record_id.blank?
      source = Morphosource::SpecimenSources.for(source_key)
      [source.label, source.record_url(record_id)]
    end
  end
end
