# frozen_string_literal: true

require "openssl"
require "rails_helper"

RSpec.describe PaymentProviders::RazorpayClient do
  let(:provider) do
    build(
      :payments_provider,
      name: PaymentsProvider::RAZORPAY_PROVIDER,
      enabled: true,
      connected: true,
      settings: {
        key_id: "rzp_test_123",
        key_secret: "secret"
      }
    )
  end
  let(:client) { described_class.new(provider:) }

  around { |example| VCR.turned_off { example.run } }

  describe "#find_bank_payouts" do
    it "limits the lookup to the funding account, reference and beneficiary" do
      reference_id = "58fcfafc-dca9-4434-8bd0-2a0514f2d727"
      allow(provider).to receive(:payout_account_number).and_return("00000009999")
      result = { "entity" => "collection", "count" => 0, "items" => [] }
      request = stub_request(:get, "https://api.razorpay.com/v1/payouts").with(
        query: { account_number: "00000009999", reference_id:, fund_account_id: "fa_fixture", count: 2 },
        basic_auth: ["rzp_test_123", "secret"]
      ).to_return(status: 200, body: result.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.find_bank_payouts(reference_id:, fund_account_id: "fa_fixture")).to eq(result)
      expect(request).to have_been_requested.once
    end
  end

  describe "#create_bank_payout" do
    let(:payload) { { account_number: "00000009999", amount: 10_000, currency: "INR", mode: "NEFT" } }
    let(:result) { { "id" => "pout_fixture", "status" => "processing" } }
    let(:endpoint) { "https://api.razorpay.com/v1/payouts" }

    def create_request
      stub_request(:post, endpoint).with(body: payload.to_json, basic_auth: ["rzp_test_123", "secret"],
        headers: { "Content-Type" => "application/json", "X-Payout-Idempotency" => "idem-fixture" })
    end

    it "returns a direct banking success using the original idempotency key" do
      request = create_request.to_return(status: 201, body: result.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.create_bank_payout(payload, idempotency_key: "idem-fixture")).to eq(result)
      expect(request).to have_been_requested.once
    end

    it "uses the bank provider credentials without entering or changing the shared SDK configuration" do
      request = create_request.to_return(status: 201, body: result.to_json, headers: { "Content-Type" => "application/json" })

      described_class::SDK_MUTEX.synchronize do
        previous_auth = Razorpay.auth
        previous_headers = Razorpay.custom_headers
        expect(client.create_bank_payout(payload, idempotency_key: "idem-fixture")).to eq(result)
        expect(Razorpay.auth).to equal(previous_auth)
        expect(Razorpay.custom_headers).to equal(previous_headers)
      end
      expect(request).to have_been_requested.once
    end

    it "never follows a 307 or resends banking credentials to another Razorpay path" do
      destination = "https://api.razorpay.com/v1/payouts/redirected"
      request = create_request.to_return(status: 307, headers: { "Location" => destination })
      redirected = stub_request(:any, destination)
        .to_return(status: 201, body: result.to_json, headers: { "Content-Type" => "application/json" })

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::Error, /could not be confirmed/)
      expect(request).to have_been_requested.once
      expect(redirected).not_to have_been_requested
    end

    it "treats a malformed 401 as an unconfirmed outcome" do
      create_request.to_return(status: 401, body: '{"error":', headers: { "Content-Type" => "application/json" })

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::Error, /could not be confirmed/) do |error|
          expect(error).to be_an_instance_of(described_class::Error)
        end
    end

    ["key", "secret"].each do |credential|
      it "identifies a direct bank payout 401 rejecting the API #{credential}" do
        body = { error: { code: "BAD_REQUEST_ERROR", description: "The api #{credential} provided is invalid",
          source: "NA", step: "NA", reason: "NA", metadata: {} } }
        request = create_request.to_return(status: 401, body: body.to_json,
          headers: { "Content-Type" => "application/json", "WWW-Authenticate" => 'Basic realm="Razorpay"' })

        expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
          .to raise_error(described_class::Error) do |failure|
            expect(failure.class.name).to eq("PaymentProviders::RazorpayClient::BankPayoutAuthenticationDeclined")
          end
        expect(request).to have_been_requested.once
      end
    end

    [
      [400, 'Basic realm="Razorpay"', {}],
      [403, 'Basic realm="Razorpay"', {}],
      [401, nil, {}],
      [401, 'Bearer realm="Razorpay"', {}],
      [401, 'Basic realm="Razorpay"', { id: "pout_conflicting" }],
      [401, 'Basic realm="Razorpay"', { error: { code: "BAD_REQUEST_ERROR", description: "IP is not allowed" } }]
    ].each do |status, challenge, extra|
      it "holds ambiguous status #{status}, challenge #{challenge.inspect}, extra fields #{extra.keys}" do
        body = { error: { code: "BAD_REQUEST_ERROR", description: "The api key provided is invalid" } }.merge(extra)
        headers = { "Content-Type" => "application/json", "WWW-Authenticate" => challenge }.compact
        request = create_request.to_return(status:, body: body.to_json, headers:)
        expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
          .to raise_error(described_class::Error) { |failure| expect(failure).to be_an_instance_of(described_class::Error) }
        expect(request).to have_been_requested.once
      end
    end

    it "treats a transport timeout as an unconfirmed outcome" do
      create_request.to_timeout

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::Error, /could not be confirmed/) do |error|
          expect(error).to be_an_instance_of(described_class::Error)
        end
    end

    it "identifies connection refusal before any payout request as not sent" do
      socket = Socket.new(:INET, :STREAM)
      socket.bind(Socket.sockaddr_in(0, "127.0.0.1"))
      banking_request_at(socket.local_address.ip_port)

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::NotSent)
    ensure
      socket&.close
    end

    it "leaves a disconnect after the payout POST unconfirmed" do
      server = TCPServer.new("127.0.0.1", 0)
      banking_request_at(server.local_address.ip_port)
      receiver = Thread.new do
        Timeout.timeout(5) do
          connection = server.accept
          begin
            request_line = connection.gets
            headers = connection.each_line.take_while { |line| line != "\r\n" }
            length = headers.find { |line| line.match?(/\AContent-Length:/i) }.split(":", 2).last.to_i
            [request_line, connection.read(length)]
          ensure
            connection.close
          end
        end
      end

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::Error) { |failure| expect(failure).to be_an_instance_of(described_class::Error) }
      expect(receiver.value).to eq(["POST /v1/payouts HTTP/1.1\r\n", payload.to_json])
    ensure
      server&.close
      receiver&.join
    end

    def banking_request_at(port)
      host = "127.0.0.1:#{port}"
      WebMock.disable_net_connect!(allow: host, net_http_connect_on_start: host)
      request = described_class.const_get(:BankingRequest)
      allow(request).to receive(:default_options).and_wrap_original do |defaults|
        defaults.call.merge(base_uri: "http://#{host}")
      end
    end

    it "holds a credential-shaped 401 with conflicting duplicate JSON fields" do
      create_request.to_return(status: 401, body: '{"error":{"code":"BAD_REQUEST_ERROR","description":"IP is not allowed",' \
        '"description":"The api key provided is invalid"}}',
        headers: { "Content-Type" => "application/json", "WWW-Authenticate" => 'Basic realm="Razorpay"' })

      expect { client.create_bank_payout(payload, idempotency_key: "idem-fixture") }
        .to raise_error(described_class::Error, /could not be confirmed/) { |failure| expect(failure).to be_an_instance_of(described_class::Error) }
    end
  end

  describe "#fetch_bank_payout" do
    it "does not classify a read failure as a rejected submission" do
      body = { error: { code: "BAD_REQUEST_ERROR", description: "The api key provided is invalid" } }
      stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_fixture")
        .to_return(status: 401, body: body.to_json,
          headers: { "Content-Type" => "application/json", "WWW-Authenticate" => 'Basic realm="Razorpay"' })

      expect { client.fetch_bank_payout("pout_fixture") }.to raise_error(described_class::Error) do |failure|
        expect(failure).to be_an_instance_of(described_class::Error)
      end
    end

    it "never follows a 303 to another origin" do
      destination = "https://unexpected.example.test/payouts/pout_fixture"
      request = stub_request(:get, "https://api.razorpay.com/v1/payouts/pout_fixture")
        .with(basic_auth: ["rzp_test_123", "secret"]).to_return(status: 303, headers: { "Location" => destination })
      redirected = stub_request(:any, destination)
        .to_return(status: 200, body: '{"id":"pout_fixture","status":"processed"}', headers: { "Content-Type" => "application/json" })

      expect { client.fetch_bank_payout("pout_fixture") }.to raise_error(described_class::Error, /could not be confirmed/)
      expect(request).to have_been_requested.once
      expect(redirected).not_to have_been_requested
    end
  end

  describe "#validate_bank_account" do
    let(:fund_account) do
      { account_type: "bank_account", bank_account: { ifsc: "TEST0000001", account_number: "00000001234" },
        contact: { name: "Synthetic consultant", email: "consultant@example.test" } }
    end

    it "uses the documented penniless composite payload with live credentials" do
      allow(provider).to receive(:key_id).and_return("rzp_live_fixture")
      request = stub_request(:post, "https://api.razorpay.com/v1/fund_accounts/validations").with(
        body: { source_account_number: "00000009999", validation_type: "penniless", fund_account: }.to_json,
        basic_auth: ["rzp_live_fixture", "secret"]
      ).to_return(status: 200, body: { id: "fav_fixture" }.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.validate_bank_account(account_number: "00000009999", fund_account:)).to eq("id" => "fav_fixture")
      expect(request).to have_been_requested.once
    end

    it "makes no validation request with test credentials" do
      expect do
        client.validate_bank_account(account_number: "00000009999", fund_account:)
      end.to raise_error(described_class::NotSent, /requires RazorpayX Lite in live mode/)
      expect(a_request(:post, "https://api.razorpay.com/v1/fund_accounts/validations")).not_to have_been_made
    end
  end

  describe "#create_payment_link" do
    it "creates payment links through the SDK request layer with JSON payloads" do
      payload = { amount: 1000, currency: "INR" }
      request = stub_request(:post, "https://api.razorpay.com/v1/payment_links").with(body: payload.to_json,
        headers: { "Content-Type" => "application/json" }, basic_auth: ["rzp_test_123", "secret"])
        .to_return(status: 200, body: { id: "plink_test_123" }.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.create_payment_link(payload)).to eq("id" => "plink_test_123")
      expect(request).to have_been_requested.once
    end
  end

  describe "#fetch_payment_link" do
    it "fetches a Payment Link through the official SDK request layer" do
      stub_request(:get, "https://api.razorpay.com/v1/payment_links/plink_test_123")
        .to_return(status: 200, body: { id: "plink_test_123", status: "paid" }.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.fetch_payment_link("plink_test_123")).to eq("id" => "plink_test_123", "status" => "paid")
    end

    it "treats a non-JSON gateway response as an unconfirmed outcome" do
      VCR.turned_off do
        stub_request(:get, "https://api.razorpay.com/v1/payment_links/plink_test_123")
          .to_return(status: 502, body: "<html>gateway unavailable</html>", headers: { "Content-Type" => "text/html" })
        expect { client.fetch_payment_link("plink_test_123") }.to raise_error(described_class::Error, /could not be confirmed/)
      end
    end
  end

  describe "#notify_payment_link" do
    it "uses the official Razorpay Payment Link notify endpoint" do
      stub_request(:post, "https://api.razorpay.com/v1/payment_links/plink_test_123/notify_by/sms")
        .to_return(status: 200, body: { success: true }.to_json, headers: { "Content-Type" => "application/json" })

      expect(client.notify_payment_link("plink_test_123", "sms")).to eq("success" => true)
    end
  end

  describe "#verify_payment_link_signature" do
    let(:signature_payload) { "plink_test_123|miru-inv-1|paid|pay_test_123" }
    let(:signature) { OpenSSL::HMAC.hexdigest("SHA256", "secret", signature_payload) }
    let(:attributes) do
      {
        payment_link_id: "plink_test_123",
        payment_link_reference_id: "miru-inv-1",
        payment_link_status: "paid",
        razorpay_payment_id: "pay_test_123",
        razorpay_signature: signature
      }
    end

    it "verifies a Payment Link callback signature with the SDK helper" do
      expect(client.verify_payment_link_signature(attributes)).to be(true)
    end

    it "rejects an invalid Payment Link callback signature" do
      attributes[:razorpay_signature] = "bad"

      expect(client.verify_payment_link_signature(attributes)).to be(false)
    end
  end

  describe "#verify_webhook_signature" do
    let(:payload) { { event: "payment_link.paid" }.to_json }
    let(:signature) { OpenSSL::HMAC.hexdigest("SHA256", "webhook_secret", payload) }

    it "verifies a webhook signature with the SDK helper" do
      expect(
        client.verify_webhook_signature(
          payload:,
          signature:,
          webhook_secret: "webhook_secret"
        )
      ).to be(true)
    end

    it "rejects an invalid webhook signature" do
      expect(
        client.verify_webhook_signature(
          payload:,
          signature: "bad",
          webhook_secret: "webhook_secret"
        )
      ).to be(false)
    end
  end

  describe "#create_upi_payout" do
    it "uses Razorpay's SDK request layer for payout composite calls" do
      payload = { account_number: "123", amount: 100, currency: "INR", mode: "UPI" }
      request = instance_double(Razorpay::Request)
      response = instance_double(Razorpay::Entity, attributes: { "id" => "pout_test_123" })

      expect(Razorpay::Request).to receive(:new).with("payouts").and_return(request)
      expect(request).to receive(:create).with(payload).and_return(response)

      expect(client.create_upi_payout(payload, idempotency_key: "idem-123")).to eq("id" => "pout_test_123")
    end
  end
end
