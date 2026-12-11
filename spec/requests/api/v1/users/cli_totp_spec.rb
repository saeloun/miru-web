# frozen_string_literal: true

require "rails_helper"

RSpec.describe "CLI authenticator login", type: :request do
  let(:company) { create(:company) }
  let(:user) { create(:user, current_workspace_id: company.id, password: "welcome12") }

  before do
    host! "localhost"
    create(:employment, company:, user:)
    user.add_role :employee, company
    user.reset_totp_setup!
    user.update!(otp_required_for_login: true)
  end

  def start_login(app: "miru-cli")
    post api_v1_users_login_path, params: { app:, user: { email: user.email, password: "welcome12" } }
    expect(response).to have_http_status(:ok)
    json_response.fetch("pending_token")
  end

  def finish_login(token, **params)
    post "/api/v1/users/totp/authenticate", params: { pending_token: token, **params }
  end

  def code
    ROTP::TOTP.new(user.reload.otp_secret, issuer: User::TOTP_ISSUER).now
  end

  def expect_no_credentials
    expect(json_response["cli_session"]).to be_nil
    expect(json_response.dig("user", "token")).to be_nil
    expect(response.headers["Authorization"]).to be_nil
    expect(CliSession.where(user:)).not_to exist
    get "/api/v1/users/_me"
    expect(response).to have_http_status(:unauthorized)
  end

  it "requires a bound challenge before issuing a CLI token" do
    token = start_login
    expect(json_response["requires_totp"]).to eq(true)
    expect(response.headers["Cache-Control"]).to include("no-store")
    expect_no_credentials
    finish_login(token, code:)
    expect(response).to have_http_status(:ok)
    expect(json_response.dig("cli_session", "token")).to be_present
    expect(json_response.dig("company", "id")).to eq(company.id)
    expect(user.second_factor_challenges).not_to exist
  end

  it "rejects an invalid code without credentials" do
    finish_login(start_login, code: "invalid")
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "rejects an old authenticator code" do
    token = start_login
    old_code = ROTP::TOTP.new(user.otp_secret).at(5.minutes.ago)
    finish_login(token, code: old_code)
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "rejects an invalid recovery code" do
    finish_login(start_login, recovery_code: "invalid-recovery")
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "does not grant browser trust for CLI authentication" do
    finish_login(start_login, code:, trust_browser: true)
    expect(response).to have_http_status(:ok)
    expect(cookies[SecondFactorAuthentication::TRUST_COOKIE]).to be_nil
  end

  it "requires CLI verification even on a trusted browser" do
    finish_login(start_login(app: nil), code:, trust_browser: true)
    expect(response).to have_http_status(:ok)
    delete api_v1_users_logout_path
    start_login
    expect(json_response["requires_totp"]).to eq(true)
    expect_no_credentials
  end

  it "filters authentication secrets from request logs" do
    secrets = { "user" => { "password" => "synthetic-password" },
      "pending_token" => "synthetic-token", "code" => "123456", "recovery_code" => "synthetic-recovery" }
    filtered = ActiveSupport::ParameterFilter.new(Rails.application.config.filter_parameters).filter(secrets)
    expect(filtered).to eq("user" => { "password" => "[FILTERED]" },
      "pending_token" => "[FILTERED]", "code" => "[FILTERED]", "recovery_code" => "[FILTERED]")
  end

  it "rejects an expired challenge" do
    token = start_login
    travel 11.minutes do
      finish_login(token, code:)
      expect(response).to have_http_status(:unprocessable_content)
      expect_no_credentials
    end
  end

  it "checks the persisted challenge expiry as well as the signature" do
    token = start_login
    user.second_factor_challenges.update_all(expires_at: 1.second.ago)
    finish_login(token, code:)
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "locks out repeated invalid verification attempts" do
    token = start_login
    User.maximum_attempts.times { finish_login(token, code: "invalid") }
    expect(user.reload).to be_access_locked
    finish_login(token, code:)
    expect(response).to have_http_status(:unauthorized)
    expect_no_credentials
  end

  it "rejects a tampered token" do
    finish_login("#{start_login}tampered", code:)
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "requires the originating session cookie" do
    token = start_login
    reset!
    host! "localhost"
    finish_login(token, code:)
    expect(response).to have_http_status(:unprocessable_content)
    expect_no_credentials
  end

  it "consumes the challenge and prevents replay even with another valid factor" do
    recovery = user.generate_recovery_codes!
    token = start_login
    finish_login(token, recovery_code: recovery.first)
    expect(response).to have_http_status(:ok)
    expect(CliSession.where(user:).count).to eq(1)
    finish_login(token, recovery_code: recovery.second)
    expect(response).to have_http_status(:unprocessable_content)
    expect(CliSession.where(user:).count).to eq(1)
  end

  it "accepts a recovery code once across independent challenges" do
    recovery = user.generate_recovery_codes!.first
    finish_login(start_login, recovery_code: recovery)
    expect(response).to have_http_status(:ok)
    finish_login(start_login, recovery_code: recovery)
    expect(response).to have_http_status(:unprocessable_content)
    expect(CliSession.where(user:).count).to eq(1)
  end

  it "rejects reuse of an authenticator time step" do
    current_code = code
    finish_login(start_login, code: current_code)
    expect(response).to have_http_status(:ok)
    finish_login(start_login, code: current_code)
    expect(response).to have_http_status(:unprocessable_content)
    expect(CliSession.where(user:).count).to eq(1)
  end

  [:password, :trust, :disabled, :locked, :unconfirmed, :membership, :sso, :discarded, :recovery_regenerated].each do |change|
    it "rejects a pending login after #{change} changes" do
      token = start_login
      current_code = code
      case change
      when :password then user.update!(password: "changed-password123")
      when :trust then user.increment!(:browser_trust_version)
      when :disabled then user.clear_totp!
      when :locked then user.lock_access!
      when :unconfirmed then user.update!(confirmed_at: nil)
      when :membership then user.employments.destroy_all
      when :sso then company.update!(sso_enforced: true)
      when :discarded then user.discard!
      when :recovery_regenerated then user.generate_recovery_codes!
      end
      finish_login(token, code: current_code)
      expect(response.status).to be_in([401, 403, 422])
      expect_no_credentials
    end
  end

  it "does not let a request parameter turn a web challenge into a CLI token" do
    token = start_login(app: nil)
    finish_login(token, code:, app: "miru-cli")
    expect(response).to have_http_status(:ok)
    expect(json_response["cli_session"]).to be_nil
    expect(CliSession.where(user:)).not_to exist
  end

  it "preserves ordinary password-only CLI login" do
    user.clear_totp!
    post api_v1_users_login_path, params: { app: "miru-cli", user: { email: user.email, password: "welcome12" } }
    expect(response).to have_http_status(:ok)
    expect(json_response.dig("cli_session", "token")).to be_present
  end

  it "continues to reject passkey-required app login" do
    user.clear_totp!
    user.update!(passkey_required_for_login: true)
    allow_any_instance_of(User).to receive_message_chain(:passkeys, :exists?).and_return(true)
    post api_v1_users_login_path, params: { app: "miru-cli", user: { email: user.email, password: "welcome12" } }
    expect(response).to have_http_status(:unprocessable_content)
    expect(json_response["error"]).to include("passkey")
    expect_no_credentials
  end
end
