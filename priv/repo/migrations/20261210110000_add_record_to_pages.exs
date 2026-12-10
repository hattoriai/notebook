defmodule Notebook.Repo.Migrations.AddRecordToPages do
  use Ecto.Migration

  # A page of a database's record: the database's page and the record's
  # id (a Cardbox record). A record has one page at most, of any kind.
  def change do
    alter table(:pages) do
      add :record_of_id, references(:pages, on_delete: :delete_all)
      add :record_id, :integer
    end

    create unique_index(:pages, [:record_of_id, :record_id])
  end
end
