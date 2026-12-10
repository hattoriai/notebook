defmodule Notebook.Repo.Migrations.AddDescriptionToPages do
  use Ecto.Migration

  # A page's own description, under its title: what it is for, in its
  # editors' words; none, its kind's hint to its editors.
  def change do
    alter table(:pages) do
      add :description, :text
    end
  end
end
