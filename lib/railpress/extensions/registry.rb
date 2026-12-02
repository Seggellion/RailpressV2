# frozen_string_literal: true

module Railpress
  module Extensions
    class Registry
      attr_reader :engine_set, :engines

      def self.empty = new(nil, {})

      def self.load(engine_set)
        namespaces = engine_set.entries.values.map { |entry| entry.manifest.engine.split("::").first }
        unless namespaces.uniq == namespaces && namespaces.none? { |name| Object.const_defined?(name, false) }
          raise Invalid, "extension_namespace_already_loaded"
        end
        engines = engine_set.entries.to_h do |id, entry|
          namespace, engine_name = entry.manifest.engine.split("::")
          require entry.entrypoint
          mod = Object.const_get(namespace, false)
          engine = mod.const_get(engine_name, false)
          raise Invalid, "extension_engine_type" unless engine.is_a?(Class) && engine < Rails::Engine && !(engine < Rails::Application) && engine.isolated? &&
            File.realpath(engine.instance.root.to_s) == entry.root
          [ id, engine ]
        end
        new(engine_set, engines)
      rescue NameError, LoadError, SystemCallError
        raise Invalid, "extension_engine_load", cause: nil
      end

      def initialize(engine_set, engines)
        @engine_set = engine_set
        @engines = engines.freeze
        freeze
      end

      def entries = engine_set ? engine_set.entries : {}.freeze
      def generation = engine_set ? engine_set.generation : 0
      def fingerprint = engine_set ? engine_set.fingerprint : EngineSet::EMPTY_FINGERPRINT
      def site = engine_set&.site
      def trust = engine_set&.trust

      def mount(mapper)
        engines.each do |id, engine|
          routes = entries.fetch(id).manifest.routes
          key = id.tr("-", "_")
          if routes["public"]
            routes.fetch("public_roots", []).each_with_index do |path, index|
              mapper.mount endpoint(engine, id, admin: false, public_root: path), at: path, as: "module_#{key}_#{index}"
            end
            mapper.mount endpoint(engine, id, admin: false), at: legacy_public_path(id), as: "extension_#{key}"
          end
          if routes["admin"]
            mapper.mount endpoint(engine, id, admin: true), at: admin_path(id), as: "extension_admin_#{key}"
          end
        end
      end

      def public_path(id) = entries[id]&.manifest&.public_roots&.first || legacy_public_path(id)
      def legacy_public_path(id) = "/extensions/#{id}"
      def admin_path(id) = "/admin/modules/#{id}/manage"

      def admin_landing_path(id)
        path = admin_path(id)
        declares?(id, "reviews") ? "#{path}/review" : path
      end

      def public_owned?(id, path)
        manifest = entries[id]&.manifest
        manifest&.routes&.fetch("public") &&
          (manifest.public_roots + [ legacy_public_path(id) ]).any? { |root| Manifest.path_within?(path, root) }
      end

      def ordinary_public_owned?(id, path)
        manifest = entries[id]&.manifest
        manifest&.routes&.fetch("public") &&
          manifest.public_roots.any? { |root| Manifest.path_within?(path, root) }
      end

      def capability?(id, feature)
        entries[id]&.manifest&.data&.fetch("provides")&.include?("#{id}.#{feature}") == true
      end

      def public_document_path?(id, path, detail:)
        root = entries[id]&.manifest&.routes&.fetch("public_document_root", nil)
        return false unless root && capability?(id, "public_documents")
        return path == root unless detail
        path.match?(%r{\A#{Regexp.escape(root)}/[a-z0-9-]+\z})
      end

      def reserved?(path)
        entries.keys.any? { |id| public_owned?(id, path) }
      end

      private

      def endpoint(engine, id, admin:, public_root: nil)
        lambda do |env|
          if !::Extensions::Activation.enabled?(id, registry: self)
            # Existing CMS content may legitimately precede an inactive mount.
            blocked(404, env: env, cascade: !admin && public_root.nil?)
          elsif !allowed_methods(id).include?(env["REQUEST_METHOD"])
            blocked(405, env: env, methods: allowed_methods(id))
          elsif !%w[GET HEAD].include?(env["REQUEST_METHOD"]) && !Railpress::SecureTransport.secure?(env)
            blocked(403, env: env)
          elsif admin && !admin_request?(env, id)
            blocked(403, env: env)
          else
            # The outer Rails session middleware commits CSRF state from this
            # same Rack environment after the mounted controller returns.
            env["railpress.extension.id"] = id
            env["railpress.extension.mount"] = admin ? "admin" : "public"
            status, headers, body = dispatch(engine, env, public_root: public_root)
            # The registered subtree belongs to the module even when it returns
            # 404. It cannot fall through to a CMS page or redirect.
            headers = headers.except("x-cascade") if public_root
            indexable = !admin && status == 200 && env["railpress.extension.public_document"] == id &&
              %w[GET HEAD].include?(env["REQUEST_METHOD"]) && headers["content-type"].to_s.start_with?("text/html")
            [ status, headers.merge("cache-control" => "no-store", "x-robots-tag" => indexable ? "index, follow" : "noindex, nofollow"), body ]
          end
        rescue ActiveRecord::ActiveRecordError, Railpress::SecurityClock::Unavailable
          blocked(503, env: env)
        end
      end

      def dispatch(engine, env, public_root:)
        return engine.call(env) unless public_root

        original_path = env.fetch("PATH_INFO")
        original_script = env.fetch("SCRIPT_NAME")
        suffix = original_path == "/" ? "" : original_path
        env["PATH_INFO"] = "#{public_root}#{suffix}"
        env["SCRIPT_NAME"] = original_script.delete_suffix(public_root)
        begin
          engine.call(env)
        ensure
          env["PATH_INFO"] = original_path
          env["SCRIPT_NAME"] = original_script
        end
      end

      def allowed_methods(id)
        return %w[GET HEAD] unless declares?(id, "forms")
        declares?(id, "form_delete") ? %w[GET HEAD POST DELETE] : %w[GET HEAD POST]
      end

      alias_method :declares?, :capability?

      def admin_request?(env, id)
        return false unless Railpress::SecureTransport.secure?(env)
        actor = UserSession.resolve(env["rack.session"]&.[](:authentication_token))&.user
        Identity::Capabilities.allowed?(actor, :manage_modules) ||
          (declares?(id, "reviews") && Identity::Capabilities.allowed?(actor, :review_extension_records))
      end

      def blocked(status, env:, cascade: false, methods: [])
        if !cascade && Railpress::SiteErrors::HEADINGS.key?(status) && Railpress::PublicExperience.credits &&
            env["HTTP_ACCEPT"].to_s.include?("text/html") && %w[GET HEAD].include?(env["REQUEST_METHOD"])
          return Rails.application.config.exceptions_app.call(env.merge("PATH_INFO" => "/#{status}",
            "action_dispatch.original_path" => env["PATH_INFO"]))
        end
        headers = { "content-type" => "text/plain", "cache-control" => "no-store", "x-robots-tag" => "noindex, nofollow" }
        headers["x-cascade"] = "pass" if cascade
        headers["allow"] = methods.join(", ") if status == 405
        [ status, headers, [ Rack::Utils::HTTP_STATUS_CODES.fetch(status) ] ]
      end
    end
  end
end
