# frozen_string_literal: true

require "ipaddr"
require "net/smtp"
require "socket"
require "timeout"

module EmailDelivery
  class Smtp
    class Refused < StandardError; end

    BLOCKED_IPV4 = %w[0.0.0.0/8 10.0.0.0/8 100.64.0.0/10 127.0.0.0/8 169.254.0.0/16 172.16.0.0/12 192.0.0.0/24
      192.0.2.0/24 192.88.99.0/24 192.168.0.0/16 198.18.0.0/15 198.51.100.0/24 203.0.113.0/24 224.0.0.0/3].map { |net| IPAddr.new(net) }.freeze
    GLOBAL_IPV6 = IPAddr.new("2000::/3")
    BLOCKED_IPV6 = %w[2001::/23 2001:db8::/32 2002::/16 3fff::/20].map { |net| IPAddr.new(net) }.freeze

    attr_accessor :settings

    def initialize(settings)
      @settings = settings
    end

    def deliver!(message)
      Timeout.timeout(10) do
        host = settings.fetch("host")
        port = settings.fetch("port")
        endpoint = settings.fetch(:operator) ? host : public_endpoint(host, port)
        smtp = Net::SMTP.new(endpoint, port, tls: port == 465, starttls: port == 465 ? false : :always,
          tls_verify: true, tls_hostname: host)
        smtp.open_timeout = 4
        smtp.read_timeout = 5
        smtp.start(helo: settings.fetch(:domain), user: settings.fetch("username"),
          password: settings.fetch("password"), authtype: :plain) do |connection|
          Mail::SMTPConnection.new(connection: connection, return_response: true).deliver!(message)
        end
      end
    rescue Net::SMTPAuthenticationError
      raise Refused, "The SMTP relay rejected authentication.", cause: nil
    rescue OpenSSL::SSL::SSLError, Net::SMTPUnsupportedCommand
      raise Refused, "The SMTP relay could not establish verified TLS.", cause: nil
    rescue Net::SMTPError
      raise Refused, "The SMTP relay rejected the message.", cause: nil
    rescue Timeout::Error, SocketError, SystemCallError, IOError
      raise Refused, "The SMTP relay could not be reached.", cause: nil
    end

    private

    def public_endpoint(host, port)
      addresses = Addrinfo.getaddrinfo(host, port, nil, :STREAM).map(&:ip_address).uniq
      unless addresses.any? && addresses.all? { |ip| public_address?(IPAddr.new(ip).native) }
        raise Refused, "Owner-managed SMTP requires a public relay. Ask the host operator to configure a private relay."
      end
      addresses.first
    end

    def public_address?(address)
      return BLOCKED_IPV4.none? { |net| net.include?(address) } if address.ipv4?
      GLOBAL_IPV6.include?(address) && BLOCKED_IPV6.none? { |net| net.include?(address) }
    end
  end
end
