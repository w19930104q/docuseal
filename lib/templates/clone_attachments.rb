# frozen_string_literal: true

module Templates
  module CloneAttachments
    module_function

    def call(template:, original_template:, documents: [], excluded_attachment_uuids: [], save: true)
      schema_uuids_replacements = {}

      template.schema.each_with_index do |schema_item, index|
        next if excluded_attachment_uuids.include?(schema_item['attachment_uuid'])

        new_schema_item_uuid = SecureRandom.uuid

        schema_uuids_replacements[schema_item['attachment_uuid']] = new_schema_item_uuid
        schema_item['attachment_uuid'] = new_schema_item_uuid

        new_name = documents&.dig(index, 'name')

        schema_item['name'] = new_name if new_name.present?
      end

      template.fields.each do |field|
        next if field['areas'].blank?

        field['areas'].each do |area|
          new_attachment_uuid = schema_uuids_replacements[area['attachment_uuid']]
          area['attachment_uuid'] = new_attachment_uuid if new_attachment_uuid
        end
      end

      attachments =
        original_template.schema_documents.filter_map do |document|
          new_attachment_uuid = schema_uuids_replacements[document.uuid]

          next unless new_attachment_uuid

          blob_data = document.blob.download

          sha256 = Base64.urlsafe_encode64(Digest::SHA256.digest(blob_data))

          new_blob = ActiveStorage::Blob.create_and_upload!(
            io: StringIO.new(blob_data),
            filename: document.blob.filename.to_s,
            content_type: document.blob.content_type,
            metadata: document.blob.metadata.deep_dup.merge(sha256:)
          )

          new_document =
            template.documents_attachments.new(uuid: new_attachment_uuid, blob_id: new_blob.id)

          generate_previews(new_document, blob_data, new_blob.content_type)

          maybe_clone_dynamic_document(template, original_template, new_document, document)

          new_document
        end

      template.save! if save

      attachments
    end

    def generate_previews(document, data, content_type)
      if content_type == ProcessDocument::PDF_CONTENT_TYPE
        doc = Pdfium::Document.open_bytes(data)
        ProcessDocument.call(document, data, extract_fields: false, doc:)
      elsif content_type&.include?('image')
        ProcessDocument.call(document, data, extract_fields: false)
      end
    ensure
      doc&.close
    end

    def maybe_clone_dynamic_document(template, original_template, document, original_document)
      schema_item = original_template.schema.find { |e| e['attachment_uuid'] == original_document.uuid }

      return unless schema_item
      return unless schema_item['dynamic']

      dynamic_document = original_template.dynamic_documents.find { |e| e.uuid == original_document.uuid }

      return unless dynamic_document

      new_dynamic_document = template.dynamic_documents.new(
        uuid: document.uuid,
        body: dynamic_document.body,
        head: dynamic_document.head
      )

      dynamic_document.attachments_attachments.each do |attachment|
        attachment_data = attachment.blob.download

        new_blob = ActiveStorage::Blob.create_and_upload!(
          io: StringIO.new(attachment_data),
          filename: attachment.blob.filename.to_s,
          content_type: attachment.blob.content_type,
          metadata: attachment.blob.metadata.deep_dup
        )

        new_dynamic_document.attachments_attachments.new(
          uuid: attachment.uuid,
          blob_id: new_blob.id
        )
      end

      new_dynamic_document
    end

  end
end
