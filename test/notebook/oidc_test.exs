defmodule Notebook.OIDCTest do
  use Notebook.DataCase, async: false

  alias Assent.Strategy.OIDC.InvalidIDTokenError
  alias Notebook.Accounts

  alias Notebook.Accounts.{
    ExternalIdentity,
    ExternalPolicy,
    Scope,
    User,
    UserIdentity
  }

  alias Notebook.OIDC
  alias Notebook.OIDC.Config
  alias Notebook.Repo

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

    test "empty saved strings fall back to environment variables", %{scope: scope} do
      {:ok, _} =
        OIDC.save(scope, %{
          "enabled" => "false",
          "name" => "",
          "issuer" => "",
          "client_id" => "",
          "allowed_domains" => ""
        })

      System.put_env("NOTEBOOK_OIDC_ISSUER", "https://env.example.com")
      System.put_env("NOTEBOOK_OIDC_CLIENT_ID", "env-client-id")
      System.put_env("NOTEBOOK_OIDC_ALLOWED_DOMAINS", "env.org")

      on_exit(fn ->
        System.delete_env("NOTEBOOK_OIDC_ISSUER")
        System.delete_env("NOTEBOOK_OIDC_CLIENT_ID")
        System.delete_env("NOTEBOOK_OIDC_ALLOWED_DOMAINS")
      end)

      cfg = OIDC.config()
      assert cfg.issuer == "https://env.example.com"
      assert cfg.client_id == "env-client-id"
      assert cfg.allowed_domains == "env.org"
    end
  end

  describe "ExternalPolicy.domain_allowed?/2" do
    test "allows all when allowed_domains is empty or nil" do
      assert ExternalPolicy.domain_allowed?("", "alice@example.com")
      assert ExternalPolicy.domain_allowed?(nil, "alice@company.org")
    end

    test "matches case-insensitively on comma or space-separated list" do
      domains = "company.com, partner.org  corp.net"
      assert ExternalPolicy.domain_allowed?(domains, "alice@company.com")
      assert ExternalPolicy.domain_allowed?(domains, "BOB@PARTNER.ORG")
      assert ExternalPolicy.domain_allowed?(domains, "carol@corp.net")
      refute ExternalPolicy.domain_allowed?(domains, "dave@other.com")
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

      assert {:ok, %ExternalIdentity{} = identity} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/auth/oidc/callback"
               )

      assert identity.provider == "oidc"
      assert identity.uid == "user-123"
      assert identity.issuer == "https://auth.example.com"
      assert identity.email == "alice@example.com"
      assert identity.email_verified == true
      assert identity.name == "Alice Cooper"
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

      assert {:ok, %ExternalIdentity{} = identity} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/auth/oidc/callback"
               )

      assert identity.uid == "user-456"
      assert identity.email == "bob@example.com"
      assert identity.email_verified == true
      assert identity.name == "Bob Smith"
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
                 "http://localhost:4000/users/auth/oidc/callback"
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
                 "http://localhost:4000/users/auth/oidc/callback"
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
                 "http://localhost:4000/users/auth/oidc/callback"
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
                 "http://localhost:4000/users/auth/oidc/callback"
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
                 "http://localhost:4000/users/auth/oidc/callback"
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

      assert {:ok, %ExternalIdentity{} = identity} =
               OIDC.callback(
                 %{"code" => "auth-code", "state" => "valid-state"},
                 session_params,
                 "http://localhost:4000/users/auth/oidc/callback"
               )

      assert identity.uid == "ec-user-1"
      assert identity.email == "alice@example.com"
    end
  end

  describe "external user resolution, schema constraints, and lockout safety" do
    test "nullable issuer enforces uniqueness per (provider, uid) and resolves cleanly", %{
      admin: admin
    } do
      assert {:ok, _} =
               %UserIdentity{user_id: admin.id}
               |> UserIdentity.changeset(%{
                 provider: "github",
                 issuer: nil,
                 uid: "998877",
                 email: "admin@example.com"
               })
               |> Repo.insert()

      assert Accounts.get_user_by_identity("github", nil, "998877").id == admin.id

      # Duplicate (provider, nil, uid) fails via changeset unique_constraint
      assert {:error, changeset} =
               %UserIdentity{user_id: admin.id}
               |> UserIdentity.changeset(%{
                 provider: "github",
                 issuer: nil,
                 uid: "998877",
                 email: "other@example.com"
               })
               |> Repo.insert()

      assert "has already been taken" in errors_on(changeset).provider
    end

    test "does not link existing user when link_by_email is false and returns changeset error" do
      existing = user_fixture(%{email: "target@example.com", name: "Target User"})

      identity = %ExternalIdentity{
        provider: "github",
        issuer: nil,
        uid: "gh-attacker-1",
        email: "target@example.com",
        email_verified: true,
        name: "Attacker"
      }

      policy = %ExternalPolicy{auto_register: true, link_by_email: false}

      assert {:error, %Ecto.Changeset{} = changeset} =
               Accounts.resolve_external_user(identity, policy)

      assert "has already been taken" in errors_on(changeset).email
      assert Accounts.get_user_identities(existing) == []
    end

    test "returns changeset error instead of crashing when email collides with a bot account" do
      Repo.insert!(%User{
        name: "Helper Bot",
        email: "bot@example.com",
        handle: "helper-bot",
        bot: true,
        confirmed_at: DateTime.utc_now(:second)
      })

      identity = %ExternalIdentity{
        provider: "oidc",
        issuer: "https://auth.example.com",
        uid: "sub-bot-email",
        email: "bot@example.com",
        email_verified: true,
        name: "Human Same Email"
      }

      policy = %ExternalPolicy{auto_register: true, link_by_email: true}

      assert {:error, %Ecto.Changeset{} = changeset} =
               Accounts.resolve_external_user(identity, policy)

      assert "has already been taken" in errors_on(changeset).email
    end

    test "prevents lockout when disabling password_login and respects NOTEBOOK_FORCE_PASSWORD_LOGIN",
         %{scope: scope, admin: admin} do
      Req.Test.stub(Notebook.OIDC, fn conn ->
        Req.Test.json(conn, %{
          "issuer" => "https://auth.example.com",
          "authorization_endpoint" => "https://auth.example.com/auth",
          "token_endpoint" => "https://auth.example.com/token",
          "jwks_uri" => "https://auth.example.com/jwks"
        })
      end)

      # Cannot disable password login before OIDC is enabled and admin is linked
      assert {:error, :would_lock_out} = Accounts.set_password_login(scope, false)
      assert Accounts.password_login?() == true

      # Enable OIDC, still blocked until admin links identity
      {:ok, _} =
        OIDC.save(scope, %{
          "enabled" => "true",
          "name" => "Okta",
          "issuer" => "https://auth.example.com",
          "client_id" => "client-1",
          "client_secret" => "secret-1"
        })

      assert {:error, :would_lock_out} = Accounts.set_password_login(scope, false)

      # Link admin's OIDC identity -> now disabling password login succeeds
      {:ok, _} =
        %UserIdentity{user_id: admin.id}
        |> UserIdentity.changeset(%{
          provider: "oidc",
          issuer: "https://auth.example.com",
          uid: "admin-sub",
          email: admin.email
        })
        |> Repo.insert()

      assert {:ok, false} = Accounts.set_password_login(scope, false)
      assert Accounts.password_login?() == false

      # Emergency recovery override forces password login back on
      System.put_env("NOTEBOOK_FORCE_PASSWORD_LOGIN", "true")
      on_exit(fn -> System.delete_env("NOTEBOOK_FORCE_PASSWORD_LOGIN") end)

      assert Accounts.password_login?() == true
    end

    test "keeps password login on when NOTEBOOK_PASSWORD_LOGIN=false but no admin can sign in with SSO",
         %{scope: scope, admin: admin} do
      Req.Test.stub(Notebook.OIDC, fn conn ->
        Req.Test.json(conn, %{
          "issuer" => "https://auth.example.com",
          "authorization_endpoint" => "https://auth.example.com/auth",
          "token_endpoint" => "https://auth.example.com/token",
          "jwks_uri" => "https://auth.example.com/jwks"
        })
      end)

      {:ok, _} =
        OIDC.save(scope, %{
          "enabled" => "true",
          "name" => "Okta",
          "issuer" => "https://auth.example.com",
          "client_id" => "client-1",
          "client_secret" => "secret-1"
        })

      # No stored sign-in setting: the environment variable decides
      Repo.delete_all(from s in Notebook.Storage.Setting, where: s.key == "sign_in")
      System.put_env("NOTEBOOK_PASSWORD_LOGIN", "false")
      on_exit(fn -> System.delete_env("NOTEBOOK_PASSWORD_LOGIN") end)

      # No admin has an SSO identity yet, so passwords stay on
      assert Accounts.password_login?() == true

      {:ok, _} =
        %UserIdentity{user_id: admin.id}
        |> UserIdentity.changeset(%{
          provider: "oidc",
          issuer: "https://auth.example.com",
          uid: "admin-sub",
          email: admin.email
        })
        |> Repo.insert()

      assert Accounts.password_login?() == false
    end
  end

  describe "saving settings" do
    test "persists config and encrypts secret in Notebook.Secrets", %{scope: scope} do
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
        "auto_register" => "true"
      }

      assert {:ok, config} = OIDC.save(scope, attrs)
      assert config.enabled == true
      assert config.name == "Okta Team"
      assert config.issuer == "https://auth.example.com"
      assert config.client_id == "client-xyz"
      assert config.allowed_domains == "example.com"
      assert config.auto_register == true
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
