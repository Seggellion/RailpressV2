# frozen_string_literal: true

require "railpress/releases"

module EmailDelivery
  class Configuration
    class Invalid < StandardError; end
    class Conflict < Invalid; end

    HOST = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)*\z/i
    ADDRESS = /\A[^\s<>(),;:@]+@[a-z0-9.-]+\z/i
    FIELDS = %w[host port sender sender_name reply_to username password].freeze
    PUBLIC_FIELDS = (FIELDS - %w[username password]).freeze
    PRESET = { "host" => "smtp-relay.brevo.com", "port" => 587 }.freeze
    FILE = "email-settings.v1"
    PURPOSE = "railpress/core-email-settings/v1"
    LIMIT = 16_384
    F = Railpress::Releases::Filesystem

    def initialize(root: Railpress::BootstrapState.for_application.root)
      @root = root
    end

    def operator?
      ENV.key?("RAILPRESS_SMTP_CONFIG") || ![ :file, :test ].include?(ApplicationMailer.delivery_method)
    end

    def settings
      return operator_settings if ENV.key?("RAILPRESS_SMTP_CONFIG")
      return if operator?
      owner_document["settings"]
    end

    def summary
      if operator?
        return { source: :operator, fields: settings&.slice(*PUBLIC_FIELDS) || {}, credential: true }
      end

      document = owner_document
      current = document["settings"]
      { source: current ? :owner : :unconfigured, fields: current&.slice(*PUBLIC_FIELDS) || {},
        credential: current.present?, revision: document.fetch("revision") }
    rescue Invalid
      { source: :unavailable, fields: {} }
    end

    def save!(input, revision:)
      with_lock do
        raise Conflict, "Email delivery is managed by the host operator." if operator?
        previous = owner_document
        unless revision.to_s == previous.fetch("revision").to_s
          raise Conflict, "Email settings changed. Review the latest settings before saving."
        end
        values = input.stringify_keys.slice(*FIELDS)
        existing = previous["settings"]
        if existing && values["host"].to_s.downcase == existing["host"] && values["port"].to_s == existing["port"].to_s
          values["username"] = existing["username"] if values["username"].blank?
          values["password"] = existing["password"] if values["password"].blank? && values["username"] == existing["username"]
        end
        write!(previous.merge("revision" => previous.fetch("revision") + 1, "settings" => validate!(values)))
      end
    end

    def reserve_test!
      with_lock do
        raise Invalid, "Configure an SMTP relay before sending a test." unless settings
        document = owner_document
        now = Time.current.to_i
        if now - document.fetch("last_test_at", 0) < 60
          raise Conflict, "A test was requested recently. Wait one minute before trying again."
        end
        write!(document.merge("last_test_at" => now))
      end
    end

    private

    def operator_settings
      path = ENV.fetch("RAILPRESS_SMTP_CONFIG")
      F.directory!(File.dirname(path))
      raise Invalid, "Operator email configuration is unavailable." unless File.expand_path(path) == path
      File.open(path, File::RDONLY | File::NOFOLLOW | File::NONBLOCK) do |file|
        info = file.stat
        unless info.file? && [ 0, Process.uid ].include?(info.uid) && (info.mode & 0o077).zero? && info.size.between?(1, LIMIT)
          raise Invalid, "Operator email configuration is unavailable."
        end
        values = Railpress::Releases.parse(file.read(LIMIT + 1), limit: LIMIT)
        raise Invalid, "Operator email configuration is unavailable." unless values.is_a?(Hash)
        validate!(values.reverse_merge("port" => 587))
      end
    rescue Railpress::Releases::Invalid, SystemCallError
      raise Invalid, "Operator email configuration is unavailable.", cause: nil
    end

    def validate!(values)
      host, port, sender, name, reply, username, password = values.values_at(*FIELDS).map(&:to_s)
      raise Invalid, "Enter a valid SMTP hostname." unless host.bytesize <= 253 && HOST.match?(host)
      raise Invalid, "Select SMTP port 465, 587 or 2525." unless %w[465 587 2525].include?(port)
      [ sender, reply.presence ].compact.each do |address|
        raise Invalid, "Enter one email address without a display name." unless address.bytesize <= 254 && ADDRESS.match?(address)
      end
      raise Invalid, "Enter a sender name of up to 80 characters." unless name.length <= 80 && !name.match?(/[[:cntrl:]]/)
      unless [ username, password ].all? { |value| value.bytesize.between?(1, 1024) && !value.match?(/[[:cntrl:]]/) }
        raise Invalid, "Enter an SMTP username and password. A new relay or username requires a new password."
      end
      FIELDS.zip([ host.downcase, port.to_i, sender, name, reply, username, password ]).to_h
    end

    def owner_document
      path = File.join(@root, FILE)
      return { "revision" => 0 } unless File.exist?(path) || File.symlink?(path)
      F.directory!(@root, private: true)
      raise Invalid, "Saved email settings are unavailable." unless (File.lstat(path).mode & 0o077).zero?
      data = encryptor.decrypt_and_verify(F.read(path, maximum: LIMIT), purpose: PURPOSE)
      unless data.is_a?(Hash) && data["revision"].is_a?(Integer) && data["revision"] >= 0 && (data["settings"].nil? || data["settings"].is_a?(Hash))
        raise Invalid, "Saved email settings are unavailable."
      end
      data
    rescue Railpress::Releases::Invalid, ActiveSupport::MessageEncryptor::InvalidMessage, SystemCallError
      raise Invalid, "Saved email settings are unavailable.", cause: nil
    end

    def write!(document)
      F.atomic(File.join(@root, FILE), encryptor.encrypt_and_sign(document, purpose: PURPOSE))
    rescue Railpress::Releases::Invalid, SystemCallError
      raise Invalid, "Email settings could not be saved.", cause: nil
    end

    def encryptor
      key = Rails.application.key_generator.generate_key(PURPOSE, 32)
      ActiveSupport::MessageEncryptor.new(key, cipher: "aes-256-gcm", serializer: JSON)
    end

    def with_lock
      F.directory!(@root, private: true)
      File.open(File.join(@root, "email-settings.lock"), File::RDWR | File::CREAT | File::NOFOLLOW | File::NONBLOCK, 0o600) do |file|
        info = file.stat
        raise Invalid, "Email settings are unavailable." unless info.file? && info.uid == Process.uid && (info.mode & 0o077).zero?
        raise Conflict, "Another email settings operation is in progress." unless file.flock(File::LOCK_EX | File::LOCK_NB)
        yield
      end
    rescue Railpress::Releases::Invalid, SystemCallError
      raise Invalid, "Email settings are unavailable.", cause: nil
    end
  end
end
