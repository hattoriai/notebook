defmodule Notebook.Pages.Page do
  use Ecto.Schema
  import Ecto.Changeset

  schema "pages" do
    field :title, :string
    # What it is for, under its title, in its editors' words.
    field :description, :string
    field :body, Kotoba.Content
    # The page's dates, picked with Koyomi: when it is due, the days it is
    # about, when its writers meet to review it, and how often to come back.
    field :due_on, :date
    field :covers, Koyomi.DateRange, storage: :string
    field :review_at, :utc_datetime
    field :revisit, Koyomi.Recurrence
    # What the page is: a text (Kotoba), a board (Hakushi, its graph in
    # `board`), a table (Masu, its rows in page_rows) or a database (a
    # Cardbox collection of its own, Notebook.Databases).
    field :kind, :string, default: "text"
    field :board, :map
    has_many :rows, Notebook.Pages.Row
    has_many :charts, Notebook.Charts.Chart
    belongs_to :author, Notebook.Accounts.User
    # Where the page is: a space, and maybe one of its folders. An archived
    # page leaves the sidebar and the lists, and comes back when restored.
    belongs_to :space, Notebook.Spaces.Space
    belongs_to :folder, Notebook.Spaces.Folder
    field :archived_at, :utc_datetime
    # A record's page: the database's page, and the record (Cardbox's id).
    # It is of any kind, and has its database's people (PagePolicy); it is
    # not in the sidebar, but in its record (Notebook.Databases.open_record/4).
    belongs_to :record_of, __MODULE__
    field :record_id, :integer
    # A database's template is a page of it with no record: its new
    # records start with its values and a copy of its page
    # (Notebook.Databases.new_record_from_template/3).
    field :template_values, :map
    # Off limits to agents (Notebook.Permissions): its people work here,
    # agents may not read it, find it or join its room.
    field :closed_to_agents, :boolean, default: false
    # Its place among its siblings, folders and pages alike (Narabe).
    field :position, :string
    # Published (Notebook.Publishing): its public path's last word, since
    # when, and by whom.
    field :slug, :string
    # Its own icon, as a space's (Notebook.Icon); none, its kind's.
    field :icon, :string
    # How it reads, published: "show_author" and "show_date" (true unless
    # false), "description" for search engines and link previews.
    field :publish_options, :map, default: %{}
    field :published_at, :utc_datetime
    belongs_to :published_by, Notebook.Accounts.User
    timestamps(type: :utc_datetime)
  end

  # The same rules go to the pickers, which disable what they refuse, and
  # to the changeset, which refuses it on the server.
  @covers_rules Koyomi.Rules.new(max_days: 366)
  @review_rules Koyomi.Rules.new(
                  min: :today,
                  disabled_weekdays: [6, 7],
                  min_time: ~T[09:00:00],
                  max_time: ~T[18:00:00],
                  time_zone: Application.compile_env(:koyomi, :time_zone, "Etc/UTC")
                )

  def covers_rules, do: @covers_rules
  def review_rules, do: @review_rules

  def changeset(page, attrs) do
    page
    |> cast(attrs, [:title, :description, :body, :due_on, :covers, :revisit, :kind])
    |> validate_inclusion(:kind, ~w(text board table database))
    |> Koyomi.Changeset.cast_datetime(attrs, :review_at, review_rules().time_zone)
    |> validate_required([:title])
    |> validate_length(:title, max: 160)
    |> update_change(:description, &blank_description/1)
    |> validate_length(:description, max: 1000)
    |> Koyomi.Changeset.validate_range(:covers, @covers_rules)
    |> validate_review()
  end

  defp blank_description(nil), do: nil

  defp blank_description(text) do
    case String.trim(text) do
      "" -> nil
      text -> text
    end
  end

  # A review already in the past stays as it is: only a new time must be
  # on a weekday from today, in working hours.
  defp validate_review(changeset) do
    if changed?(changeset, :review_at),
      do: Koyomi.Changeset.validate_datetime(changeset, :review_at, @review_rules),
      else: changeset
  end
end
