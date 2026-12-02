# frozen_string_literal: true

require "tmpdir"

module AccountAvatars
  module Linkedin
    HOST = "media.licdn.com"
    BYTE_LIMIT = 2 * 1024 * 1024
    STORED_LIMIT = 8
    module_function

    # The caller passes picture only from an accepted OIDC result. Retrieval is
    # optional and outside the account transaction. Nothing writes the URL to DB.
    def refresh(member, picture, http: Seo::NetHttpClient.new(total_timeout: 5, response_byte_limit: BYTE_LIMIT))
      return unless picture.is_a?(String) && picture.bytesize.between?(1, 2048)
      target = Seo::HttpTargetGuard.new(origin: "https://#{HOST}", allowed_urls: [ picture ]).call(picture)
      response = http.get(uri: target.uri, ip_address: target.ip_address)
      return unless response.status == 200 && %w[image/png image/jpeg].include?(response.header("content-type")&.split(";")&.first)
      bytes = response.body
      return if bytes.bytesize > BYTE_LIMIT

      info = Railpress::ImageInput.inspect!(bytes)
      return unless info.fetch(:type) == response.header("content-type").split(";").first
      directory = Dir.mktmpdir("account-avatar-", MediaLibrary::Storage.work_root)
      input = File.join(directory, "input")
      File.binwrite(input, bytes)
      MediaLibrary::Processor.run!(input, directory)
      output = File.join(directory, "thumb.png")
      digest = Digest::SHA256.file(output).hexdigest
      key = nil
      persisted = false
      result = Membership.locked do |site|
        fresh = Member.lock.find_by(site: site, id: member.id, status: "active")
        next unless fresh && fresh.auth_version == member.auth_version

        avatars = AccountAvatar.where(site: site, member: fresh)
        existing = avatars.find_by(sha256: digest)
        if existing
          existing.touch
          next existing
        end
        next if avatars.count >= STORED_LIMIT
        key = SecureRandom.hex(32)
        blob = File.open(output, "rb") do |file|
          MediaLibrary::Storage.upload_blob!(key: key, io: file, filename: "account-avatar.png")
        end
        avatars.create!(blob: blob, provider: "linkedin", source_sha256: Digest::SHA256.hexdigest(bytes), sha256: digest)
      end
      persisted = result.present?
      result
    rescue Seo::HttpTargetGuard::UnsafeTarget, Seo::NetHttpClient::TimeoutError, Seo::NetHttpClient::NetworkError,
      Seo::NetHttpClient::ResponseTooLarge, Railpress::ImageInput::Invalid, MediaLibrary::Processor::Failed,
      MediaLibrary::Storage::Unsafe, ActiveStorage::Error, ActiveRecord::ActiveRecordError, SystemCallError
      nil
    ensure
      begin
        MediaLibrary::Storage.delete_key!(key) if key && !persisted
      rescue MediaLibrary::Storage::Unsafe, ActiveStorage::Error, SystemCallError
        Rails.logger.warn("Account avatar cleanup requires operator review")
      end
      begin
        MediaLibrary::Storage.remove_work!(directory) if directory && File.directory?(directory)
      rescue MediaLibrary::Storage::Unsafe, SystemCallError
        Rails.logger.warn("Account avatar quarantine cleanup requires operator review")
      end
    end
  end
end
