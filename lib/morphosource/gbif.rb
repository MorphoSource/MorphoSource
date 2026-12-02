# frozen_string_literal: true

require 'rest-client'
require 'json'

module Morphosource
  # Methods for searching the GBIF API
  # https://www.gbif.org/developer/summary
  module Gbif
    extend ActiveSupport::Autoload
    # include JSend responses
    include Morphosource::Jsend

    API_ENDPOINT = 'https://api.gbif.org/v1'
    DEFAULT_TIMEOUT = 15
    # seconds to wait before each retry after a 429 (GBIF rate limit); measured on dev, GBIF's throttle
    # window needs roughly 14s to clear, so a single short retry never succeeds
    RATE_LIMIT_RETRY_DELAYS = [2, 4, 8].freeze
    ::RestClient.log = Rails.logger

    def self.search(name, dataset_key, limit = 3)
      request_url = "#{API_ENDPOINT}/species"
      params = { name: name, datasetKey: dataset_key, limit: limit }
      search_gbif(request_url, params)
    end

    def self.view(key, scope = 'species')
      request_url = "#{API_ENDPOINT}/#{scope}/#{key}"
      search_gbif(request_url)
    end

    # retry_rate_limits: false fails fast on a 429, for interactive requests that shouldn't wait out GBIF's throttle
    def self.occurrence_search(params, timeout: DEFAULT_TIMEOUT, retry_rate_limits: true)
      search_gbif("#{API_ENDPOINT}/occurrence/search", params, timeout: timeout, retry_rate_limits: retry_rate_limits)
    end

    def self.occurrence(key, timeout: DEFAULT_TIMEOUT)
      search_gbif("#{API_ENDPOINT}/occurrence/#{key}", {}, timeout: timeout)
    end

    # Darwin Core values as published, keyed by term URI
    def self.occurrence_verbatim(key, timeout: DEFAULT_TIMEOUT)
      search_gbif("#{API_ENDPOINT}/occurrence/#{key}/verbatim", {}, timeout: timeout)
    end

    def self.search_gbif(request_url, params = {}, timeout: DEFAULT_TIMEOUT, retry_rate_limits: true)
      response = execute_request(request_url, params, timeout, retry_rate_limits: retry_rate_limits)
      process_response(response)
    rescue RestClient::BadRequest => e
      RestClient.log.error("GBIF returned #{e.message} for #{request_url}")
      jsend_fail({ 'message' => e.message, 'request_url' => request_url, 'params' => params })
    rescue StandardError => e
      RestClient.log.error("GBIF returned #{e.message} for #{request_url}")
      jsend_error(e)
    end

    def self.execute_request(request_url, params, timeout = DEFAULT_TIMEOUT, retry_rate_limits: true)
      attempt = 0
      begin
        RestClient::Request.execute(method: 'get',
                                    url: request_url,
                                    headers: { params: params },
                                    timeout: timeout)
      rescue RestClient::TooManyRequests
        raise unless retry_rate_limits

        delay = RATE_LIMIT_RETRY_DELAYS[attempt]
        if delay.nil?
          RestClient.log.error("GBIF rate limited #{request_url} through #{RATE_LIMIT_RETRY_DELAYS.size} retries, giving up")
          raise
        end
        RestClient.log.warn("GBIF rate limited #{request_url}, retrying in #{delay}s")
        attempt += 1
        sleep delay
        retry
      end
    end

    def self.process_response(response)
      return jsend_fail("Response code: #{response.code}") unless response.code == 200

      data = parse_response(response)
      jsend_success(data)
    rescue  StandardError => e
      jsend_error(e, 'Response.body parsing failed.')
    end

    def self.parse_response(response)
      force_encoding(response)
      json = JSON.parse(response.body)
      json['results'] || json
    end

    def self.force_encoding(response)
      response.body.force_encoding('utf-8').to_json({ content_type: :json, accept: :json })
    end

    def self.dataset_key
      'd7dddbf4-2cf0-4f39-9b2a-bb099caae36c'
    end
  end
end
