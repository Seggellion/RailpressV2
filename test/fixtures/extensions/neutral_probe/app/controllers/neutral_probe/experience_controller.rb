# frozen_string_literal: true

module NeutralProbe
  class ExperienceController < ::ExtensionFormsController
    Document = Seo::ModuleDocument

    def index
      render_module_public(document: Document::PublicV1.new(path: request.path, kind: :job_index,
        title: "Fixture listings", description: "Approved fixtures", job: nil), template: "neutral_probe/experience/directory")
    end

    def detail
      state = Rails.application.config.x.neutral_public_state
      return render_module_unavailable unless state[:jobs].include?(params[:id])
      job = Document::JobV1.new(organization: "Fixture business", employment_type: "FULL_TIME",
        published_at: state[:published], expires_at: state[:expires], mode: "remote",
        locality: nil, country: nil, eligible_countries: [ "CA" ], worldwide: false,
        pay: Document::PayV1.new(currency: "CAD", minimum: 1_000_000, maximum: 1_500_000, decimals: 2, unit: "YEAR"))
      title = state.fetch(:title, "Fixture role")
      render_module_public(document: Document::PublicV1.new(path: request.path, kind: :job_detail, title: title,
        description: "Eligible synthetic listing", job: job), template: "neutral_probe/experience/detail")
    end

    def start
      @site = extension_site
      @stage_artwork = "probe_start"
      @continuation = prepare_member_continuation(intent: "fixture_intent", return_path: "/probe-account/resume",
        artwork: { "handoff" => "probe_start", "mailbox" => "probe_mailbox", "recovery" => "probe_recovery" })
      render "neutral_probe/experience/start"
    end

    def resume
      return render_module_unavailable unless verified_extension_member
      render plain: member_continuation_intent || "No intent"
    end

    def consume
      return render_module_unavailable unless verified_extension_member
      render plain: member_continuation_intent(consume: true) || "No intent"
    end

    def private_page
      render "neutral_probe/experience/private_page"
    end
  end
end
