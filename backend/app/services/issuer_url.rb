# frozen_string_literal: true

require "uri"

# Shared URL normalization for JWT issuers and HTTP origins.
module IssuerUrl
  class << self
    def normalize_issuer(raw)
      value = raw.to_s.strip
      return nil if value.blank?

      uri = URI.parse(value)
      return nil unless %w[http https].include?(uri.scheme&.downcase) && uri.host.present?

      scheme = uri.scheme.downcase
      host = uri.host.downcase
      port = default_port?(scheme, uri.port) ? nil : uri.port
      path = uri.path.to_s.sub(%r{/+\z}, "")

      origin = +"#{scheme}://#{host}"
      origin << ":#{port}" if port
      origin << path unless path.empty?
      origin
    rescue URI::InvalidURIError
      nil
    end

    def normalize_origin(raw)
      value = raw.to_s.strip
      return nil if value.blank?

      uri = URI.parse(value)
      return nil unless %w[http https].include?(uri.scheme&.downcase) && uri.host.present?
      return nil if uri.path.present? && uri.path != "/"
      return nil if uri.query.present? || uri.fragment.present?

      scheme = uri.scheme.downcase
      host = uri.host.downcase
      port = default_port?(scheme, uri.port) ? nil : uri.port

      origin = +"#{scheme}://#{host}"
      origin << ":#{port}" if port
      origin
    rescue URI::InvalidURIError
      nil
    end

    private

    def default_port?(scheme, port)
      port.nil? || (scheme == "http" && port == 80) || (scheme == "https" && port == 443)
    end
  end
end
