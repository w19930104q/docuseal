# frozen_string_literal: true

require 'digest'

module SendWebhookRequest
  USER_AGENT = 'DocuSeal.com Webhook'

  LOCALHOSTS = DownloadUtils::LOCALHOSTS

  MANUAL_ATTEMPT = 99_999

  HttpsError = Class.new(StandardError)
  LocalhostError = Class.new(StandardError)

  WEBHOOK_EVENT_UUID_NAMESPACE = "\xB5\x9D\x9F\xF7\x96\x71G\xE9\xA6\x1B\xD2\xCD\x00\x7C\x56\x94"

  WEBHOOK_EVENT_TYPE_TO_SUBMISSION_EVENT = {
    'form.completed' => 'webhook_form_completed',
    'submission.completed' => 'webhook_submission_completed'
  }.freeze

  module_function

  def call(webhook_url, event_uuid:, event_type:, record:, data:, attempt: 0)
    uri = parse_uri(webhook_url.url)

    if Docuseal.multitenant?
      raise HttpsError, 'Only HTTPS is allowed.' if (uri.scheme != 'https' || [443, nil].exclude?(uri.port)) &&
                                                    !AccountConfig.exists?(key: :allow_http,
                                                                           account_id: webhook_url.account_id)
      raise LocalhostError, "Can't send to localhost." if uri.host.in?(LOCALHOSTS)
    end

    webhook_event = create_webhook_event(webhook_url, event_uuid:, event_type:, record:)

    return if webhook_event&.status == 'success'

    response = Faraday.post(uri) do |req|
      req.headers['Content-Type'] = 'application/json'
      req.headers['User-Agent'] = USER_AGENT
      req.headers.merge!(webhook_url.secret.to_h) if webhook_url.secret.present?

      req.body = {
        event_type: event_type,
        timestamp: webhook_event&.created_at || Time.current,
        data: data
      }.to_json

      if req.headers['X-Docuseal-Signature'].blank?
        req.headers['X-Docuseal-Signature'] = WebhookUrls::Signatures.sign(webhook_url.hmac_secret, body: req.body)
      end

      req.options.read_timeout = 15
      req.options.open_timeout = 8
    end

    handle_response(webhook_event, response:, attempt:)
  rescue Faraday::SSLError, Faraday::TimeoutError, Faraday::ConnectionFailed => e
    handle_error(webhook_event, attempt:, error_message: e.class.name.split('::').last)
  rescue Faraday::Error => e
    handle_error(webhook_event, attempt:, error_message: e.message&.truncate(100))
  end

  def parse_uri(url)
    URI(url)
  rescue URI::Error
    Addressable::URI.parse(url).normalize
  end

  def create_webhook_event(webhook_url, event_uuid:, event_type:, record:)
    return if event_uuid.blank?

    WebhookEvent.create_with(
      event_type:,
      record:,
      account_id: webhook_url.account_id,
      status: 'pending'
    ).find_or_create_by!(webhook_url:, uuid: event_uuid)
  end

  def handle_response(webhook_event, response:, attempt:)
    return response unless webhook_event

    is_error = response.status.to_i >= 400

    WebhookAttempt.create!(
      webhook_event:,
      response_body: is_error ? response.body&.truncate(100) : nil,
      response_status_code: response.status,
      attempt:
    )

    webhook_event.update!(status: is_error ? 'error' : 'success')

    record_webhook_submission_event(webhook_event, response.status, is_error, attempt)

    response
  rescue StandardError
    raise if Rails.env.local?

    nil
  end

  def handle_error(webhook_event, error_message:, attempt:)
    return unless webhook_event

    WebhookAttempt.create!(
      webhook_event:,
      response_body: error_message,
      response_status_code: 0,
      attempt:
    )

    webhook_event.update!(status: 'error')

    record_webhook_submission_event(webhook_event, 0, true, attempt)

    nil
  rescue StandardError
    raise if Rails.env.local?

    nil
  end

  def record_webhook_submission_event(webhook_event, status_code, is_error, attempt)
    event_type = WEBHOOK_EVENT_TYPE_TO_SUBMISSION_EVENT[webhook_event.event_type]
    return unless event_type

    record = webhook_event.record

    submission_event_attrs = {
      event_type:,
      event_timestamp: Time.current,
      data: {
        webhook_event_uuid: webhook_event.uuid,
        webhook_url_id: webhook_event.webhook_url_id,
        attempt:,
        status: is_error ? 'error' : 'success',
        status_code:
      }.compact_blank
    }

    if record.is_a?(Submitter)
      SubmissionEvent.create!(submitter: record, **submission_event_attrs)
    elsif record.is_a?(Submission)
      SubmissionEvent.create!(submission: record, **submission_event_attrs)
    end
  rescue StandardError
    raise if Rails.env.local?

    nil
  end

  def derive_event_uuid(submitter_id, submission_id, webhook_url_id, event_type)
    key = [event_type, webhook_url_id, submitter_id || submission_id].compact.join(':')

    hash = Digest::SHA256.digest(WEBHOOK_EVENT_UUID_NAMESPACE + key)

    hash.setbyte(6, (hash.getbyte(6) & 0x0f) | 0x50)
    hash.setbyte(8, (hash.getbyte(8) & 0x3f) | 0x80)

    [
      hash[0..3].unpack1('H*'),
      hash[4..5].unpack1('H*'),
      hash[6..7].unpack1('H*'),
      hash[8..9].unpack1('H*'),
      hash[10..15].unpack1('H*')
    ].join('-')
  end
end
