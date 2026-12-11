defmodule Notebook.Repo.Migrations.AddTemplateValuesToPages do
  use Ecto.Migration

  # A database's template: a page of the database with no record
  # (record_of_id set, record_id null), and the values its new records
  # start with.
  def change do
    alter table(:pages) do
      add :template_values, :map
    end
  end
end
