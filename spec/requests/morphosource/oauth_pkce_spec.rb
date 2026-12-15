require 'rails_helper'

# PKCE (RFC 7636) for the authorization code flow. force_pkce in the Doorkeeper initializer
# makes public clients send a code challenge; the oauth_access_grants code_challenge columns
# let Doorkeeper store it and check the code_verifier when the code is exchanged.
RSpec.describe 'OAuth authorization code flow with PKCE', type: :request do
  let(:user) { FactoryBot.create(:confirmed_user) }
  let(:redirect_uri) { 'https://partner.example.org/callback' }
  let(:application) do
    Doorkeeper::Application.create!(name: 'Public partner app', redirect_uri: redirect_uri, confidential: false)
  end
  let(:code_verifier) { SecureRandom.urlsafe_base64(48) }
  let(:code_challenge) { Base64.urlsafe_encode64(Digest::SHA256.digest(code_verifier), padding: false) }

  def json
    JSON.parse(response.body)
  end

  def redirect_params
    Rack::Utils.parse_query(URI.parse(response.location).query)
  end

  # Submits the consent form, as the user clicking "Authorize" would.
  def authorize(**pkce_params)
    post oauth_authorization_path, params: {
      client_id: application.uid, redirect_uri: redirect_uri, response_type: 'code',
      scope: 'api:read', state: 'xyz'
    }.merge(pkce_params)
  end

  def exchange_code(code, **verifier_params)
    post oauth_token_path, params: {
      grant_type: 'authorization_code', code: code, redirect_uri: redirect_uri, client_id: application.uid
    }.merge(verifier_params)
  end

  before do
    # The /oauth routes are drawn at boot only when the identity provider is enabled.
    skip 'identity provider routes are not mounted' unless
      Rails.application.routes.named_routes.key?(:oauth_authorization)
    sign_in user
  end

  context 'with an S256 code challenge' do
    let(:code) do
      authorize(code_challenge: code_challenge, code_challenge_method: 'S256')
      expect(response).to have_http_status(:redirect)
      redirect_params.fetch('code')
    end

    it 'stores the challenge on the access grant' do
      grant = Doorkeeper::AccessGrant.by_token(code)
      expect(grant.code_challenge).to eq(code_challenge)
      expect(grant.code_challenge_method).to eq('S256')
    end

    it 'issues a token for the matching code_verifier' do
      exchange_code(code, code_verifier: code_verifier)
      expect(response).to have_http_status(:ok)
      expect(json['access_token']).to be_present
    end

    it 'refuses a wrong code_verifier' do
      exchange_code(code, code_verifier: SecureRandom.urlsafe_base64(48))
      expect(response).to have_http_status(:bad_request)
      expect(json['error']).to eq('invalid_grant')
    end

    it 'refuses a missing code_verifier' do
      exchange_code(code)
      expect(response).to have_http_status(:bad_request)
      expect(json['error']).to eq('invalid_request')
    end
  end

  it 'refuses a public client that sends no code challenge' do
    expect { authorize }.not_to change(Doorkeeper::AccessGrant, :count)
    expect(redirect_params['error']).to eq('invalid_request')
  end

  it 'refuses the plain challenge method' do
    expect { authorize(code_challenge: code_verifier, code_challenge_method: 'plain') }
      .not_to change(Doorkeeper::AccessGrant, :count)
    expect(redirect_params['error']).to eq('invalid_code_challenge_method')
  end
end
