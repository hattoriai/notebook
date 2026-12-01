defmodule Notebook.OIDCTest do
  use Notebook.DataCase, async: true

  alias Assent.Strategy.OIDC.InvalidIDTokenError
  alias Notebook.Accounts.Scope
  alias Notebook.OIDC
  alias Notebook.OIDC.Config

  import Notebook.AccountsFixtures

  setup do
    admin = user_fixture(%{admin: true})
    %{scope: Scope.for_user(admin), admin: admin}
  end

  describe "config and changeset" do
    test "defaults are reasonable" do
      cfg = %Config{}
      assert cfg.enabled == false
      assert cfg.name == "Single Sign-On"
      assert cfg.password_login == true
      assert cfg.auto_register == false
    end

    test "validates required fields when enabled" do
      changeset = OIDC.change(%Config{}, %{"enabled" => "true"})
      refute changeset.valid?
      assert "can't be blank" in errors_on(changeset).client_id
      assert "can't be blank" in errors_on(changeset).issuer
      assert "is needed for OpenID Connect" in errors_on(changeset).client_secret
    end

    test "validates issuer URL format" do
      changeset =
        OIDC.change(%Config{}, %{
          "enabled" => "true",
          "name" => "Okta",
          "issuer" => "not-a-url",
          "client_id" => "123",
          "client_secret" => "secret"
        })

      refute changeset.valid?
      assert "must be an address starting with https://" in errors_on(changeset).issuer
    end

    test "accepts valid configuration" do
      changeset =
        OIDC.change(%Config{}, %{
          "enabled" => "true",
          "name" => "Google",
          "issuer" => "https://accounts.google.com",
          "client_id" => "client-123",
          "client_secret" => "super-secret"
        })

      assert changeset.valid?
    end
  end

  describe "domain_allowed?/2" do
    test "allows all when allowed_domains is empty or nil" do
      assert OIDC.domain_allowed?("alice@example.com", "")
      assert OIDC.domain_allowed?("alice@company.org", nil)
    end

    test "matches case-insensitively on comma or space-separated list" do
      domains = "company.com, partner.org  corp.net"
      assert OIDC.domain_allowed?("alice@company.com", domains)
      assert OIDC.domain_allowed?("BOB@PARTNER.ORG", domains)
      assert OIDC.domain_allowed?("carol@corp.net", domains)
      refute OIDC.domain_allowed?("dave@other.com", domains)
    end
  end

  describe "callback and ID token verification" do
    setup %{scope: scope} do
      private_key = :public_key.generate_key({:rsa, 2048, 65_537})
      {:RSAPrivateKey, _, n_int, e_int, _, _, _, _, _, _, _} = private_key

      n_b64 = :binary.encode_unsigned(n_int) |> Base.url_encode64(padding: false)
      e_b64 = :binary.encode_unsigned(e_int) |> Base.url_encode64(padding: false)

      jwks = [
        %{
          "kty" => "RSA",
          "kid" => "key-1",
          "use" => "sig",
          "alg" => "RS256",
          "n" => n_b64,
          "e" => e_b64
        }
      ]

      sign_jwt = fn payload, header_opts ->
        header = Map.merge(%{"alg" => "RS256", "kid" => "key-1", "typ" => "JWT"}, header_opts)
        header_b64 = Jason.encode!(header) |> Base.url_encode64(padding: false)
        payload_b64 = Jason.encode!(payload) |> Base.url_encode64(padding: false)
        signed_data = header_b64 <> "." <> payload_b64

        sig =
          :public_key.sign(signed_data, :sha256, private_key) |> Base.url_encode64(padding: false)

        signed_data <> "." <> sig
      end

      stub_provider = fn id_token, opts ->
        discovery =
          Map.merge(
            %{
              "issuer" => "https://auth.example.com",
              "authorization_endpoint" => "https://auth.example.com/oauth/authorize",
              "token_endpoint" => "https://auth.example.com/oauth/token",
              "jwks_uri" => "https://auth.example.com/oauth/jwks"
            },
            Keyword.get(opts, :discovery, %{})
          )

        provider_jwks = Keyword.get(opts, :jwks, jwks)
        userinfo = Keyword.get(opts, :userinfo)

        Req.Test.stub(Notebook.OIDC, fn
          %{request_path: "/.well-known/openid-configuration"} = conn ->
            Req.Test.json(conn, discovery)

          %{request_path: "/oauth/jwks"} = conn ->
            Req.Test.json(conn, %{"keys" => provider_jwks})

          %{request_path: "/oauth/token"} = conn ->
            Req.Test.json(conn, %{
              "access_token" => "access-token-1",
              "id_token" => id_token,
              "token_type" => "Bearer"
            })

          %{request_path: "/oauth/userinfo"} = conn when is_map(userinfo) ->
            Req.Test.json(conn, userinfo)
        end)
      end

      stub_provider.("", [])

      {:ok, _} =
        OIDC.save(scope, %{
          "enabled" => "true",
          "name" => "Example IdP",
          "issuer" => "https://auth.example.com",
          "client_id" => "my-client-id",
          "client_secret" => "my-client-secret"
        })

      session_params = %{
        state: "valid-state",
        nonce: "test-nonce",
        code_verifier: "my-verifier"
      }

      %{
        jwks: jwks,
        sign_jwt: sign_jwt,
        stub_provider: stub_provider,
        session_params: session_params
      }
    end

    test "verifies a valid RS256 ID token successfully", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce",
        "email" => "alice@example.com",
        "email_verified" => true,
        "name" => "Alice Cooper"
      }

      stub_provider.(sign_jwt.(payload, %{}), [])

      assert {:ok, result} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )

      assert result.sub == "user-123"
      assert result.issuer == "https://auth.example.com"
      assert result.email == "alice@example.com"
      assert result.email_verified == true
      assert result.name == "Alice Cooper"
    end

    test "fetches userinfo when email or name is missing from ID token", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-456",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce"
      }

      stub_provider.(sign_jwt.(payload, %{}),
        discovery: %{"userinfo_endpoint" => "https://auth.example.com/oauth/userinfo"},
        userinfo: %{
          "sub" => "user-456",
          "email" => "bob@example.com",
          "email_verified" => true,
          "name" => "Bob Smith"
        }
      )

      assert {:ok, result} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )

      assert result.sub == "user-456"
      assert result.email == "bob@example.com"
      assert result.email_verified == true
      assert result.name == "Bob Smith"
    end

    test "rejects expired token", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now - 120,
        "iat" => now - 3720,
        "nonce" => "test-nonce"
      }

      stub_provider.(sign_jwt.(payload, %{}), [])

      assert {:error, %InvalidIDTokenError{}} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )
    end

    test "rejects mismatched nonce", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "wrong-nonce"
      }

      stub_provider.(sign_jwt.(payload, %{}), [])

      assert {:error, %InvalidIDTokenError{}} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )
    end

    test "rejects mismatched issuer", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://evil.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce"
      }

      stub_provider.(sign_jwt.(payload, %{}), [])

      assert {:error, %InvalidIDTokenError{}} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )
    end

    test "rejects token signed by untrusted key", %{
      sign_jwt: sign_jwt,
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce"
      }

      other_key = :public_key.generate_key({:rsa, 2048, 65_537})
      {:RSAPrivateKey, _, n_int, e_int, _, _, _, _, _, _, _} = other_key

      untrusted_jwks = [
        %{
          "kty" => "RSA",
          "kid" => "key-1",
          "n" => :binary.encode_unsigned(n_int) |> Base.url_encode64(padding: false),
          "e" => :binary.encode_unsigned(e_int) |> Base.url_encode64(padding: false)
        }
      ]

      stub_provider.(sign_jwt.(payload, %{}), jwks: untrusted_jwks)

      assert {:error, %InvalidIDTokenError{}} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )
    end

    test "rejects alg none tokens", %{
      stub_provider: stub_provider,
      session_params: session_params
    } do
      now = System.system_time(:second)
      header = %{"alg" => "none", "typ" => "JWT"}

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "user-123",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce"
      }

      token =
        Base.url_encode64(Jason.encode!(header), padding: false) <>
          "." <> Base.url_encode64(Jason.encode!(payload), padding: false) <> "."

      stub_provider.(token, [])

      assert {:error, %InvalidIDTokenError{}} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )
    end

    test "verifies a valid ES256 ID token", %{
      stub_provider: stub_provider,
      session_params: session_params
    } do
      priv = :public_key.generate_key({:namedCurve, :secp256r1})
      {:ECPrivateKey, _, _, _, <<4, x_bin::binary-size(32), y_bin::binary-size(32)>>, _} = priv

      ec_jwks = [
        %{
          "kty" => "EC",
          "kid" => "ec-1",
          "crv" => "P-256",
          "x" => Base.url_encode64(x_bin, padding: false),
          "y" => Base.url_encode64(y_bin, padding: false)
        }
      ]

      now = System.system_time(:second)
      header = %{"alg" => "ES256", "kid" => "ec-1", "typ" => "JWT"}

      payload = %{
        "iss" => "https://auth.example.com",
        "sub" => "ec-user-1",
        "aud" => "my-client-id",
        "exp" => now + 3600,
        "iat" => now,
        "nonce" => "test-nonce",
        "email" => "alice@example.com",
        "email_verified" => true,
        "name" => "Alice EC"
      }

      header_b64 = Jason.encode!(header) |> Base.url_encode64(padding: false)
      payload_b64 = Jason.encode!(payload) |> Base.url_encode64(padding: false)
      signed_data = header_b64 <> "." <> payload_b64

      der_sig = :public_key.sign(signed_data, :sha256, priv)
      {:"ECDSA-Sig-Value", r, s} = :public_key.der_decode(:"ECDSA-Sig-Value", der_sig)
      raw_sig = <<r::unsigned-big-integer-size(256), s::unsigned-big-integer-size(256)>>
      token = signed_data <> "." <> Base.url_encode64(raw_sig, padding: false)

      stub_provider.(token,
        jwks: ec_jwks,
        discovery: %{"id_token_signing_alg_values_supported" => ["ES256"]}
      )

      assert {:ok, result} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/oidc/callback"
               )

      assert result.sub == "ec-user-1"
      assert result.email == "alice@example.com"
    end
  end

  describe "saving settings" do
    test "persists config and encrypts secret in Notebook.Secrets", %{scope: scope} do
      # Mock the probe endpoint for discovery
      Req.Test.stub(Notebook.OIDC, fn conn ->
        Req.Test.json(conn, %{
          "issuer" => "https://auth.example.com",
          "authorization_endpoint" => "https://auth.example.com/auth",
          "token_endpoint" => "https://auth.example.com/token",
          "jwks_uri" => "https://auth.example.com/jwks"
        })
      end)

      attrs = %{
        "enabled" => "true",
        "name" => "Okta Team",
        "issuer" => "https://auth.example.com",
        "client_id" => "client-xyz",
        "client_secret" => "super-secret-token",
        "allowed_domains" => "example.com",
        "auto_register" => "true",
        "password_login" => "false"
      }

      assert {:ok, config} = OIDC.save(scope, attrs)
      assert config.enabled == true
      assert config.name == "Okta Team"
      assert config.issuer == "https://auth.example.com"
      assert config.client_id == "client-xyz"
      assert config.allowed_domains == "example.com"
      assert config.auto_register == true
      assert config.password_login == false
      assert config.secret? == true

      # Secret is stored encrypted in Notebook.Secrets
      assert Notebook.Secrets.get("oidc.client_secret") == "super-secret-token"

      # Calling config() retrieves the saved config
      retrieved = OIDC.config()
      assert retrieved.enabled == true
      assert retrieved.name == "Okta Team"
      assert retrieved.secret? == true
    end
  end
end
