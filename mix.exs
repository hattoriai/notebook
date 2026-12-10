defmodule Notebook.MixProject do
  use Mix.Project

  def project do
    [
      app: :notebook,
      version: "0.2.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      compilers: [:phoenix_live_view] ++ Mix.compilers(),
      listeners: [Phoenix.CodeReloader],
      dialyzer: [
        plt_add_apps: [:mix, :ex_unit],
        plt_core_path: "priv/plts",
        plt_file: {:no_warn, "priv/plts/project.plt"}
      ]
    ]
  end

  # Configuration for the OTP application.
  #
  # Type `mix help compile.app` for more information.
  def application do
    [
      mod: {Notebook.Application, []},
      extra_applications: [:logger, :runtime_tools]
    ]
  end

  def cli do
    [
      preferred_envs: [precommit: :test]
    ]
  end

  # Specifies which paths to compile per environment.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  # Specifies your project dependencies.
  #
  # Type `mix help deps` for examples and options.
  defp deps do
    [
      {:bcrypt_elixir, "~> 4.0"},
      {:assent, "~> 0.4.0"},
      {:phoenix, "~> 1.8.14"},
      {:phoenix_ecto, "~> 4.5"},
      {:ecto_sql, "~> 3.13"},
      {:ecto_sqlite3, "~> 0.25"},
      # The agents' memory: a bash of their own, over files kept in the
      # database (Notebook.Memory).
      {:just_bash, "~> 0.4.0"},
      {:swoosh, "~> 1.18"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_reload, "~> 1.2", only: :dev},
      {:phoenix_live_view, "~> 1.2.0"},
      {:lazy_html, ">= 0.1.0", only: :test},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev], runtime: false},
      {:esbuild, "~> 0.10", runtime: Mix.env() == :dev},
      {:tailwind, "~> 0.5", runtime: Mix.env() == :dev},
      {:heroicons,
       github: "tailwindlabs/heroicons",
       tag: "v2.2.0",
       sparse: "optimized",
       app: false,
       compile: false,
       depth: 1},
      {:daisyui,
       github: "saadeghi/daisyui",
       tag: "v5.8.3",
       sparse: "packages/bundle",
       app: false,
       compile: false,
       depth: 1},
      {:telemetry_metrics, "~> 1.0"},
      {:telemetry_poller, "~> 1.0"},
      {:jason, "~> 1.2"},
      {:dns_cluster, "~> 0.3.1"},
      {:bandit, "~> 1.5"},
      {:issho, "~> 0.6"},
      {:kotoba, "~> 0.9"},
      {:hakushi, "~> 0.7"},
      {:masu, "~> 0.9.1"},
      {:sake, "~> 0.6.1"},
      {:koyomi, "~> 0.2.1"},
      {:fude, "~> 0.8"},
      {:jumon, "~> 0.2"},
      {:storehouse, "~> 0.3"},
      {:chime, "~> 0.1"},
      {:erabi, "~> 0.3"},
      {:oban, "~> 2.20"},
      # Until 0.2.1 is on Hex (hattoriai/cardbox#6): the table's row actions,
      # to open a record from it, a board card's values, and a table with no
      # filters of its own.
      {:cardbox, github: "hattoriai/cardbox", ref: "96c24cd2fd5aa276b3e3b6d45edcec6f248e6880"},
      {:sekisho, "~> 0.2.0"},
      {:narabe, "~> 0.2"},
      # The notebook's secrets, encrypted in the database (Notebook.Vault).
      {:strongbox, "~> 0.1"},
      {:tz, "~> 0.28"},
      # 0.43 frees a statement without waiting for its connection's lock,
      # which another connection could hold through SQLite's busy timeout:
      # two writers at once (a change and its notifications) stalled each
      # other, and one failed with "database is locked".
      {:exqlite, "~> 0.43"}
    ]
  end

  # Aliases are shortcuts or tasks specific to the current project.
  # For example, to install project dependencies and perform other setup tasks, run:
  #
  #     $ mix setup
  #
  # See the documentation for `Mix` for more info on aliases.
  defp aliases do
    [
      setup: ["deps.get", "ecto.setup", "assets.setup", "assets.build"],
      "ecto.setup": ["ecto.create", "ecto.migrate", "run priv/repo/seeds.exs"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      test: ["ecto.create --quiet", "ecto.migrate --quiet", "test"],
      "assets.setup": ["tailwind.install --if-missing", "esbuild.install --if-missing"],
      "assets.build": [
        "compile",
        "esbuild kotoba_extensions",
        "tailwind notebook",
        "esbuild notebook"
      ],
      "assets.deploy": [
        "tailwind notebook --minify",
        "esbuild kotoba_extensions --minify",
        "esbuild notebook --minify",
        "phx.digest"
      ],
      precommit: [
        "compile --warnings-as-errors",
        "deps.unlock --unused",
        "format",
        "credo --strict",
        "test"
      ]
    ]
  end
end
