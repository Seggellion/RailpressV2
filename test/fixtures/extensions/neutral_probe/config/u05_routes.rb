# frozen_string_literal: true

NeutralProbe::Engine.routes.draw do
  get "/probe-listings", to: "experience#index"
  get "/probe-listings/:id", to: "experience#detail"
  get "/probe-account/start", to: "experience#start"
  get "/probe-account/resume", to: "experience#resume"
  post "/probe-account/resume", to: "experience#consume"
  get "/probe-account/private", to: "experience#private_page"
end
